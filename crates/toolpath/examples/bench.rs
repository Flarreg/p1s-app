//! Timings for reading a big sliced print into the preview. The G-code is
//! made up here (Bambu-style comments, walls as short moves, arcs, infill
//! with travels), so nothing is downloaded. Run with
//! `cargo run --release -p toolpath --example bench`.

use std::fmt::Write as _;
use std::io::Cursor;
use std::time::{Duration, Instant};

fn gcode(layers: usize) -> String {
    let mut g = String::from("; HEADER_BLOCK_START\n; total layer number: 0\n; HEADER_BLOCK_END\nG28\nM83\nG90\n");
    let mut e = 0.0f32;
    for l in 0..layers {
        let z = 0.2 + l as f32 * 0.2;
        let _ = writeln!(g, "; CHANGE_LAYER\n; Z_HEIGHT: {z:.2}\n; LAYER_HEIGHT: 0.2");
        let _ = writeln!(g, "G1 Z{z:.2} F720");
        for (wall, r, feature) in [
            (0, 30.0f32, "Outer wall"),
            (1, 29.6, "Inner wall"),
            (2, 29.2, "Inner wall"),
        ] {
            let _ = writeln!(
                g,
                "; FEATURE: {feature}\nG1 X{:.3} Y100 F12000\nG1 F{}",
                100.0 + r,
                3000 + wall * 1200
            );
            // Walls of slicers' STL meshes come out as many short moves.
            for k in 1..=900 {
                let a = k as f32 / 900.0 * std::f32::consts::TAU;
                e += 0.0083;
                let _ = writeln!(
                    g,
                    "G1 X{:.3} Y{:.3} E{:.5}",
                    100.0 + r * a.cos(),
                    100.0 + r * a.sin(),
                    0.0083
                );
            }
        }
        let _ = writeln!(g, "; FEATURE: Sparse infill\nG1 F9000");
        for k in 0..120 {
            let y = 72.0 + k as f32 * 0.47;
            let _ = writeln!(g, "G1 X75 Y{y:.3} F30000\nG1 X125 Y{y:.3} F9000 E{:.5}", 1.62);
            e += 1.62;
        }
        let _ = writeln!(g, "; FEATURE: Top surface\nG1 X100 Y110 F30000");
        for _ in 0..40 {
            let _ = writeln!(g, "G2 X100 Y110 I0 J-10 E{:.5} F6000", 2.1);
        }
    }
    let _ = writeln!(g, "; filament used [mm] = {e:.2}");
    g
}

fn time<T>(label: &str, runs: usize, mut f: impl FnMut() -> T) -> T {
    let mut best = Duration::MAX;
    let mut out = None;
    for _ in 0..runs {
        let start = Instant::now();
        let r = f();
        best = best.min(start.elapsed());
        out = Some(r);
    }
    println!("{label:<44} {:>9.1} ms", best.as_secs_f64() * 1000.0);
    out.unwrap()
}

fn main() {
    let layers = std::env::var("LAYERS").ok().and_then(|v| v.parse().ok()).unwrap_or(250);
    let g = gcode(layers);
    println!("input: {} lines, {:.1} MB", g.lines().count(), g.len() as f64 / 1e6);
    let opts = toolpath::Options::default();
    let p = time("from_gcode: default budget", 5, || {
        toolpath::from_gcode(Cursor::new(g.as_bytes()), &opts).unwrap()
    });
    println!(
        "  -> {} segments of {} read, {} layers",
        p.segments.len(),
        p.source_segments,
        p.layers.len()
    );
    let small = toolpath::Options {
        budget: 200_000,
        ..Default::default()
    };
    time("from_gcode: 200 k budget", 5, || {
        toolpath::from_gcode(Cursor::new(g.as_bytes()), &small).unwrap()
    });
    time("buffers: positions, indices, 3 colour sets", 20, || {
        (
            p.position_bytes(),
            p.index_bytes(),
            p.feature_color_bytes(),
            p.filament_color_bytes(),
            p.speed_color_bytes(),
        )
    });
}
