use std::io::{Cursor, Write};

use toolpath::{from_file, from_gcode, Feature, Options, PREVIEW_SEGMENTS};

/// A small print in Bambu Studio's style: start routine with a purge line,
/// then two layers with walls, infill and an arc, a filament change and a
/// wipe.
const BAMBU: &str = "\
; HEADER_BLOCK_START
; total layer number: 2
; HEADER_BLOCK_END
M83
G90
; FEATURE: Custom
G1 X18 Y1 Z0.3 F18000
G1 X240 Y1 E20 F3000 ; purge line
M73 P0 R10
; CHANGE_LAYER
; Z_HEIGHT: 0.2
; LAYER_HEIGHT: 0.2
G1 E-.8 F1800
G1 X100 Y100 Z.2 F30000
G1 E.8 F1800
; FEATURE: Outer wall
; LINE_WIDTH: 0.42
G1 F3000
G1 X120 Y100 E1
G1 X120 Y120 E1
G1 X100 Y120 E1
G1 X100 Y100 E1
; WIPE_START
G1 X105 Y100 E-.4
; WIPE_END
G1 X102 Y102 F30000
; FEATURE: Sparse infill
G1 X118 Y118 E1 F6000
; CHANGE_LAYER
; Z_HEIGHT: 0.4
G1 X110 Y100 Z.4 F30000
; FEATURE: Inner wall
G3 X110 Y120 I0 J10 E2 F3000
M620 S1A
T1
M621 S1A
; FEATURE: Top surface
G1 X100 Y110 F30000
G1 X120 Y110 E1 F3000
";

fn bambu() -> toolpath::Toolpath {
    from_gcode(Cursor::new(BAMBU), &Options::default()).unwrap()
}

#[test]
fn reads_layers_and_drops_the_start_routine() {
    let p = bambu();
    assert_eq!(p.layers.len(), 2);
    assert_eq!(p.layers[0].number, 1);
    assert!((p.layers[0].z_mm - 0.2).abs() < 1e-5);
    assert!((p.layers[1].z_mm - 0.4).abs() < 1e-5);
    // The purge line at Y=1 isn't drawn and doesn't count in the bounds.
    assert!(p.positions.iter().all(|v| v[1] >= 99.0), "{:?}", p.min);
    assert_eq!(p.min, [100.0, 100.0, 0.2]);
    assert_eq!(p.max, [120.0, 120.0, 0.4]);
    // Square (4) + infill (1) on layer 1.
    assert_eq!(p.layers[0].end_segment, 5);
    assert_eq!(p.layer_step, 1);
    assert_eq!(p.layers.last().unwrap().end_segment as usize, p.segments.len());
}

#[test]
fn sorts_moves_into_features_and_filaments() {
    let p = bambu();
    let names: Vec<&str> = p.features.iter().map(|f| f.name.as_str()).collect();
    assert_eq!(names, ["Outer wall", "Inner wall", "Sparse infill", "Top surface"]);
    let outer = &p.features[0];
    assert_eq!(outer.segments, 4);
    assert_eq!(outer.rgb, Feature::OuterWall.rgb());
    let filaments: Vec<&str> = p.filaments.iter().map(|f| f.name.as_str()).collect();
    assert_eq!(filaments, ["Filament 1", "Filament 2"]);
    // The first corner is an outer wall corner on layer 1 (not darkened).
    let [r, g, b] = Feature::OuterWall.rgb();
    assert_eq!(p.feature_colors[0], [r, g, b, 255]);
    // Layer 2 is a shade darker.
    let last = *p.feature_colors.last().unwrap();
    let [r, g, b] = Feature::Top.rgb();
    assert!(last[0] < r || last[1] < g || last[2] < b);
}

#[test]
fn arcs_become_smooth_runs_of_segments() {
    let p = bambu();
    let start = p.layers[0].end_segment as usize;
    // Half circle of radius 10 around (110, 110), counter-clockwise from
    // (110, 100) to (110, 120): it swings out to x = 120.
    let arc: Vec<[f32; 3]> = p.segments[start..]
        .iter()
        .map(|s| p.positions[s[1] as usize])
        .take_while(|v| v[0] > 109.9)
        .collect();
    assert!(arc.len() >= 8, "{}", arc.len());
    let widest = arc.iter().map(|v| v[0]).fold(0.0, f32::max);
    assert!((widest - 120.0).abs() < 0.05, "{widest}");
    for v in &arc {
        let r = ((v[0] - 110.0).powi(2) + (v[1] - 110.0).powi(2)).sqrt();
        assert!((r - 10.0).abs() < 0.02, "{r}");
    }
}

#[test]
fn counts_filament_and_time() {
    let p = bambu();
    // Net: 20 (purge) + 4 + 1 + 2 + 1 extruding; the 0.8 retraction and
    // its push back cancel, and the wipe pulls back 0.4.
    assert!((p.filament_mm - 27.6).abs() < 0.01, "{}", p.filament_mm);
    assert!(p.total_seconds > 0.0);
    assert!(p.layers[0].end_seconds < p.layers[1].end_seconds);
}

#[test]
fn files_without_layer_comments_split_on_z() {
    let g =
        "G21\nG90\nM82\nG92 E0\nG1 X0 Y0 Z0.3 F1200\nG1 X10 Y0 E1\nG1 X10 Y10 E2\nG1 Z0.6\nG1 X0 Y10 E3\nG1 X0 Y0 E4\n";
    let p = from_gcode(Cursor::new(g), &Options::default()).unwrap();
    assert_eq!(p.layers.len(), 2);
    assert_eq!(p.segments.len(), 4);
    assert_eq!(p.features[0].name, "Other");
}

#[test]
fn relative_moves_and_absolute_extrusion_resets() {
    let g = ";LAYER:0\nG91\nM82\nG92 E0\nG1 Z0.2 F1000\nG1 X5 E1\nG1 X5 E2\nG92 E0\nG1 Y5 E1\nG1 Y5 E0.5\n";
    let p = from_gcode(Cursor::new(g), &Options::default()).unwrap();
    // The last move goes backwards in E (a retraction), so isn't drawn.
    // The two moves along X are one straight line.
    assert_eq!(p.segments.len(), 2, "{:?}", p.positions);
    let end = p.positions[p.segments.last().unwrap()[1] as usize];
    assert_eq!(end, [10.0, 5.0, 0.2]);
}

#[test]
fn big_prints_are_simplified_to_the_budget() {
    // 200 layers of 40 mm circles written as 1,000 tiny moves each.
    let mut g = String::from("M83\n");
    for layer in 0..200 {
        let z = 0.2 * (layer + 1) as f32;
        g.push_str(&format!(
            "; CHANGE_LAYER\n; FEATURE: Outer wall\nG1 X140 Y120 Z{z:.2} F9000\n"
        ));
        for i in 1..=1000 {
            let a = i as f32 / 1000.0 * std::f32::consts::TAU;
            g.push_str(&format!(
                "G1 X{:.3} Y{:.3} E.05\n",
                120.0 + 20.0 * a.cos(),
                120.0 + 20.0 * a.sin()
            ));
        }
    }
    let options = Options {
        budget: 5_000,
        ..Default::default()
    };
    let p = from_gcode(Cursor::new(g.as_bytes()), &options).unwrap();
    assert!(p.segments.len() <= 5_000, "{}", p.segments.len());
    assert_eq!(p.layers.len(), 200);
    assert_eq!(p.layer_step, 1);
    // Reading already drops points that change nothing (1,000 a circle to
    // about 84); the budget then takes it further.
    assert!(p.source_segments >= 10_000, "{}", p.source_segments);
    assert!(p.source_moves >= 200_000);
    assert!(p.tolerance_mm > 0.02);
    // Still round.
    for v in &p.positions {
        let r = ((v[0] - 120.0).powi(2) + (v[1] - 120.0).powi(2)).sqrt();
        assert!((r - 20.0).abs() < 0.3, "{r}");
    }

    // A budget no simplification can meet draws every k-th layer.
    let tight = Options {
        budget: 300,
        ..Default::default()
    };
    let p = from_gcode(Cursor::new(g.as_bytes()), &tight).unwrap();
    assert!(p.layer_step > 1);
    assert!(p.layers.len() < 200);
    assert_eq!(p.layers.last().unwrap().number, 200);
}

fn sliced_3mf(gcode: &str) -> Vec<u8> {
    let mut z = zip::ZipWriter::new(Cursor::new(Vec::new()));
    let o = zip::write::SimpleFileOptions::default();
    z.start_file("Metadata/slice_info.config", o).unwrap();
    z.write_all(
        br##"<config><plate><metadata key="index" value="1"/><metadata key="prediction" value="3600"/>
        <filament id="1" type="PLA" color="#FF0000" used_m="1" used_g="3"/>
        <filament id="2" type="PETG" color="#00FF00" used_m="1" used_g="3"/></plate></config>"##,
    )
    .unwrap();
    z.start_file("Metadata/plate_1.gcode", o).unwrap();
    z.write_all(gcode.as_bytes()).unwrap();
    z.finish().unwrap().into_inner()
}

#[test]
fn reads_a_sliced_3mf_with_its_filament_colours_and_time() {
    let bytes = sliced_3mf(BAMBU);
    let p = from_file("cube.gcode.3mf", &bytes, 1, PREVIEW_SEGMENTS)
        .unwrap()
        .unwrap();
    assert_eq!(p.layers.len(), 2);
    assert_eq!(p.filaments[0].rgb, [0xFF, 0, 0]);
    assert_eq!(p.filaments[1].rgb, [0, 0xFF, 0]);
    assert_eq!(p.filaments[1].name, "Filament 2 · PETG");
    assert_eq!(p.filament_colors[0], [0xFF, 0, 0, 255]);
    // Times are scaled to the slicer's estimate.
    assert!((p.total_seconds - 3600.0).abs() < 1.0, "{}", p.total_seconds);
    assert!((p.layers[1].end_seconds - 3600.0).abs() < 1.0);
    // Another plate isn't there.
    assert!(from_file("cube.gcode.3mf", &bytes, 2, PREVIEW_SEGMENTS)
        .unwrap()
        .is_none());
}

#[test]
fn plain_gcode_files_and_non_gcode() {
    let p = from_file("cube.gcode", BAMBU.as_bytes(), 1, PREVIEW_SEGMENTS)
        .unwrap()
        .unwrap();
    assert_eq!(p.layers.len(), 2);
    // An STL isn't G-code.
    assert!(
        from_file("cube.stl", b"solid cube\nfacet normal 0 0 1\n", 1, PREVIEW_SEGMENTS)
            .unwrap()
            .is_none()
    );
    // A 3MF project with no G-code.
    let mut z = zip::ZipWriter::new(Cursor::new(Vec::new()));
    z.start_file("3D/3dmodel.model", zip::write::SimpleFileOptions::default())
        .unwrap();
    z.write_all(b"<model/>").unwrap();
    let bytes = z.finish().unwrap().into_inner();
    assert!(from_file("part.3mf", &bytes, 1, PREVIEW_SEGMENTS).unwrap().is_none());
}

/// `cargo test -p toolpath --release -- --ignored --nocapture speed`
#[test]
#[ignore]
fn speed() {
    // About 10 MB of G-code (300,000 moves): 600 layers of a 100-sided wall and zig-zag infill.
    let mut g = String::with_capacity(64 << 20);
    g.push_str("M83\n");
    for layer in 0..600 {
        let z = 0.2 * (layer + 1) as f32;
        g.push_str(&format!(
            "; CHANGE_LAYER\n; FEATURE: Outer wall\nG1 X150 Y128 Z{z:.2} F30000\n"
        ));
        for i in 1..=100 {
            let a = i as f32 / 100.0 * std::f32::consts::TAU;
            g.push_str(&format!(
                "G1 X{:.3} Y{:.3} E.0123\n",
                128.0 + 22.0 * a.cos(),
                128.0 + 22.0 * a.sin()
            ));
        }
        g.push_str("; FEATURE: Sparse infill\nG1 X108 Y108 F30000\n");
        for i in 0..400 {
            let x = 108.0 + (i % 2) as f32 * 40.0;
            let y = 108.0 + i as f32 * 0.1;
            g.push_str(&format!("G1 X{x:.3} Y{y:.3} E.0456 F12000\n"));
        }
    }
    let t = std::time::Instant::now();
    let p = from_gcode(Cursor::new(g.as_bytes()), &Options::default()).unwrap();
    println!(
        "{:.1} MB, {} moves -> {} segments ({} source, tol {} mm, step {}) in {:?}",
        g.len() as f64 / 1e6,
        p.source_moves,
        p.segments.len(),
        p.source_segments,
        p.tolerance_mm,
        p.layer_step,
        t.elapsed()
    );
}

#[test]
fn speed_colours_line_types_and_time_per_line_type() {
    let t = bambu();
    assert_eq!(t.speed_colors.len(), t.positions.len());
    assert_eq!(t.segment_features.len(), t.segments.len());
    // Outer walls run at 50 mm/s and sparse infill at 100 mm/s.
    assert!(
        t.speed_min <= 50.0 && t.speed_max >= 100.0,
        "{} to {}",
        t.speed_min,
        t.speed_max
    );

    // Every segment's line type is in the key, and the key's codes are the
    // feature numbers.
    let codes: Vec<u8> = t.features.iter().map(|f| f.code).collect();
    assert!(t.segment_features.iter().all(|c| codes.contains(c)));
    let outer = t.features.iter().find(|f| f.code == Feature::OuterWall as u8).unwrap();
    assert_eq!(outer.name, "Outer wall");
    // Four 20 mm sides at 50 mm/s on the first layer, 1 mm of filament each.
    assert!(outer.seconds >= 1.6, "{}", outer.seconds);
    assert!(outer.filament_mm >= 4.0 - 1e-3, "{}", outer.filament_mm);
    let drawing: f32 = t.features.iter().map(|f| f.seconds).sum();
    assert!(drawing <= t.total_seconds + 1e-3);

    // The outer wall and the infill get different speed colours.
    let colour_of = |feature: Feature| {
        let s = t.segment_features.iter().position(|&c| c == feature as u8).unwrap();
        let v = t.segments[s][0] as usize;
        t.speed_colors[v]
    };
    assert_ne!(colour_of(Feature::OuterWall), colour_of(Feature::SparseInfill));
}

#[test]
fn speed_ramp_ends_and_middle() {
    use toolpath::{speed_rgb, SPEED_RAMP};
    assert_eq!(speed_rgb(0.0), SPEED_RAMP[0]);
    assert_eq!(speed_rgb(1.0), SPEED_RAMP[4]);
    assert_eq!(speed_rgb(0.5), SPEED_RAMP[2]);
    assert_eq!(speed_rgb(-3.0), SPEED_RAMP[0]);
    assert_eq!(speed_rgb(f32::NAN), SPEED_RAMP[0]);
}
