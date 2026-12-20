//! Times the pieces of opening a model, for the speed sweep. Ignored by
//! default; run with `cargo test --release -p p1s-ffi --test speed_probe -- --ignored --nocapture`.
use std::time::Instant;

#[test]
#[ignore]
fn open_large_model_breakdown() {
    let s = p1s_mock::demo::stress_sample(
        std::env::var("TRIS")
            .ok()
            .and_then(|s| s.parse().ok())
            .unwrap_or(600_000),
    );
    let bytes = s.bytes;
    println!("file {} KB", bytes.len() / 1024);
    for _ in 0..3 {
        let t = Instant::now();
        let shape = meshconv::shape("model.gcode.3mf", &bytes, 1, &|_| None, meshconv::PREVIEW_TRIANGLES).unwrap();
        let a = t.elapsed();
        let t = Instant::now();
        let _p = shape.position_bytes();
        let _i = shape.index_bytes();
        let b = t.elapsed();
        let t = Instant::now();
        let project = threemf::Project::from_bytes(&bytes).ok();
        let c = t.elapsed();
        let t = Instant::now();
        let has = toolpath::has_print_path("model.gcode.3mf", &bytes, 1);
        let d = t.elapsed();
        println!(
            "shape {:?} ({} tris)  bytes {:?}  project(first colour) {:?} ok={}  has_print_path {:?} {}",
            a,
            shape.triangles.len(),
            b,
            c,
            project.is_some(),
            d,
            has
        );
    }
}

#[test]
#[ignore]
fn open_large_model_from_the_library_twice() {
    let dir = tempfile::tempdir().unwrap();
    let lib = p1s_ffi::PrintLibrary::open(dir.path().to_string_lossy().into_owned()).unwrap();
    let s = p1s_mock::demo::stress_sample(600_000);
    let model = lib.add_model(s.bytes, s.title, None, None).unwrap();
    for round in 0..3 {
        let t = Instant::now();
        let shape = lib.shape(model.id.clone(), 1).unwrap().unwrap();
        println!(
            "library open {round}: {:?} ({} tris)",
            t.elapsed(),
            shape.triangle_count
        );
    }
}
