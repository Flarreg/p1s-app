//! Random and mangled inputs through every reader. Nothing here may panic,
//! hang or allocate without bound; errors are fine.

use std::panic::{catch_unwind, AssertUnwindSafe};

include!("common/mangle.rs");

fn ascii_stl() -> Vec<u8> {
    b"solid t\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 1 0 0\nvertex 0 1 0\nendloop\nendfacet\nendsolid t\n".to_vec()
}

fn binary_stl() -> Vec<u8> {
    let mut v = vec![0u8; 80];
    v.extend_from_slice(&1u32.to_le_bytes());
    for f in [0.0f32, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0] {
        v.extend_from_slice(&f.to_le_bytes());
    }
    v.extend_from_slice(&[0, 0]);
    v
}

fn seeds() -> Vec<(&'static str, Vec<u8>)> {
    vec![
        ("a.stl", ascii_stl()),
        ("b.stl", binary_stl()),
        ("c.off", b"OFF\n3 1 0\n0 0 0\n1 0 0\n0 1 0\n3 0 1 2\n".to_vec()),
        ("d.obj", b"v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\nf -1 -2 -3\n".to_vec()),
        (
            "e.ply",
            b"ply\nformat ascii 1.0\nelement vertex 3\nproperty float x\nproperty float y\nproperty float z\nelement face 1\nproperty list uchar int vertex_indices\nend_header\n0 0 0\n1 0 0\n0 1 0\n3 0 1 2\n"
                .to_vec(),
        ),
        (
            "f.amf",
            b"<?xml version=\"1.0\"?><amf><object id=\"0\"><mesh><vertices><vertex><coordinates><x>0</x><y>0</y><z>0</z></coordinates></vertex><vertex><coordinates><x>1</x><y>0</y><z>0</z></coordinates></vertex><vertex><coordinates><x>0</x><y>1</y><z>0</z></coordinates></vertex></vertices><volume><triangle><v1>0</v1><v2>1</v2><v3>2</v3></triangle></volume></mesh></object></amf>"
                .to_vec(),
        ),
        (
            "g.gltf",
            br#"{"asset":{"version":"2.0"},"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"}],"bufferViews":[{"buffer":0,"byteLength":36}],"buffers":[{"byteLength":36,"uri":"data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAA"}]}"#
                .to_vec(),
        ),
    ]
}

fn run(name: &str, bytes: &[u8]) {
    let none = |_: &str| None;
    let r = catch_unwind(AssertUnwindSafe(|| {
        let _ = meshconv::Format::detect(name, bytes);
        let _ = meshconv::convert(name, bytes, &none);
        let _ = meshconv::preview_png(name, bytes, &none, 48);
    }));
    assert!(r.is_ok(), "panicked on {name}: {:02x?}", &bytes[..bytes.len().min(400)]);
}

#[test]
fn mangled_files_never_panic() {
    let mut rng = Rng(0x9e37_79b9_7f4a_7c15);
    for (name, seed) in seeds() {
        run(name, &seed);
        for _ in 0..rounds(400) {
            let m = mangle(&mut rng, &seed);
            run(name, &m);
        }
    }
}

#[test]
fn random_bytes_never_panic() {
    let mut rng = Rng(0x2545_f491_4f6c_dd1d);
    let names = [
        "x.stl", "x.obj", "x.off", "x.ply", "x.amf", "x.gltf", "x.glb", "x.3mf", "x",
    ];
    for _ in 0..rounds(1500) {
        let len = rng.below(600);
        let bytes: Vec<u8> = (0..len).map(|_| rng.next_u64() as u8).collect();
        run(names[rng.below(names.len())], &bytes);
    }
}
