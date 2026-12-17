//! The model library and print queue, driven through the Swift API against
//! the simulated P1S.

use std::io::Write;
use std::time::Duration;

use p1s_ffi::*;
use p1s_mock::{MockConfig, MockPrinter};

fn settings(m: &MockPrinter) -> PrinterSettings {
    PrinterSettings {
        name: "Mock".into(),
        host: "127.0.0.1".into(),
        serial: m.serial.clone(),
        access_code: m.access_code.clone(),
        cert_fingerprint: None,
        mqtt_port: Some(m.mqtt_addr.port()),
        ftps_port: Some(m.ftps_addr.port()),
        camera_port: Some(m.camera_addr.port()),
    }
}

fn sliced_3mf() -> Vec<u8> {
    let info = r##"<config><plate><metadata key="index" value="1"/><metadata key="prediction" value="1800"/>
        <filament id="1" type="PETG" color="#FF0000" used_g="5"/></plate></config>"##;
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut z = zip::ZipWriter::new(&mut buf);
        let o = zip::write::SimpleFileOptions::default();
        z.start_file("Metadata/slice_info.config", o).unwrap();
        z.write_all(info.as_bytes()).unwrap();
        z.start_file("Metadata/plate_1.gcode", o).unwrap();
        z.write_all(b"G28\n").unwrap();
        z.finish().unwrap();
    }
    buf.into_inner()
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

#[tokio::test]
async fn queue_prints_copies_and_waits_for_a_clear_plate() {
    let m = MockPrinter::start(MockConfig::for_tests()).await.unwrap();
    let dir = tempfile::tempdir().unwrap();
    let lib = PrintLibrary::open(dir.path().to_string_lossy().into_owned()).unwrap();

    let model = lib
        .add_model(sliced_3mf(), "Cable clip".into(), Some("Printables".into()), None)
        .unwrap();
    assert_eq!(model.plates[0].print_minutes, Some(30));
    lib.set_favorite(model.id.clone(), true).unwrap();
    assert_eq!(lib.models(true, "clip".into()).len(), 1);
    assert!(lib.models(false, "bracket".into()).is_empty());

    let entry = lib.enqueue(model.id.clone(), default_print_request(1), 2).unwrap();
    assert_eq!(entry.model_name, "Cable clip");
    assert_eq!(entry.state, QueueState::Waiting);
    // Unsliced plates are refused up front.
    assert!(lib.enqueue(model.id.clone(), default_print_request(2), 1).is_err());

    let session = PrinterSession::new(settings(&m)).unwrap();
    session.wait_connected(10).await.unwrap();
    eventually("first status", || session.status().has_data).await;
    assert_eq!(
        lib.next(session.clone()),
        QueueNext::Ready {
            item_id: entry.id.clone()
        }
    );

    lib.start_next(session.clone(), None).await.unwrap();
    eventually("printing", || session.status().job_active).await;
    let notices = lib.observe(session.clone()).unwrap();
    assert!(notices.iter().all(|n| !matches!(n, QueueNotice::Failed { .. })));
    assert_eq!(
        lib.next(session.clone()),
        QueueNext::Printing {
            item_id: entry.id.clone()
        }
    );
    assert_eq!(lib.queue()[0].state, QueueState::Printing);
    // A second start while printing is refused, not queued twice.
    assert!(matches!(
        lib.start_next(session.clone(), None).await,
        Err(P1sError::Busy { .. })
    ));

    // The print finishes: one copy left, and the queue waits for a clear plate.
    m.with_state(|s| {
        s.gcode_state = "FINISH".into();
        s.percent = 100;
    });
    eventually("finished", || !session.status().job_active).await;
    let notices = lib.observe(session.clone()).unwrap();
    assert!(notices
        .iter()
        .any(|n| matches!(n, QueueNotice::Finished { copies_left: 1, model_name, .. } if model_name == "Cable clip")));
    assert_eq!(
        lib.next(session.clone()),
        QueueNext::ClearPlate {
            next_item_id: entry.id.clone()
        }
    );
    match lib.start_next(session.clone(), None).await {
        Err(P1sError::Busy { message }) => assert!(message.contains("clear")),
        other => panic!("expected a clear-plate refusal, got {other:?}"),
    }

    lib.confirm_plate_clear().unwrap();
    assert_eq!(
        lib.next(session.clone()),
        QueueNext::Ready {
            item_id: entry.id.clone()
        }
    );
    lib.start_next(session.clone(), None).await.unwrap();
    eventually("printing again", || session.status().job_active).await;

    // The library survives a reopen, with the print counted.
    drop(lib);
    let lib = PrintLibrary::open(dir.path().to_string_lossy().into_owned()).unwrap();
    assert!(lib.models(false, String::new())[0].print_count >= 1);
    assert_eq!(lib.queue()[0].copies, 1);
    session.close().await;
}

#[test]
fn shapes_for_the_3d_preview() {
    // A sliced file with only G-code has nothing to show, which isn't an error.
    let dir = tempfile::tempdir().unwrap();
    let lib = PrintLibrary::open(dir.path().to_string_lossy().into_owned()).unwrap();
    let model = lib.add_model(sliced_3mf(), "Gcode only".into(), None, None).unwrap();
    assert!(lib.shape(model.id.clone(), 1).unwrap().is_none());

    // A 300 mm long triangle: drawn, and too big for the plate.
    let stl = "solid t\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 300 0 0\nvertex 0 10 5\nendloop\nendfacet\nendsolid t\n";
    let s = model_shape("t.stl".into(), stl.as_bytes().to_vec(), 1)
        .unwrap()
        .unwrap();
    assert_eq!((s.vertex_count, s.triangle_count, s.source_triangles), (3, 1, 1));
    assert_eq!(s.positions.len(), 36);
    assert_eq!(s.indices.len(), 12);
    assert_eq!((s.width_mm, s.depth_mm, s.height_mm), (300.0, 10.0, 5.0));
    assert_eq!((s.center_x_mm, s.center_y_mm), (150.0, 5.0));
    assert!(!s.fits_build_volume);
    assert_eq!(s.color_hex, None);
    let x0 = f32::from_le_bytes(s.positions[0..4].try_into().unwrap());
    assert_eq!(x0, -150.0, "centred on the footprint");

    assert!(model_shape("notes.txt".into(), b"hello".to_vec(), 1).is_err());
}

#[test]
fn print_paths_for_the_layer_view() {
    let dir = tempfile::tempdir().unwrap();
    let lib = PrintLibrary::open(dir.path().to_string_lossy().into_owned()).unwrap();
    // The test file's G-code only homes the printer: nothing to draw.
    let model = lib.add_model(sliced_3mf(), "Homing only".into(), None, None).unwrap();
    assert!(lib.print_path(model.id.clone(), 1).unwrap().is_none());
    assert!(lib.has_print_path(model.id.clone(), 1));
    assert!(!lib.has_print_path(model.id.clone(), 2));

    let gcode =
        "M83\n; CHANGE_LAYER\n; FEATURE: Outer wall\nG1 X10 Y10 Z.2 F9000\nG1 X30 Y10 E1 F3000\nG1 X30 Y30 E1\n\
                 ; CHANGE_LAYER\n; FEATURE: Sparse infill\nG1 X10 Y30 Z.4 F9000\nG1 X30 Y10 E1\n";
    let p = model_print_path("part.gcode".into(), gcode.as_bytes().to_vec(), 1)
        .unwrap()
        .unwrap();
    assert_eq!((p.vertex_count, p.segment_count), (5, 3));
    assert_eq!(p.positions.len(), 5 * 12);
    assert_eq!(p.feature_colors.len(), 5 * 4);
    assert_eq!(p.filament_colors.len(), 5 * 4);
    assert_eq!(p.indices.len(), 3 * 8);
    assert_eq!(p.layers.len(), 2);
    assert_eq!((p.layers[0].end_segment, p.layers[1].end_segment), (2, 3));
    assert_eq!((p.min_x_mm, p.max_x_mm, p.max_z_mm), (10.0, 30.0, 0.4));
    assert_eq!(p.features[0].name, "Outer wall");
    assert_eq!(p.features[0].color_hex, "E8743B");
    assert_eq!(p.features[1].segments, 1);
    // Speed view and line-type hiding buffers.
    assert_eq!(p.speed_colors.len(), 5 * 4);
    assert_eq!(
        p.segment_features,
        vec![p.features[0].code, p.features[0].code, p.features[1].code]
    );
    assert_eq!(p.speed_ramp.len(), 5);
    // The infill keeps the travel feed rate, F9000 = 150 mm/s.
    assert_eq!((p.speed_min_mm_s, p.speed_max_mm_s), (50.0, 150.0));
    assert!((p.features[0].filament_mm - 2.0).abs() < 1e-4);
    // A mesh file has no print path.
    let stl = "solid t\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 1 0 0\nvertex 0 1 0\nendloop\nendfacet\nendsolid t\n";
    assert!(model_print_path("t.stl".into(), stl.as_bytes().to_vec(), 1)
        .unwrap()
        .is_none());
    assert!(!model_has_print_path("t.stl".into(), stl.as_bytes().to_vec(), 1));
    assert!(model_has_print_path("part.gcode".into(), gcode.as_bytes().to_vec(), 1));
}
