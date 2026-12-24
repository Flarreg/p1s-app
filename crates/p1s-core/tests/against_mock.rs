//! End-to-end tests: the real client code against the simulated P1S over TLS.

use std::io::Write;
use std::time::Duration;

use p1s_core::{
    Command, Connection, FatalReason, GcodeState, Light, Outcome, PrintOptions, Printer, PrinterInfo, SpeedLevel,
};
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
    let ok = tokio::time::timeout(WAIT, async {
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
        "timed out waiting for {what}; last status: {:?}",
        p.current_status()
    );
}

fn sliced_3mf(plates: &[u32]) -> Vec<u8> {
    let mut info = String::from("<config>");
    for n in plates {
        info.push_str(&format!(
            r##"<plate><metadata key="index" value="{n}"/><metadata key="prediction" value="900"/>
            <filament id="1" type="PLA" color="#FFFFFF" used_g="5"/></plate>"##
        ));
    }
    info.push_str("</config>");
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut z = zip::ZipWriter::new(&mut buf);
        let o = zip::write::SimpleFileOptions::default();
        z.start_file("Metadata/slice_info.config", o).unwrap();
        z.write_all(info.as_bytes()).unwrap();
        for n in plates {
            z.start_file(format!("Metadata/plate_{n}.gcode"), o).unwrap();
            z.write_all(b"G28\n").unwrap();
        }
        // Some bulk so the upload spans several chunks.
        z.start_file("3D/3dmodel.model", o).unwrap();
        z.write_all(&vec![b'x'; 300_000]).unwrap();
        z.finish().unwrap();
    }
    buf.into_inner()
}

#[tokio::test]
async fn connects_and_reads_full_status() {
    let m = mock().await;
    let p = connected(&m).await;
    let s = p.current_status();
    assert_eq!(s.state, Some(GcodeState::Idle));
    assert_eq!(s.ams.len(), 1);
    assert_eq!(s.ams[0].trays[0].material.as_deref(), Some("PLA"));
    assert_eq!(s.chamber_light, Some(true));
    // The certificate is pinned on first use and matches the printer's.
    assert_eq!(p.info().cert_fingerprint.as_deref(), Some(m.fingerprint.as_str()));
}

#[tokio::test]
async fn temperatures_fans_light_speed() {
    let m = mock().await;
    let p = connected(&m).await;
    assert_eq!(p.command(Command::SetBedTemp(60)).await.unwrap(), Outcome::Confirmed);
    assert_eq!(
        p.command(Command::SetNozzleTemp(200)).await.unwrap(),
        Outcome::Confirmed
    );
    wait_until(&p, "bed target 60", |s| s.bed_target == Some(60.0)).await;
    wait_until(&p, "bed reaching 60", |s| s.bed_temp.is_some_and(|t| t > 59.0)).await;

    p.command(Command::SetFan(p1s_core::Fan::Chamber, 100)).await.unwrap();
    wait_until(&p, "chamber fan 100%", |s| s.chamber_fan_percent == Some(100)).await;

    p.command(Command::SetLight(Light::Chamber, false)).await.unwrap();
    wait_until(&p, "light off", |s| s.chamber_light == Some(false)).await;

    p.command(Command::SetSpeed(SpeedLevel::Sport)).await.unwrap();
    wait_until(&p, "sport speed", |s| s.speed_level == Some(SpeedLevel::Sport)).await;

    // Out-of-range values never reach the printer.
    assert!(p.command(Command::SetBedTemp(150)).await.is_err());
}

#[tokio::test]
async fn upload_print_pause_resume_finish() {
    let m = mock().await;
    let p = connected(&m).await;
    let bytes = sliced_3mf(&[1, 2]);

    let mut last = (0, 0);
    let mut opts = PrintOptions::new("ignored");
    opts.plate = 2;
    opts.use_ams = true;
    let outcome = p
        .upload_and_print(&bytes, "cube.gcode.3mf", opts, |sent, total| last = (sent, total))
        .await
        .unwrap();
    assert_eq!(outcome, Outcome::Confirmed);
    assert_eq!(last.0, bytes.len() as u64);
    assert_eq!(m.state().files.get("cube.gcode.3mf").map(Vec::len), Some(bytes.len()));

    // The start command carried the plate and the matched tray.
    let start = m
        .state()
        .received
        .into_iter()
        .rev()
        .find(|r| r["print"]["command"] == "project_file")
        .unwrap();
    assert_eq!(start["print"]["param"], "Metadata/plate_2.gcode");
    assert_eq!(start["print"]["ams_mapping"], serde_json::json!([0]));

    wait_until(&p, "printing", |s| s.state == Some(GcodeState::Running)).await;
    assert!(matches!(
        p.upload_and_print(&bytes, "again.3mf", PrintOptions::new("x"), |_, _| {})
            .await,
        Err(p1s_core::Error::Busy(_))
    ));

    p.pause().await.unwrap();
    wait_until(&p, "paused", |s| s.state == Some(GcodeState::Pause)).await;
    let paused_at = p.current_status().percent;
    tokio::time::sleep(Duration::from_millis(100)).await;
    assert_eq!(p.current_status().percent, paused_at, "progress holds while paused");

    p.resume().await.unwrap();
    wait_until(&p, "finished", |s| {
        s.state == Some(GcodeState::Finish) && s.percent == Some(100)
    })
    .await;
}

#[tokio::test]
async fn stop_cancels_job() {
    let m = mock().await;
    let p = connected(&m).await;
    m.put_file("a.3mf", sliced_3mf(&[1]));
    p.command(Command::StartPrint(PrintOptions::new("a.3mf")))
        .await
        .unwrap();
    wait_until(&p, "job active", |s| s.state.as_ref().is_some_and(|st| st.is_active())).await;
    p.stop().await.unwrap();
    wait_until(&p, "cancelled", |s| {
        s.state == Some(GcodeState::Failed) && s.print_error.is_some_and(|e| e.is_cancellation())
    })
    .await;
}

#[tokio::test]
async fn printer_refusal_is_reported() {
    let m = mock().await;
    let p = connected(&m).await;
    let err = p
        .command(Command::StartPrint(PrintOptions::new("missing.3mf")))
        .await
        .unwrap_err();
    assert!(err.to_string().contains("file not found"), "{err}");
}

#[tokio::test]
async fn unsliced_or_wrong_plate_is_refused_before_upload() {
    let m = mock().await;
    let p = connected(&m).await;
    let bytes = sliced_3mf(&[1]);
    let mut o = PrintOptions::new("x");
    o.plate = 3;
    let err = p.upload_and_print(&bytes, "x.3mf", o, |_, _| {}).await.unwrap_err();
    assert!(err.to_string().contains("plate 3"), "{err}");
    assert!(m.state().files.is_empty(), "nothing uploaded");
}

#[tokio::test]
async fn file_management_with_tls_session_reuse() {
    let m = mock().await;
    let p = connected(&m).await;
    let mut ftp = p.files().await.unwrap();
    // Several transfers on one session: each data connection must resume TLS.
    for i in 0..5 {
        ftp.upload_bytes(format!("file {i}").as_bytes(), &format!("/f{i}.3mf"), |_, _| {})
            .await
            .unwrap();
    }
    let names: Vec<String> = ftp
        .list("/")
        .await
        .unwrap()
        .into_iter()
        .filter(|f| !f.is_dir)
        .map(|f| f.name)
        .collect();
    assert_eq!(names, vec!["f0.3mf", "f1.3mf", "f2.3mf", "f3.3mf", "f4.3mf"]);
    assert_eq!(ftp.download("/f3.3mf").await.unwrap(), b"file 3");
    assert_eq!(ftp.size("/f3.3mf").await.unwrap(), 6);
    ftp.delete("/f3.3mf").await.unwrap();
    assert!(ftp.download("/f3.3mf").await.unwrap_err().is_not_found());
    ftp.quit().await.unwrap();
    assert_eq!(p.list_files().await.unwrap().iter().filter(|f| !f.is_dir).count(), 4);
}

#[tokio::test]
async fn camera_frames() {
    let m = mock().await;
    let p = connected(&m).await;
    let mut cam = p.camera().await.unwrap();
    for i in 1..=3 {
        let f = cam.next_frame().await.unwrap();
        assert_eq!(f.index, i);
        assert!(f.jpeg.starts_with(&[0xFF, 0xD8]));
    }
}

#[tokio::test]
async fn wrong_access_code_fails_fast_everywhere() {
    let m = mock().await;
    let mut i = info(&m);
    i.access_code = "00000000".into();
    let p = Printer::connect(i).unwrap();
    assert_eq!(
        p.wait_connected(WAIT).await,
        Err(Connection::Failed(FatalReason::BadAccessCode))
    );
    assert!(
        matches!(p.files().await, Err(p1s_core::Error::Ftps(bambu_ftps_err)) if bambu_ftps_err.to_string().contains("access code"))
    );
    let mut cam = p.camera().await.unwrap();
    assert!(cam.next_frame().await.is_err());
}

#[tokio::test]
async fn changed_certificate_is_rejected() {
    let m = mock().await;
    let mut i = info(&m);
    // Pretend we pinned a different printer earlier.
    i.cert_fingerprint = Some("ab".repeat(32));
    let p = Printer::connect(i).unwrap();
    match p.wait_connected(WAIT).await {
        Err(Connection::Failed(FatalReason::CertificateChanged(msg))) => {
            assert!(msg.contains("certificate changed"))
        }
        other => panic!("expected certificate failure, got {other:?}"),
    }
    assert!(p.files().await.is_err(), "FTPS refuses the unpinned certificate too");
}

async fn start_on_port(cfg: &MockConfig) -> MockPrinter {
    // The previous instance's port can take a moment to free up.
    for _ in 0..100 {
        match MockPrinter::start(cfg.clone()).await {
            Ok(m) => return m,
            Err(_) => tokio::time::sleep(Duration::from_millis(50)).await,
        }
    }
    panic!("port never freed");
}

#[tokio::test]
async fn reconnects_after_printer_restart() {
    let mut cfg = MockConfig::for_tests();
    // A real printer keeps its certificate across power cycles.
    cfg.identity = Some(p1s_mock::Identity::generate(&cfg.serial).unwrap());
    let first = MockPrinter::start(cfg.clone()).await.unwrap();
    cfg.mqtt_port = first.mqtt_addr.port();
    let p = Printer::connect(info(&first)).unwrap();
    p.wait_connected(WAIT).await.unwrap();

    drop(first);
    let mut conn = p.connection();
    tokio::time::timeout(WAIT, async {
        while matches!(*conn.borrow_and_update(), Connection::Connected) {
            conn.changed().await.unwrap();
        }
    })
    .await
    .expect("notices the printer going away");
    assert!(matches!(*conn.borrow(), Connection::Reconnecting { .. }));

    let _second = start_on_port(&cfg).await;
    p.wait_connected(Duration::from_secs(20))
        .await
        .expect("reconnects with backoff");
    p.wait_for_status(WAIT).await.unwrap();
}

#[tokio::test]
async fn ftps_works_when_server_only_speaks_tls13() {
    // Exercise the fallback path and the reconnect-on-522 retry, since a
    // TLS 1.3 session runs out of single-use tickets after a few transfers.
    let mut cfg = MockConfig::for_tests();
    cfg.tls13_only = true;
    let m = MockPrinter::start(cfg).await.unwrap();
    let p = connected(&m).await;
    let mut ftp = p.files().await.unwrap();
    for i in 0..6 {
        ftp.upload_bytes(b"data", &format!("t{i}.3mf"), |_, _| {})
            .await
            .unwrap();
    }
    assert_eq!(ftp.list("/").await.unwrap().iter().filter(|f| !f.is_dir).count(), 6);
}

#[tokio::test]
async fn wake_recovers_a_link_that_died_silently() {
    let m = mock().await;
    let p = connected(&m).await;
    assert!(
        p.wake_with(Duration::ZERO, Duration::from_secs(2)).await,
        "a live link answers"
    );
    assert_eq!(m.mqtt_sessions(), 1);

    // The socket stays open but nothing flows, as after an iPad sleeps on Wi-Fi.
    m.silence_open_connections();
    // A report already on its way when the link went quiet can still land;
    // after a real sleep there is none in flight.
    tokio::time::sleep(Duration::from_millis(150)).await;
    let started = std::time::Instant::now();
    assert!(
        !p.wake_with(Duration::ZERO, Duration::from_millis(500)).await,
        "the dead link is noticed"
    );
    tokio::time::sleep(Duration::from_millis(50)).await;
    p.wait_connected(WAIT).await.expect("reconnects");
    assert_eq!(m.mqtt_sessions(), 2);
    tokio::time::timeout(WAIT, async {
        while p.last_report_age().is_none_or(|a| a > Duration::from_millis(300)) {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .expect("reports flow on the new link");
    assert!(
        started.elapsed() < Duration::from_secs(5),
        "much quicker than keep-alive"
    );
    p.command(Command::SetLight(Light::Chamber, false))
        .await
        .expect("commands work again");
}

#[tokio::test]
async fn wake_skips_the_backoff_wait() {
    let mut cfg = MockConfig::for_tests();
    cfg.identity = Some(p1s_mock::Identity::generate(&cfg.serial).unwrap());
    let m = MockPrinter::start(cfg.clone()).await.unwrap();
    cfg.mqtt_port = m.mqtt_addr.port();
    let p = connected(&m).await;
    drop(m);
    // Let the client fail a few times so its backoff grows to 4 s.
    tokio::time::sleep(Duration::from_millis(3500)).await;
    let m2 = start_on_port(&cfg).await;
    let started = std::time::Instant::now();
    p.wake().await;
    p.wait_connected(WAIT).await.expect("reconnects");
    assert!(
        started.elapsed() < Duration::from_secs(2),
        "took {:?}",
        started.elapsed()
    );
    drop(m2);
}

/// What the critical warning's controls send: both heaters off and every
/// fan at full, against the fake printer.
#[tokio::test]
async fn warning_controls_turn_heaters_off_and_fans_up() {
    let m = mock().await;
    let p = connected(&m).await;
    p.command(Command::SetNozzleTemp(220)).await.unwrap();
    p.command(Command::SetBedTemp(60)).await.unwrap();
    wait_until(&p, "heaters on", |s| {
        s.nozzle_target == Some(220.0) && s.bed_target == Some(60.0)
    })
    .await;

    assert_eq!(p.command(Command::SetNozzleTemp(0)).await.unwrap(), Outcome::Confirmed);
    assert_eq!(p.command(Command::SetBedTemp(0)).await.unwrap(), Outcome::Confirmed);
    for fan in [p1s_core::Fan::Part, p1s_core::Fan::Aux, p1s_core::Fan::Chamber] {
        p.command(Command::SetFan(fan, 100)).await.unwrap();
    }
    wait_until(&p, "heaters off", |s| {
        s.nozzle_target == Some(0.0) && s.bed_target == Some(0.0)
    })
    .await;
    wait_until(&p, "fans at full", |s| {
        s.part_fan_percent == Some(100) && s.aux_fan_percent == Some(100) && s.chamber_fan_percent == Some(100)
    })
    .await;
}

/// Developer Mode off on current firmware: the upload works and the print
/// command is acknowledged, but the printer never starts and reports HMS
/// 0500_0500_0001_0007. The app relies on that code to explain it.
#[tokio::test]
async fn developer_mode_off_leaves_the_printer_idle_with_its_code() {
    let m = mock().await;
    m.with_state(|s| s.developer_mode = false);
    let p = connected(&m).await;
    let bytes = sliced_3mf(&[1]);
    p.upload_and_print(&bytes, "cube.gcode.3mf", PrintOptions::new("cube"), |_, _| {})
        .await
        .expect("the printer takes the file and acknowledges the command");
    wait_until(&p, "verification code reported", |s| {
        s.hms.iter().any(|h| h.id() == "0500_0500_0001_0007")
    })
    .await;
    let s = p.current_status();
    assert!(
        !s.state.as_ref().is_some_and(|st| st.is_active()),
        "never started: {:?}",
        s.state
    );
}
