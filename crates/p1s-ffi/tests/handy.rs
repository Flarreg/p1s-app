//! The Bambu Handy style tools and failure detection against the demo printer.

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

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn ams_options_versions_and_timelapses() {
    let mut cfg = MockConfig::demo(40.0);
    cfg.tick = Duration::from_millis(40);
    let m = MockPrinter::start(cfg).await.unwrap();
    let session = PrinterSession::new(settings(&m)).unwrap();
    session.wait_connected(10).await.unwrap();
    eventually("first status", || session.status().has_data).await;
    let s = session.status();
    assert_eq!(s.ams[0].trays[0].filament_id.as_deref(), Some("GFA00"));
    assert_eq!(s.ams_read_on_insert, Some(true));

    session.change_filament(1, 220).await.unwrap();
    eventually("slot 2 loaded", || session.status().active_tray == Some(1)).await;
    session.unload_filament().await.unwrap();
    eventually("unloaded", || session.status().active_tray.is_none()).await;

    session
        .set_tray_filament(TrayFilamentSetting {
            tray: 3,
            filament_id: "GFG99".into(),
            material: "PETG".into(),
            color_hex: "2850E0".into(),
            nozzle_min: 220,
            nozzle_max: 260,
        })
        .await
        .unwrap();
    eventually("slot 4 set", || {
        let t = &session.status().ams[0].trays[3];
        t.loaded && t.name.as_deref() == Some("Generic PETG") && t.color_hex.as_deref() == Some("2850E0")
    })
    .await;
    assert!(session
        .set_tray_filament(TrayFilamentSetting {
            tray: 3,
            filament_id: "GFG99".into(),
            material: "PETG\"}".into(),
            color_hex: "2850E0".into(),
            nozzle_min: 220,
            nozzle_max: 260,
        })
        .await
        .is_err());

    session.set_ams_options(0, false, true, false).await.unwrap();
    eventually("AMS options", || {
        let s = session.status();
        s.ams_read_on_insert == Some(false) && s.ams_read_at_power_on == Some(true)
    })
    .await;
    session.set_print_options(None, Some(true)).await.unwrap();
    session.calibrate(true, false, false).await.unwrap();
    assert!(session.calibrate(false, false, false).await.is_err());
    // Cold nozzle: extruding is refused before anything is sent.
    assert!(matches!(session.extrude(10.0).await, Err(P1sError::Invalid { .. })));

    let versions = session.firmware_versions().await.unwrap();
    assert!(versions.iter().any(|v| v.name == "ota" && v.version.is_some()));

    let root = session.list_folder("/".into()).await.unwrap();
    assert!(root.iter().any(|f| f.is_dir && f.name == "timelapse"));
    let videos = session.list_folder("/timelapse".into()).await.unwrap();
    let video = videos
        .iter()
        .find(|f| f.name.ends_with(".avi"))
        .expect("sample timelapse");
    let bytes = session
        .download_file(format!("/timelapse/{}", video.name))
        .await
        .unwrap();
    let index = timelapse_index(bytes.clone()).unwrap();
    assert!(index.offsets.len() >= 40);
    let (o, l) = (index.offsets[0] as usize, index.lengths[0] as usize);
    assert_eq!(&bytes[o..o + 2], &[0xFF, 0xD8]);
    assert_eq!(&bytes[o + l - 2..o + l], &[0xFF, 0xD9]);
    assert!(timelapse_index(vec![1, 2, 3]).is_err());
    session.close().await;
}

#[derive(Default)]
struct Frames(std::sync::Mutex<Vec<Vec<u8>>>);

impl CameraObserver for Frames {
    fn on_frame(&self, jpeg: Vec<u8>) {
        self.0.lock().unwrap().push(jpeg);
    }
    fn on_camera_stopped(&self, _message: String) {}
}

/// The demo's spaghetti, seen through the real camera stream.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn failure_watch_sees_demo_spaghetti() {
    let mut cfg = MockConfig::demo(1.0);
    cfg.tick = Duration::from_millis(40);
    cfg.camera_interval = Duration::from_millis(60);
    let m = MockPrinter::start(cfg).await.unwrap();
    let cube = demo_sample_prints().into_iter().next().unwrap();
    let session = PrinterSession::new(settings(&m)).unwrap();
    session.wait_connected(10).await.unwrap();
    eventually("first status", || session.status().has_data).await;
    session
        .print_file(cube.data, cube.file_name, default_print_request(1), None)
        .await
        .unwrap();
    // Skip the preparation: jump into the print a little way.
    m.with_state(|s| {
        s.gcode_state = "RUNNING".into();
        s.stage = 0;
        s.progress = 8.0;
        s.pace = 0.0;
        s.nozzle = s.nozzle_target;
        s.bed = s.bed_target;
    });
    eventually("printing", || session.status().state == JobState::Printing).await;

    let watch = FailureWatch::new(WatchSensitivity::Normal);
    let frames = std::sync::Arc::new(Frames::default());
    session.start_camera(frames.clone());
    let mut fed = 0;
    let mut feed = |watch: &FailureWatch, n: usize| {
        let mut taken = 0;
        while taken < n {
            let frame = frames.0.lock().unwrap().pop();
            if let Some(f) = frame {
                watch.update_status(session.status());
                watch.add_frame(f).unwrap();
                taken += 1;
                fed += 1;
            } else {
                std::thread::sleep(Duration::from_millis(20));
            }
        }
    };
    feed(&watch, 8);
    let v = watch.verdict();
    assert_eq!(v.mode, WatchMode::Watching);
    assert!(
        v.findings.iter().all(|f| f.level < WatchLevel::Watch),
        "{:?}",
        v.findings
    );

    m.inject(Fault::Spaghetti).unwrap();
    m.with_state(|s| s.progress = 14.0);
    let mut alert = false;
    for _ in 0..12 {
        feed(&watch, 1);
        if watch
            .verdict()
            .findings
            .first()
            .is_some_and(|f| f.level == WatchLevel::Alert)
        {
            alert = true;
            break;
        }
    }
    assert!(alert, "no alert after {fed} frames: {:?}", watch.verdict());
    session.stop_camera();
    session.close().await;
}

/// Skip Parts: the part list from the file, the skip command, and the
/// printer's list of skipped parts coming back in the status.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn skip_parts_on_the_demo() {
    let mut cfg = MockConfig::demo(1.0);
    cfg.tick = Duration::from_millis(40);
    let m = MockPrinter::start(cfg).await.unwrap();
    let four = demo_sample_prints()
        .into_iter()
        .find(|s| s.title == "Four test cubes")
        .unwrap();
    let plates = job_parts(four.data.clone()).unwrap();
    assert_eq!(plates.len(), 1);
    assert_eq!(plates[0].parts.len(), 4);
    assert_eq!(plates[0].parts[3].bbox.len(), 4);
    assert!(job_parts(b"not a zip".to_vec()).is_err());

    let session = PrinterSession::new(settings(&m)).unwrap();
    session.wait_connected(10).await.unwrap();
    eventually("first status", || session.status().has_data).await;
    assert!(session.skip_parts(vec![1]).await.is_err(), "nothing is printing");
    session
        .print_file(four.data, four.file_name.clone(), default_print_request(1), None)
        .await
        .unwrap();
    eventually("job started", || session.status().job_active).await;
    assert_eq!(session.status().gcode_file.as_deref(), Some(four.file_name.as_str()));
    session.skip_parts(vec![3, 2, 3]).await.unwrap();
    eventually("parts skipped", || session.status().skipped_parts == vec![2, 3]).await;
}
