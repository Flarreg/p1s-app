//! Print what the layer view would draw for each file given.
//!
//! `cargo run -p toolpath --release --example inspect -- part.gcode print.gcode.3mf`

fn main() {
    for path in std::env::args().skip(1) {
        let bytes = match std::fs::read(&path) {
            Ok(b) => b,
            Err(e) => {
                println!("{path}: {e}");
                continue;
            }
        };
        let t = std::time::Instant::now();
        match toolpath::from_file(&path, &bytes, 1, toolpath::PREVIEW_SEGMENTS) {
            Ok(Some(p)) => {
                println!(
                    "{path}: {} moves, {} segments ({} as read, tolerance {} mm, every {} layer), {} layers, {:.1} m filament, {:.0} min, in {:?}",
                    p.source_moves,
                    p.segments.len(),
                    p.source_segments,
                    p.tolerance_mm,
                    p.layer_step,
                    p.layers.len(),
                    p.filament_mm / 1000.0,
                    p.total_seconds / 60.0,
                    t.elapsed()
                );
                println!("  bounds {:?} to {:?}", p.min, p.max);
                println!("  speed {} to {} mm/s", p.speed_min, p.speed_max);
                for f in p.features.iter().chain(&p.filaments) {
                    println!(
                        "  {:<24} #{:02X}{:02X}{:02X} {:>7} segs {:>7.1} min {:>8.0} mm",
                        f.name,
                        f.rgb[0],
                        f.rgb[1],
                        f.rgb[2],
                        f.segments,
                        f.seconds / 60.0,
                        f.filament_mm
                    );
                }
            }
            Ok(None) => println!("{path}: no print path"),
            Err(e) => println!("{path}: {e}"),
        }
    }
}
