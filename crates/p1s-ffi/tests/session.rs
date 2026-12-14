//! The Swift-facing API, driven from Rust against the simulated P1S.

use std::io::Write;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use p1s_ffi::*;
use p1s_mock::{MockConfig, MockPrinter};

#[derive(Default)]
struct Recorder {
    statuses: Mutex<Vec<StatusSnapshot>>,
    connections: Mutex<Vec<ConnectionState>>,
}

impl PrinterObserver for Recorder {
    fn on_status(&self, status: StatusSnapshot) {
        self.statuses.lock().unwrap().push(status);
    }
    fn on_connection(&self, state: ConnectionState) {
        self.connections.lock().unwrap().push(state);
    }
}

impl Recorder {
    fn last(&self) -> Option<StatusSnapshot> {
        self.statuses.lock().unwrap().last().cloned()
    }
}

#[derive(Default)]
struct Frames(Mutex<Vec<Vec<u8>>>);

impl CameraObserver for Frames {
    fn on_frame(&self, jpeg: Vec<u8>) {
        self.0.lock().unwrap().push(jpeg);
    }
    fn on_camera_stopped(&self, _message: String) {}
}

#[derive(Default)]
struct Progress(Mutex<Vec<(u64, u64)>>);

impl ProgressObserver for Progress {
    fn on_progress(&self, sent: u64, total: u64) {
        self.0.lock().unwrap().push((sent, total));
    }
}

fn settings(m: &MockPrinter, code: &str) -> PrinterSettings {
    PrinterSettings {
        name: "Mock".into(),
        host: "127.0.0.1".into(),
        serial: m.serial.clone(),
        access_code: code.into(),
        cert_fingerprint: None,
        mqtt_port: Some(m.mqtt_addr.port()),
        ftps_port: Some(m.ftps_addr.port()),
        camera_port: Some(m.camera_addr.port()),
    }
}

async fn eventually(what: &str, f: impl Fn() -> bool) {
    for _ in 0..200 {
        if f() {
            return;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("timed out waiting for {what}");
}

fn sliced_3mf() -> Vec<u8> {
    let info = r##"<config><plate><metadata key="index" value="1"/><metadata key="prediction" value="900"/>
        <filament id="1" type="PETG" color="#FF0000" used_g="5"/></plate></config>"##;
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut z = zip::ZipWriter::new(&mut buf);
        let o = zip::write::SimpleFileOptions::default();
        z.start_file("Metadata/slice_info.config", o).unwrap();
        z.write_all(info.as_bytes()).unwrap();
        // Stored, so the upload is big enough to report progress several times.
        let stored = o.compression_method(zip::CompressionMethod::Stored);
        z.start_file("Metadata/plate_1.gcode", stored).unwrap();
        z.write_all(&vec![b';'; 200_000]).unwrap();
        z.finish().unwrap();
    }
    buf.into_inner()
}

#[tokio::test]
async fn full_session_through_the_swift_api() {
    let m = MockPrinter::start(MockConfig::for_tests()).await.unwrap();
    validate_settings(settings(&m, &m.access_code)).unwrap();

    let session = PrinterSession::new(settings(&m, &m.access_code)).unwrap();
    let rec = Arc::new(Recorder::default());
    session.set_observer(rec.clone());
    session.wait_connected(10).await.unwrap();
    eventually("first status", || rec.last().is_some_and(|s| s.has_data)).await;
    assert!(rec.connections.lock().unwrap().contains(&ConnectionState::Connected));

    // The fingerprint learnt on first connection is handed back for saving.
    let saved = session.settings();
    assert_eq!(saved.cert_fingerprint.as_deref().map(str::len), Some(64));
    assert_eq!(saved.mqtt_port, Some(m.mqtt_addr.port()));

    let s = rec.last().unwrap();
    assert_eq!(s.state, JobState::Idle);
    assert!(!s.ams.is_empty() && s.ams[0].trays.iter().any(|t| t.loaded));
    assert!(s.ams[0]
        .trays
        .iter()
        .filter_map(|t| t.color_hex.as_ref())
        .all(|c| c.len() == 6));

    session.set_bed_temp(55).await.unwrap();
    session.set_light(false).await.unwrap();
    session.set_speed(PrintSpeed::Sport).await.unwrap();
    session.set_fan(FanKind::Aux, 40).await.unwrap();
    eventually("settings applied", || {
        rec.last().is_some_and(|s| {
            s.bed_target == Some(55.0) && s.chamber_light == Some(false) && s.speed == Some(PrintSpeed::Sport)
        })
    })
    .await;
    assert!(matches!(session.set_bed_temp(150).await, Err(P1sError::Invalid { .. })));

    // Print: preview matches the PETG to its tray, then upload with progress.
    let bytes = sliced_3mf();
    let preview = session.preview_print(bytes.clone(), None).unwrap();
    assert!(preview.trays_matched);
    assert_eq!(preview.filaments[0].material, "PETG");
    assert_eq!(preview.plates[0].print_minutes, Some(15));
    let progress = Arc::new(Progress::default());
    let result = session
        .print_file(
            bytes,
            "My part (v2).gcode.3mf".into(),
            default_print_request(1),
            Some(progress.clone()),
        )
        .await
        .unwrap();
    assert_eq!(result, CommandResult::Confirmed);
    let p = progress.0.lock().unwrap().clone();
    assert!(p.len() > 1 && p.last().unwrap().0 == p.last().unwrap().1);
    eventually("printing", || rec.last().is_some_and(|s| s.job_active)).await;
    assert!(matches!(session.jog(10.0, 0.0, 0.0).await, Err(P1sError::Busy { .. })));
    let files = session.list_files().await.unwrap();
    assert!(files.iter().any(|f| f.name == "My_part__v2_.gcode.3mf"));

    session.pause().await.unwrap();
    eventually("paused", || rec.last().is_some_and(|s| s.state == JobState::Paused)).await;
    session.stop().await.unwrap();
    eventually("stopped", || rec.last().is_some_and(|s| !s.job_active)).await;

    let frames = Arc::new(Frames::default());
    session.start_camera(frames.clone());
    eventually("camera frame", || !frames.0.lock().unwrap().is_empty()).await;
    session.stop_camera();
    assert_eq!(&frames.0.lock().unwrap()[0][..2], &[0xFF, 0xD8]);

    session.close().await;
}

#[tokio::test]
async fn wrong_access_code_is_reported_as_such() {
    let m = MockPrinter::start(MockConfig::for_tests()).await.unwrap();
    let session = PrinterSession::new(settings(&m, "00000000")).unwrap();
    match session.wait_connected(10).await {
        Err(P1sError::WrongAccessCode { .. }) => {}
        other => panic!("expected WrongAccessCode, got {other:?}"),
    }
    assert!(matches!(session.connection(), ConnectionState::WrongAccessCode { .. }));
}

#[test]
fn preview_without_a_printer() {
    let p = preview_file(sliced_3mf(), None).unwrap();
    assert_eq!(p.plate, 1);
    assert!(!p.trays_matched);
    assert!(matches!(
        preview_file(b"not a zip".to_vec(), None),
        Err(P1sError::NotPrintable { .. })
    ));
}
