//! Convert model files to binary STL and draw their pictures:
//! `cargo run --release -p meshconv --example convert -- FILE...`
//! Writes FILE.converted.stl and FILE.preview.png next to each file.

fn main() {
    for path in std::env::args().skip(1) {
        let bytes = std::fs::read(&path).expect("read");
        let dir = std::path::Path::new(&path)
            .parent()
            .map(|p| p.to_path_buf())
            .unwrap_or_default();
        let resolve = |uri: &str| std::fs::read(dir.join(uri)).ok();
        let start = std::time::Instant::now();
        match meshconv::convert(&path, &bytes, &resolve) {
            Ok(c) => {
                let s = c.size_mm;
                println!(
                    "{path}: {} -> {} triangles, {:.1} x {:.1} x {:.1} mm, {} ms, notes {:?}, warnings {:?}",
                    c.from,
                    c.triangles,
                    s[0],
                    s[1],
                    s[2],
                    start.elapsed().as_millis(),
                    c.notes,
                    c.warnings
                );
                std::fs::write(format!("{path}.converted.stl"), &c.stl).expect("write");
            }
            Err(e) => println!("{path}: error: {e}"),
        }
        if let Some(png) = meshconv::preview_png(&path, &bytes, &resolve, 512) {
            std::fs::write(format!("{path}.preview.png"), png).expect("write");
        }
    }
}
