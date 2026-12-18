//! Timings for the mesh paths the iPad runs most: reading a big STL, an
//! ASCII STL and an OBJ, the 3D preview shape and the library thumbnail.
//! Synthetic models, so nothing is downloaded. Run with
//! `cargo run --release -p meshconv --example bench`.

use std::fmt::Write as _;
use std::time::{Duration, Instant};

/// A UV sphere of radius 40 mm with about `2 * rings * segs` triangles.
fn sphere(rings: usize, segs: usize) -> (Vec<[f32; 3]>, Vec<[u32; 3]>) {
    let mut v = Vec::new();
    for r in 0..=rings {
        let th = std::f32::consts::PI * r as f32 / rings as f32;
        for s in 0..segs {
            let ph = std::f32::consts::TAU * s as f32 / segs as f32;
            v.push([
                40.0 * th.sin() * ph.cos(),
                40.0 * th.sin() * ph.sin(),
                40.0 + 40.0 * th.cos(),
            ]);
        }
    }
    let mut t = Vec::new();
    for r in 0..rings {
        for s in 0..segs {
            let a = (r * segs + s) as u32;
            let b = (r * segs + (s + 1) % segs) as u32;
            let c = a + segs as u32;
            let d = b + segs as u32;
            t.push([a, c, b]);
            t.push([b, c, d]);
        }
    }
    (v, t)
}

fn binary_stl(v: &[[f32; 3]], t: &[[u32; 3]]) -> Vec<u8> {
    let mut out = vec![0u8; 80];
    out.extend_from_slice(&(t.len() as u32).to_le_bytes());
    for tri in t {
        out.extend_from_slice(&[0u8; 12]);
        for &i in tri {
            for c in v[i as usize] {
                out.extend_from_slice(&c.to_le_bytes());
            }
        }
        out.extend_from_slice(&[0, 0]);
    }
    out
}

fn ascii_stl(v: &[[f32; 3]], t: &[[u32; 3]]) -> Vec<u8> {
    let mut s = String::from("solid bench\n");
    for tri in t {
        s.push_str("facet normal 0 0 0\n outer loop\n");
        for &i in tri {
            let p = v[i as usize];
            let _ = writeln!(s, "  vertex {:.6e} {:.6e} {:.6e}", p[0], p[1], p[2]);
        }
        s.push_str(" endloop\nendfacet\n");
    }
    s.push_str("endsolid bench\n");
    s.into_bytes()
}

fn obj(v: &[[f32; 3]], t: &[[u32; 3]]) -> Vec<u8> {
    let mut s = String::new();
    for p in v {
        let _ = writeln!(s, "v {:.5} {:.5} {:.5}", p[0], p[1], p[2]);
    }
    for tri in t {
        let _ = writeln!(s, "f {} {} {}", tri[0] + 1, tri[1] + 1, tri[2] + 1);
    }
    s.into_bytes()
}

/// Best of `runs` timings, which is steadier than the mean on a shared box.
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
    let none = |_: &str| None;
    // SCALE=4 makes every model a quarter the size, for profiling.
    let k: usize = std::env::var("SCALE")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(1)
        .max(1);
    let runs: usize = if k > 1 { 1 } else { 5 };
    let (v, t) = sphere(700 / k, 714); // about 1.0 M triangles
    let bin = binary_stl(&v, &t);
    let (sv, st) = sphere(300 / k, 300); // 180 k triangles
    let asc = ascii_stl(&sv, &st);
    let ob = obj(&v, &t);
    println!(
        "inputs: binary STL {} tris ({:.1} MB), ASCII STL {} tris ({:.1} MB), OBJ {} tris ({:.1} MB)",
        t.len(),
        bin.len() as f64 / 1e6,
        st.len(),
        asc.len() as f64 / 1e6,
        t.len(),
        ob.len() as f64 / 1e6
    );
    time("shape: binary STL 1 M -> 600 k preview", runs, || {
        meshconv::shape("a.stl", &bin, 1, &none, meshconv::PREVIEW_TRIANGLES).unwrap()
    });
    time("shape: binary STL 1 M -> 100 k preview", runs, || {
        meshconv::shape("a.stl", &bin, 1, &none, 100_000).unwrap()
    });
    let s = time("shape: ASCII STL 180 k (weld only)", runs, || {
        meshconv::shape("a.stl", &asc, 1, &none, meshconv::PREVIEW_TRIANGLES).unwrap()
    });
    time("shape: OBJ 1 M -> 600 k preview", runs, || {
        meshconv::shape("a.obj", &ob, 1, &none, meshconv::PREVIEW_TRIANGLES).unwrap()
    });
    time("convert: ASCII STL 180 k -> binary", runs, || {
        meshconv::convert("a.stl", &asc, &none).unwrap()
    });
    time("convert: OBJ 1 M -> binary STL", runs, || {
        meshconv::convert("a.obj", &ob, &none).unwrap()
    });
    time("thumbnail: binary STL 1 M, 512 px PNG", runs, || {
        meshconv::preview_png("a.stl", &bin, &none, 512).unwrap()
    });
    time("thumbnail: ASCII STL 180 k, 256 px PNG", runs, || {
        meshconv::preview_png("a.stl", &asc, &none, 256).unwrap()
    });
    time("buffers: position + index bytes (180 k)", runs * 4, || {
        (s.position_bytes(), s.index_bytes())
    });
}
