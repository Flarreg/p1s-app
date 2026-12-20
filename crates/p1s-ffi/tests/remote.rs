//! Remote control, printer settings, motor music and alerts against the demo
//! printer, including the ways a power user would try to break them.

use std::time::Duration;

use p1s_ffi::*;
use p1s_mock::{MockConfig, MockPrinter};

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

async fn connect() -> (MockPrinter, std::sync::Arc<PrinterSession>) {
    let mut cfg = MockConfig::demo(40.0);
    cfg.tick = Duration::from_millis(40);
    let m = MockPrinter::start(cfg).await.unwrap();
    let session = PrinterSession::new(settings(&m)).unwrap();
    session.wait_connected(10).await.unwrap();
    eventually("first status", || session.status().has_data).await;
    (m, session)
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn remote_control_moves_and_limits() {
    let (m, session) = connect().await;
    session.home().await.unwrap();
    eventually("homed", || m.state().homed).await;

    session.move_to(Some(20.0), Some(30.0), None, 6000).await.unwrap();
    eventually("at 20,30", || m.state().pos[..2] == [20.0, 30.0]).await;

    // Out of range values are refused before they reach the printer.
    assert!(session.move_to(Some(-5.0), None, None, 6000).await.is_err());
    assert!(session.move_to(Some(f32::NAN), None, None, 6000).await.is_err());
    assert!(session.move_to(None, None, Some(400.0), 6000).await.is_err());
    assert!(session.jog_at(1.0, 0.0, 0.0, 0).await.is_err(), "zero speed");
    assert!(session.jog_at(1.0, 0.0, 0.0, 999_999).await.is_err(), "absurd speed");
    assert!(session.jog_at(f32::INFINITY, 0.0, 0.0, 3000).await.is_err());

    // Twenty rapid taps toward the left edge: the soft limits stop it at 0.
    let mut taps = Vec::new();
    for _ in 0..20 {
        taps.push(session.jog_at(-10.0, 0.0, 0.0, 6000));
    }
    for t in taps {
        t.await.unwrap();
    }
    eventually("stopped at the left edge", || m.state().pos[0] == 0.0).await;
    assert!(m.state().clamped_moves > 0);

    // A traced outline lowers the bed first and ends on its last point.
    let pts = vec![
        BedPoint { x: 50.0, y: 50.0 },
        BedPoint { x: 100.0, y: 50.0 },
        BedPoint { x: 100.0, y: 90.0 },
        BedPoint { x: 50.0, y: 90.0 },
        BedPoint { x: 50.0, y: 50.0 },
    ];
    let z_before = m.state().pos[2];
    session.trace_path(pts, 5.0, 3000).await.unwrap();
    eventually("traced", || m.state().pos == [50.0, 50.0, z_before + 5.0]).await;
    assert!(session
        .trace_path(vec![BedPoint { x: 1.0, y: 1.0 }], 5.0, 3000)
        .await
        .is_err());

    // Nothing moves while a job is loaded.
    m.with_state(|s| s.gcode_state = "RUNNING".into());
    m.publish_now();
    eventually("printing", || session.status().job_active).await;
    let before = m.state().pos;
    for r in [
        session.jog_at(5.0, 0.0, 0.0, 3000).await,
        session.move_to(Some(128.0), None, None, 3000).await,
        session
            .trace_path(
                vec![BedPoint { x: 1.0, y: 1.0 }, BedPoint { x: 9.0, y: 9.0 }],
                0.0,
                3000,
            )
            .await,
    ] {
        assert!(matches!(r, Err(P1sError::Busy { .. })), "{r:?}");
    }
    assert_eq!(m.state().pos, before);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn printer_settings_are_confirmed_by_the_printer() {
    let (m, session) = connect().await;
    session.set_nozzle(0.6, NozzleMaterial::HardenedSteel).await.unwrap();
    eventually("nozzle reported", || {
        let s = session.status();
        s.nozzle_diameter.as_deref() == Some("0.6") && s.nozzle_type.as_deref() == Some("hardened_steel")
    })
    .await;
    assert!(session.set_nozzle(0.5, NozzleMaterial::StainlessSteel).await.is_err());

    session.set_camera_timelapse(true).await.unwrap();
    eventually("timelapse on", || session.status().timelapse == Some(true)).await;
    session.set_camera_recording(false).await.unwrap();
    eventually("recording off", || session.status().camera_recording == Some(false)).await;

    session
        .set_spaghetti_detection(true, Some(false), Some(DetectionSensitivity::High))
        .await
        .unwrap();
    eventually("spaghetti setting reported", || {
        let s = session.status();
        s.spaghetti_detection == Some(true)
            && s.spaghetti_pauses_print == Some(false)
            && s.spaghetti_sensitivity == Some(DetectionSensitivity::High)
    })
    .await;

    session.blink_light().await.unwrap();
    eventually("light flashed", || m.state().light_flashes == 1).await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn motor_music_plays_inside_the_swing() {
    let (m, session) = connect().await;
    let tune = MotorTune {
        notes: vec![
            TuneNote {
                frequency_hz: 440.0,
                duration_ms: 300,
            },
            TuneNote {
                frequency_hz: 0.0,
                duration_ms: 100,
            },
            TuneNote {
                frequency_hz: 660.0,
                duration_ms: 300,
            },
        ],
        total_ms: 700,
        approximate: false,
        trimmed: false,
    };
    session.home().await.unwrap();
    session.play_tune(tune.clone()).await.unwrap();
    eventually("tune played", || {
        (m.state().pos[0] - 128.0).abs() <= 60.0 && m.state().pos[1] == 128.0
    })
    .await;
    // An empty tune is refused rather than sent.
    let silent = MotorTune {
        notes: vec![TuneNote {
            frequency_hz: 0.0,
            duration_ms: 100,
        }],
        ..tune.clone()
    };
    assert!(session.play_tune(silent).await.is_err());
    m.with_state(|s| s.gcode_state = "RUNNING".into());
    m.publish_now();
    eventually("printing", || session.status().job_active).await;
    assert!(matches!(session.play_tune(tune).await, Err(P1sError::Busy { .. })));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn alerts_raise_and_clear_with_the_printer() {
    let (m, session) = connect().await;
    let t = default_alert_thresholds();
    let ids = |s: &PrinterSession| -> Vec<(String, AlertLevel)> {
        evaluate_alerts(Some(s.status()), vec![], t, vec![])
            .into_iter()
            .map(|a| (a.id, a.level))
            .collect()
    };
    assert!(
        ids(&session).is_empty(),
        "a healthy printer raises nothing: {:?}",
        ids(&session)
    );

    type SetCondition = Box<dyn Fn(&mut p1s_mock::SimState, bool)>;
    let cases: Vec<(&str, AlertLevel, SetCondition)> = vec![
        ("sd:missing", AlertLevel::Serious, Box::new(|s, on| s.sd_card = !on)),
        (
            "ams:0:humidity",
            AlertLevel::Serious,
            Box::new(|s, on| s.ams_humidity = if on { 1 } else { 4 }),
        ),
        (
            "hms:0300_0100_0001_0001",
            AlertLevel::Critical,
            Box::new(|s, on| s.fatal_error = on),
        ),
        (
            "fan:heatbreak",
            AlertLevel::Critical,
            Box::new(|s, on| {
                s.hotend_fan_stopped = on;
                s.nozzle = if on { 200.0 } else { 25.0 };
                s.nozzle_target = if on { 200.0 } else { 0.0 };
            }),
        ),
    ];
    for (id, level, set) in &cases {
        m.with_state(|s| set(s, true));
        m.publish_now();
        eventually(&format!("{id} raised"), || {
            ids(&session).iter().any(|(i, l)| i == id && l == level)
        })
        .await;
        let gate = print_gate(evaluate_alerts(Some(session.status()), vec![], t, vec![]));
        match level {
            AlertLevel::Critical => assert!(matches!(gate, PrintGate::Critical { .. }), "{id}: {gate:?}"),
            _ => assert!(matches!(gate, PrintGate::Confirm { .. }), "{id}: {gate:?}"),
        }
        m.with_state(|s| set(s, false));
        m.publish_now();
        eventually(&format!("{id} cleared"), || !ids(&session).iter().any(|(i, _)| i == id)).await;
    }
    assert!(ids(&session).is_empty());
}

#[test]
fn ghost_replay_reads_a_layer() {
    let sample = demo_sample_prints().into_iter().next().unwrap();
    let path = ghost_layer_path(sample.file_name.clone(), sample.data.clone(), 1, 3, 200);
    assert!(path.len() >= 4 && path.len() <= 200, "{}", path.len());
    assert!(path
        .iter()
        .all(|p| (0.0..=256.0).contains(&p.x) && (0.0..=256.0).contains(&p.y)));
    // Past the last layer: the last layer. Junk: nothing.
    assert!(!ghost_layer_path(sample.file_name.clone(), sample.data.clone(), 1, 99_999, 200).is_empty());
    assert!(ghost_layer_path("x.stl".into(), vec![1, 2, 3], 1, 0, 200).is_empty());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn emergency_stop_sequence_is_accepted() {
    // The app's emergency stop: heaters off, fans to full, light on.
    let (_m, session) = connect().await;
    session.set_nozzle_temp(200).await.unwrap();
    session.set_bed_temp(60).await.unwrap();
    eventually("heating", || session.status().nozzle_target == Some(200.0)).await;
    session.set_nozzle_temp(0).await.unwrap();
    session.set_bed_temp(0).await.unwrap();
    session.set_fan(FanKind::Part, 100).await.unwrap();
    session.set_fan(FanKind::Aux, 100).await.unwrap();
    session.set_fan(FanKind::Chamber, 100).await.unwrap();
    session.set_light(true).await.unwrap();
    eventually("heaters off and fans up", || {
        let s = session.status();
        s.nozzle_target == Some(0.0)
            && s.bed_target == Some(0.0)
            && s.part_fan_percent.unwrap_or(0) >= 90
            && s.aux_fan_percent.unwrap_or(0) >= 90
            && s.chamber_fan_percent.unwrap_or(0) >= 90
    })
    .await;
}
