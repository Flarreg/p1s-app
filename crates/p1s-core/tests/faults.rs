//! The fake printer misbehaving the way real networks and SD cards do:
//! Wi-Fi dropping mid-print, a failed or interrupted upload, a full card and
//! the app closing part way through an upload.

use std::io::Write;
use std::time::Duration;

use p1s_core::{Connection, Error, GcodeState, PrintOptions, Printer, PrinterInfo};
use p1s_mock::{MockConfig, MockPrinter};

const WAIT: Duration = Duration::from_secs(10);

async fn mock() -> MockPrinter {
    MockPrinter::start(MockConfig::for_tests()).await.expect("mock starts")
}

fn info(m: &MockPrinter) -> PrinterInfo {
    let mut i = PrinterInfo::new("Mock", "127.0.0.1", &m.serial, &m.access_code);
    i.mqtt_port = m.mqtt_addr.port();
    i.ftps_port = m.ftps_addr.port();
    i.camera_port = m.camera_addr.port();
    i
}

async fn connected(m: &MockPrinter) -> Printer {
    let p = Printer::connect(info(m)).unwrap();
    p.wait_connected(WAIT).await.expect("connects");
    p.wait_for_status(WAIT).await.expect("first status");
    p
}

async fn wait_until(p: &Printer, what: &str, f: impl Fn(&p1s_core::PrinterStatus) -> bool) {
    let mut rx = p.status();
    let ok = tokio::time::timeout(Duration::from_secs(20), async {
        loop {
            if f(&rx.borrow_and_update()) {
                return;
            }
            rx.changed().await.unwrap();
        }
    })
    .await;
    assert!(
        ok.is_ok(),
        "timed out waiting for {what}; last: {:?}",
        p.current_status()
    );
}

/// A sliced one-plate 3MF of about `bulk` bytes.
fn sliced_3mf(bulk: usize) -> Vec<u8> {
    let info = r##"<config><plate><metadata key="index" value="1"/><metadata key="prediction" value="900"/>
        <filament id="1" type="PLA" color="#FFFFFF" used_g="5"/></plate></config>"##;
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut z = zip::ZipWriter::new(&mut buf);
        let o = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
        z.start_file("Metadata/slice_info.config", o).unwrap();
        z.write_all(info.as_bytes()).unwrap();
        z.start_file("Metadata/plate_1.gcode", o).unwrap();
        z.write_all(b"G28\n").unwrap();
        z.start_file("3D/3dmodel.model", o).unwrap();
        z.write_all(&vec![b'x'; bulk]).unwrap();
        z.finish().unwrap();
    }
    buf.into_inner()
}

fn print_started(m: &MockPrinter) -> bool {
    m.state()
        .received
        .iter()
        .any(|r| r["print"]["command"] == "project_file")
}

#[tokio::test]
async fn wifi_drops_mid_print_and_the_app_picks_up_where_it_was() {
    let m = mock().await;
    m.set_pace(1.0);
    let p = connected(&m).await;
    p.upload_and_print(&sliced_3mf(50_000), "drop.3mf", PrintOptions::new("x"), |_, _| {})
        .await
        .unwrap();
    wait_until(&p, "printing", |s| s.state == Some(GcodeState::Running)).await;
    let before = p.current_status().percent.unwrap_or(0);

    m.go_offline(Duration::from_secs(2));
    let mut conn = p.connection();
    tokio::time::timeout(WAIT, async {
        while matches!(*conn.borrow_and_update(), Connection::Connected) {
            conn.changed().await.unwrap();
        }
    })
    .await
    .expect("notices the drop");
    // Commands are refused while offline instead of queuing up.
    assert!(
        matches!(p.pause().await, Err(Error::Mqtt(_))),
        "no pause queued for later"
    );

    p.wait_connected(Duration::from_secs(30)).await.expect("reconnects");
    // The printer kept printing; the fresh snapshot shows it, further along.
    wait_until(&p, "still printing after reconnect", |s| {
        matches!(s.state, Some(GcodeState::Running | GcodeState::Finish)) && s.percent.unwrap_or(0) >= before
    })
    .await;
    assert!(
        !m.state().received.iter().any(|r| r["print"]["command"] == "pause"),
        "the pause tried while offline never reached the printer"
    );
}

#[tokio::test]
async fn wrong_access_code_stops_retrying_and_says_why() {
    let m = mock().await;
    let mut i = info(&m);
    i.access_code = "87654321".into();
    let p = Printer::connect(i).unwrap();
    let r = p.wait_connected(WAIT).await;
    let Err(Connection::Failed(reason)) = r else {
        panic!("expected a fatal failure, got {r:?}")
    };
    assert!(reason.to_string().contains("access code"));
    // It stays failed: no reconnect loop hammering the printer.
    let sessions = m.mqtt_sessions();
    tokio::time::sleep(Duration::from_secs(3)).await;
    assert_eq!(m.mqtt_sessions(), sessions, "no further login attempts");
}

#[tokio::test]
async fn failed_upload_starts_nothing_and_leaves_no_partial_file() {
    let m = mock().await;
    let p = connected(&m).await;
    let bytes = sliced_3mf(400_000);
    m.cut_next_upload_after(100_000);
    let r = p
        .upload_and_print(&bytes, "cut.3mf", PrintOptions::new("x"), |_, _| {})
        .await;
    assert!(r.is_err(), "the cut-off upload is reported");
    assert!(!print_started(&m), "no print was started from a cut-off file");
    assert!(
        !m.file_names().iter().any(|f| f == "cut.3mf"),
        "the partial file was removed: {:?}",
        m.file_names()
    );
    // A retry goes through.
    p.upload_and_print(&bytes, "cut.3mf", PrintOptions::new("x"), |_, _| {})
        .await
        .expect("retry works");
    assert_eq!(m.state().files.get("cut.3mf").map(Vec::len), Some(bytes.len()));
}

#[tokio::test]
async fn full_sd_card_is_reported_as_such_and_cleaned_up() {
    let m = mock().await;
    m.put_file("old.3mf", vec![0; 50_000]);
    m.set_sd_capacity(Some(150_000));
    let p = connected(&m).await;
    let r = p
        .upload_and_print(&sliced_3mf(300_000), "big.3mf", PrintOptions::new("x"), |_, _| {})
        .await;
    match r {
        Err(Error::StorageFull) => {}
        other => panic!("expected StorageFull, got {other:?}"),
    }
    assert!(Error::StorageFull.to_string().contains("microSD card is full"));
    assert!(!print_started(&m));
    let names = m.file_names();
    assert!(!names.iter().any(|f| f == "big.3mf"), "partial removed: {names:?}");
    assert!(names.iter().any(|f| f == "old.3mf"), "other files untouched");
}

#[tokio::test]
async fn app_closing_mid_upload_never_starts_a_print() {
    let m = mock().await;
    let p = connected(&m).await;
    let bytes = sliced_3mf(4_000_000);
    // The app is closed part way: once a quarter has gone, the upload
    // future is dropped, as when iPadOS ends the app.
    let sent = std::sync::Arc::new(std::sync::atomic::AtomicU64::new(0));
    let quarter = std::sync::Arc::new(tokio::sync::Notify::new());
    let (s2, q2, limit) = (sent.clone(), quarter.clone(), bytes.len() as u64 / 4);
    let upload = p.upload_and_print(&bytes, "closed.3mf", PrintOptions::new("x"), move |n, _| {
        s2.store(n, std::sync::atomic::Ordering::SeqCst);
        if n >= limit {
            q2.notify_one();
        }
    });
    tokio::select! {
        r = upload => panic!("the upload finished before the app closed: {r:?}"),
        _ = quarter.notified() => {}
    }
    let at_close = sent.load(std::sync::atomic::Ordering::SeqCst);
    assert!(at_close < bytes.len() as u64, "closed part way ({at_close} bytes)");
    drop(p);
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert!(!print_started(&m), "nothing printed from the half-sent file");
    assert_ne!(m.state().gcode_state, "RUNNING", "the printer stayed idle");

    // Next launch: a fresh connection uploads the same name over the
    // leftover and prints it.
    let p = connected(&m).await;
    p.upload_and_print(&bytes, "closed.3mf", PrintOptions::new("x"), |_, _| {})
        .await
        .expect("prints after reopening");
    assert_eq!(m.state().files.get("closed.3mf").map(Vec::len), Some(bytes.len()));
}
