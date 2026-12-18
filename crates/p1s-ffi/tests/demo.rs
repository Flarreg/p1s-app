//! The demo printer, driven through the same Swift API the app uses.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use p1s_ffi::*;
use p1s_mock::{Fault, MockConfig, MockPrinter};

fn settings(m: &MockPrinter) -> PrinterSettings {
    PrinterSettings {
        name: "Demo P1S".into(),
        host: "127.0.0.1".into(),
        serial: m.serial.clone(),
        access_code: m.access_code.clone(),
        cert_fingerprint: Some(m.fingerprint.clone()),
        mqtt_port: Some(m.mqtt_addr.port()),
        ftps_port: Some(m.ftps_addr.port()),
        camera_port: Some(m.camera_addr.port()),
    }
}

async fn eventually(what: &str, f: impl Fn() -> bool) {
    for _ in 0..400 {
        if f() {
            return;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    panic!("timed out waiting for {what}");
}

#[derive(Default)]
struct Frames(Mutex<Vec<Vec<u8>>>);

impl CameraObserver for Frames {
    fn on_frame(&self, jpeg: Vec<u8>) {
        self.0.lock().unwrap().push(jpeg);
    }
    fn on_camera_stopped(&self, _message: String) {}
}

/// A sample print from start to finish, with a filament runout, a speed
/// change and a dropped connection on the way.
#[tokio::test]
async fn sample_print_goes_through_every_stage() {
    let mut cfg = MockConfig::demo(40.0);
    cfg.tick = Duration::from_millis(40);
    let m = MockPrinter::start(cfg).await.unwrap();
    let samples = demo_sample_prints();
    assert_eq!(samples.len(), 2);
    let cube = samples
        .iter()
        .find(|s| s.file_name.starts_with("calibration-cube"))
        .unwrap();

    let session = PrinterSession::new(settings(&m)).unwrap();
    session.wait_connected(10).await.unwrap();
    eventually("first status", || session.status().has_data).await;
    assert_eq!(session.status().state, JobState::Idle);

    // The preview reads it like any sliced 3MF, and matches white PLA to slot 1.
    let preview = session.preview_print(cube.data.clone(), Some(1)).unwrap();
    assert!(preview.plates[0].print_minutes.is_some_and(|m| (10..=20).contains(&m)));
    assert!(preview.trays_matched);

    session
        .print_file(
            cube.data.clone(),
            cube.file_name.clone(),
            default_print_request(1),
            None,
        )
        .await
        .unwrap();
    eventually("heating the bed", || {
        session.status().stage_label.as_deref() == Some("Heatbed preheating")
    })
    .await;
    let s = session.status();
    assert_eq!(s.state, JobState::Preparing);
    assert_eq!((s.nozzle_target, s.bed_target), (Some(220.0), Some(55.0)));
    assert_eq!(s.total_layers, Some(100));

    eventually("printing", || {
        let s = session.status();
        s.state == JobState::Printing && s.layer.is_some_and(|l| l >= 1)
    })
    .await;
    let s = session.status();
    assert_eq!(s.active_tray, Some(0));
    assert!(s.remaining_minutes.is_some_and(|m| m > 0));

    // Runout: paused with the AMS code, until resumed with a "new spool".
    m.inject(Fault::FilamentRunout).unwrap();
    eventually("runout pause", || {
        let s = session.status();
        s.state == JobState::Paused && s.alerts.iter().any(|a| a.code == "0700_2000_0002_0001")
    })
    .await;
    assert_eq!(
        session.status().stage_label.as_deref(),
        Some("Paused: filament ran out")
    );
    assert_eq!(session.status().ams[0].trays[0].remaining_percent, Some(0));
    session.resume().await.unwrap();
    eventually("resumed with a full spool", || {
        let s = session.status();
        s.state == JobState::Printing && s.alerts.is_empty() && s.ams[0].trays[0].remaining_percent == Some(100)
    })
    .await;

    session.set_speed(PrintSpeed::Ludicrous).await.unwrap();
    eventually("ludicrous speed", || session.status().speed_percent == Some(166)).await;

    // The printer leaves the network and comes back; the app reconnects.
    m.go_offline(Duration::from_millis(600));
    eventually("link lost", || {
        !matches!(session.connection(), ConnectionState::Connected)
    })
    .await;
    eventually("link back", || {
        matches!(session.connection(), ConnectionState::Connected)
    })
    .await;

    m.finish_now().unwrap();
    eventually("finished", || session.status().state == JobState::Finished).await;
    let s = session.status();
    assert_eq!((s.percent, s.error_code.clone()), (Some(100), None));
    session.close().await;
}

#[tokio::test]
async fn faults_pause_and_stop_cancels_cleanly() {
    let mut cfg = MockConfig::demo(40.0);
    cfg.tick = Duration::from_millis(40);
    let m = MockPrinter::start(cfg).await.unwrap();
    assert!(m.inject(Fault::NozzleTemperature).is_err(), "no job, nothing to pause");

    let pen = demo_sample_prints()
        .into_iter()
        .find(|s| s.file_name.starts_with("pen"))
        .unwrap();
    let session = PrinterSession::new(settings(&m)).unwrap();
    session.wait_connected(10).await.unwrap();
    eventually("first status", || session.status().has_data).await;
    session
        .print_file(pen.data, pen.file_name, default_print_request(1), None)
        .await
        .unwrap();
    eventually("PETG temperatures", || {
        let s = session.status();
        s.nozzle_target == Some(250.0) && s.bed_target == Some(70.0)
    })
    .await;
    // Pink PETG is in slot 3.
    assert_eq!(session.status().active_tray, Some(2));

    m.inject(Fault::HeatbreakFan).unwrap();
    eventually("heatbreak fan pause", || {
        session.status().stage_label.as_deref() == Some("Paused: low speed of heatbreak fan")
    })
    .await;
    session.stop().await.unwrap();
    eventually("cancelled", || session.status().state == JobState::Failed).await;
    // A cancellation isn't shown as an error.
    assert_eq!(session.status().error_code, None);
    session.close().await;
}

/// The app's own entry points: start, connect, camera, stop.
#[tokio::test]
async fn built_in_demo_printer_connects_like_a_real_one() {
    let s = start_demo_printer(DemoPace::Quick).await.unwrap();
    assert!(is_demo_printer(s.serial.clone()));
    assert!(!is_demo_printer("01P00A000000001".into()));
    assert!(demo_printer_running());
    // A second start keeps the same printer.
    let again = start_demo_printer(DemoPace::RealTime).await.unwrap();
    assert_eq!(again.mqtt_port, s.mqtt_port);
    validate_settings(s.clone()).unwrap();

    let session = PrinterSession::new(s).unwrap();
    session.wait_connected(10).await.unwrap();
    let files = session.list_files().await.unwrap();
    for name in ["calibration-cube.gcode.3mf", "pen-holder.gcode.3mf"] {
        assert!(files.iter().any(|f| f.name == name), "{name} on the SD card");
    }
    assert!(matches!(
        trigger_demo_event(DemoEvent::FinishNow),
        Err(P1sError::Refused { .. })
    ));

    let frames = Arc::new(Frames::default());
    session.start_camera(frames.clone());
    eventually("a camera picture", || !frames.0.lock().unwrap().is_empty()).await;
    let first = frames.0.lock().unwrap()[0].clone();
    assert!(first.starts_with(&[0xFF, 0xD8]), "JPEG");
    session.stop_camera();
    session.close().await;

    stop_demo_printer();
    assert!(!demo_printer_running());
}
