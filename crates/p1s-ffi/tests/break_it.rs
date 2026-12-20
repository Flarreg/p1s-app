//! Power-user abuse of the functions the Playground, search, purge and
//! print-maker screens call: empty, huge, NaN and junk input must give an
//! error or an empty answer, never a panic, and big inputs must stay fast.

use std::time::Instant;

use p1s_ffi::*;

fn pla() -> MakeMaterial {
    MakeMaterial {
        material: "PLA".into(),
        color_hex: "FFFFFF".into(),
        nozzle_c: 220,
        bed_c: 55,
    }
}

#[test]
fn print_maker_survives_junk() {
    // Pixel count that doesn't match the size, zero sizes, NaN and silly widths.
    for (px, w, h) in [
        (vec![], 0, 0),
        (vec![0; 10], 100, 100),
        (vec![0; 4], 2, 2),
        (vec![128; 9], 3, 3),
    ] {
        for width_mm in [f64::NAN, -10.0, 0.0, 1e9, 100.0] {
            let _ = make_lithophane(px.clone(), w, h, width_mm, 0.8, 3.0, pla());
            let _ = make_image_print(px.clone(), w, h, width_mm, 3, 0.5, pla());
        }
    }
    let _ = make_lithophane(vec![0; 16], 4, 4, 100.0, f32::NAN, f32::INFINITY, pla());
    let _ = make_lithophane(vec![0; 16], 4, 4, 100.0, 5.0, 1.0, pla());
    for levels in [0u8, 1, 255] {
        for detail in [f32::NAN, -1.0, 0.0, 1.0, 99.0] {
            let _ = make_image_print(vec![0; 64], 8, 8, 50.0, levels, detail, pla());
        }
    }
    // An all-white picture has nothing to print.
    assert!(make_image_print(vec![255; 64], 8, 8, 50.0, 3, 0.5, pla()).is_err());
    let odd = MakeMaterial {
        material: "".into(),
        color_hex: "zz".into(),
        nozzle_c: 9999,
        bed_c: 9999,
    };
    let _ = make_image_print(vec![0; 64], 8, 8, 50.0, 3, 0.5, odd);
    // Drawings: nothing, one point, NaN points, far off the bed.
    let p = |x: f32, y: f32| BedPoint { x, y };
    for strokes in [
        vec![],
        vec![vec![]],
        vec![vec![p(10.0, 10.0)]],
        vec![vec![p(f32::NAN, 5.0), p(5.0, f32::INFINITY)]],
        vec![vec![p(-500.0, -500.0), p(900.0, 900.0)]],
    ] {
        for line in [f64::NAN, 0.0, -1.0, 2.0, 500.0] {
            let _ = make_drawing_print(strokes.clone(), line, 1.6, pla());
        }
    }
}

#[test]
fn print_maker_is_fast_enough_for_an_ipad() {
    // The app decodes pictures to at most 320 px; a lithophane from that
    // should take well under a few seconds even in a debug build.
    let w = 320u32;
    let h = 240u32;
    let px: Vec<u8> = (0..w * h).map(|i| (i % 256) as u8).collect();
    let t = Instant::now();
    let made = make_lithophane(px.clone(), w, h, 100.0, 0.8, 3.0, pla()).unwrap();
    let litho = t.elapsed();
    let t = Instant::now();
    let quick = make_image_print(px, w, h, 80.0, 3, 0.4, pla()).unwrap();
    let image = t.elapsed();
    println!(
        "METRIC make lithophane_ms={} image_ms={} litho_bytes={} litho_minutes={} image_minutes={}",
        litho.as_millis(),
        image.as_millis(),
        made.bytes.len(),
        made.minutes,
        quick.minutes
    );
    assert!(litho.as_secs_f64() < 30.0, "lithophane took {litho:?}");
    assert!(made.grams > 0.0 && made.grams.is_finite());
    assert!(made.width_mm > 99.0 && made.width_mm < 101.0);
}

#[test]
fn music_survives_junk() {
    assert!(tune_from_midi(vec![]).is_err());
    assert!(tune_from_midi(vec![0xFF; 4096]).is_err());
    let mut fake = b"MThd\x00\x00\x00\x06\x00\x01\xFF\xFF\x00\x60".to_vec();
    fake.extend(b"MTrk\xFF\xFF\xFF\xFF");
    let _ = tune_from_midi(fake);
    assert!(tune_from_samples(vec![], 44_100).is_err());
    let _ = tune_from_samples(vec![f32::NAN; 44_100], 44_100);
    let _ = tune_from_samples(vec![0.5; 1000], 0);
    let _ = tune_from_samples(vec![1.0; 10], 1);
    // Ten minutes of audio at 44.1 kHz is about 26 million samples; keep
    // the test light with one minute of a sine.
    let rate = 22_050u32;
    let samples: Vec<f32> = (0..rate * 60)
        .map(|i| (i as f32 * 440.0 * std::f32::consts::TAU / rate as f32).sin() * 0.5)
        .collect();
    let t = Instant::now();
    let tune = tune_from_samples(samples, rate).unwrap();
    println!("METRIC pitch_one_minute_ms={}", t.elapsed().as_millis());
    assert!(tune.notes.iter().any(|n| (n.frequency_hz - 440.0).abs() < 15.0));
}

#[test]
fn paths_survive_junk() {
    let p = |x: f32, y: f32| BedPoint { x, y };
    assert!(simplify_path(vec![], 500).is_empty());
    let _ = simplify_path(vec![p(f32::NAN, 1.0), p(1.0, f32::NAN)], 0);
    let many: Vec<BedPoint> = (0..200_000)
        .map(|i| p((i % 256) as f32, (i / 256 % 256) as f32))
        .collect();
    let t = Instant::now();
    let out = simplify_path(many, 500);
    println!("METRIC simplify_200k_ms={}", t.elapsed().as_millis());
    assert!(out.len() <= 500);
    assert!(out
        .iter()
        .all(|q| (0.0..=256.0).contains(&q.x) && (0.0..=256.0).contains(&q.y)));
    let part = |b: Vec<f32>| PlatePart {
        id: 1,
        name: "x".into(),
        skipped: false,
        bbox: b,
    };
    let _ = footprint_path(vec![], 2.0);
    let _ = footprint_path(
        vec![part(vec![]), part(vec![f32::NAN; 4]), part(vec![1.0, 2.0])],
        f32::NAN,
    );
    let _ = footprint_path(vec![part(vec![-1000.0, -1000.0, 5000.0, 5000.0])], 1e9);
    assert!(ghost_layer_path("a.3mf".into(), vec![], 1, 5, 500).is_empty());
    assert!(ghost_layer_path("a.gcode".into(), b"G1 X1 Y1\nG1 X2".to_vec(), 0, u32::MAX, 0).len() <= 500);
}

#[test]
fn search_survives_junk() {
    let keys = vec!["type".to_string(), "in".to_string(), "date".to_string()];
    for text in [
        "",
        "   ",
        "type:",
        "in:\"",
        "\"\"\"",
        "date:yesterday date:last-year date:1999",
        &"x".repeat(10_000),
        "émoji 🧪 type:stl",
    ] {
        let q = parse_search(text.to_string(), keys.clone());
        let _ = search_items(q, vec![], 0);
    }
    let items: Vec<SearchItem> = (0..5_000)
        .map(|i| SearchItem {
            id: i.to_string(),
            title: format!("Model number {i} benchy calibration"),
            keywords: vec!["stl".into(), "pla".into()],
            section: "Library".into(),
            facets: vec![],
            date_unix: 1_700_000_000 + i,
        })
        .collect();
    let t = Instant::now();
    let hits = search_items(
        parse_search("bency calibraton".into(), keys),
        items.clone(),
        1_800_000_000,
    );
    println!("METRIC search_5k_ms={}", t.elapsed().as_millis());
    assert!(!hits.is_empty());
    let _ = related_items(items[0].clone(), items, u32::MAX);
}

#[test]
fn purge_and_alerts_survive_junk() {
    for colors in [
        vec![],
        vec!["".to_string()],
        vec!["zzzzzz".into(), "#12".into()],
        vec!["FFFFFF".into(); 16],
    ] {
        for lean in [f64::NAN, -5.0, 0.5, 9.0] {
            let p = purge_plan(colors.clone(), u32::MAX, lean, f64::NAN);
            assert!(p.grams_saved.is_finite());
        }
    }
    let _ = spool_alerts(vec![SpoolLevel {
        tray: 0,
        label: "".into(),
        grams_left: f64::NEG_INFINITY,
        low_grams: f64::NAN,
    }]);
}
