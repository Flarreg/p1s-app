//! Mangled ZIP, TAR and GZ archives through the unpacker, and file kind
//! checks on random input. Errors are fine; panics are not.

use std::io::Write;
use std::panic::{catch_unwind, AssertUnwindSafe};

include!("../../meshconv/tests/common/mangle.rs");

const STL: &[u8] = b"solid t\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 1 0 0\nvertex 0 1 0\nendloop\nendfacet\nendsolid t\n";

fn zip_of(files: &[(&str, &[u8])]) -> Vec<u8> {
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut zip = zip::ZipWriter::new(&mut buf);
        let o = zip::write::SimpleFileOptions::default();
        for (n, b) in files {
            zip.start_file(*n, o).unwrap();
            zip.write_all(b).unwrap();
        }
        zip.finish().unwrap();
    }
    buf.into_inner()
}

fn tar_of(name: &str, body: &[u8]) -> Vec<u8> {
    let mut h = [0u8; 512];
    h[..name.len()].copy_from_slice(name.as_bytes());
    h[100..107].copy_from_slice(b"0000644");
    let size = format!("{:011o}", body.len());
    h[124..135].copy_from_slice(size.as_bytes());
    h[156] = b'0';
    h[257..262].copy_from_slice(b"ustar");
    h[148..156].copy_from_slice(b"        ");
    let sum: u32 = h.iter().map(|&b| u32::from(b)).sum();
    h[148..155].copy_from_slice(format!("{sum:06o}\0").as_bytes());
    let mut v = h.to_vec();
    v.extend_from_slice(body);
    v.resize(v.len().div_ceil(512) * 512 + 1024, 0);
    v
}

fn gz(bytes: &[u8]) -> Vec<u8> {
    let mut e = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::fast());
    e.write_all(bytes).unwrap();
    e.finish().unwrap()
}

fn run(name: &str, bytes: &[u8]) {
    let r = catch_unwind(AssertUnwindSafe(|| {
        let _ = p1s_explore::files::unpack(name, bytes);
        let _ = p1s_explore::files::FileKind::sniff(name, bytes);
        let _ = p1s_explore::files::refusal(name, bytes);
    }));
    assert!(r.is_ok(), "panicked on {name}: {:02x?}", &bytes[..bytes.len().min(400)]);
}

#[test]
fn mangled_archives_never_panic() {
    let mut rng = Rng(0x7777_1111_3333_9999);
    let inner_zip = zip_of(&[("a.stl", STL), ("../b.stl", STL), ("__MACOSX/._c.stl", STL)]);
    let seeds: Vec<(&str, Vec<u8>)> = vec![
        ("a.zip", inner_zip.clone()),
        (
            "n.zip",
            zip_of(&[("in.zip", &inner_zip), ("x.tar", &tar_of("y.stl", STL))]),
        ),
        ("t.tar", tar_of("dir/m.stl", STL)),
        ("t.tar.gz", gz(&tar_of("m.stl", STL))),
        ("t.tgz", gz(&tar_of("m.stl", STL))),
        ("m.stl.gz", gz(STL)),
    ];
    for (name, seed) in &seeds {
        run(name, seed);
        for _ in 0..rounds(300) {
            run(name, &mangle(&mut rng, seed));
        }
    }
}

#[test]
fn random_bytes_never_panic() {
    let mut rng = Rng(0x0102_0304_0506_0708);
    let names = ["x.zip", "x.tar", "x.tgz", "x.gz", "x.3mf", "x.stl", "x"];
    for _ in 0..rounds(1500) {
        let len = rng.below(1200);
        let mut bytes: Vec<u8> = (0..len).map(|_| rng.next_u64() as u8).collect();
        // Give some of them a real magic number so the parsers get past it.
        let magic: &[u8] = match rng.below(4) {
            0 => b"PK\x03\x04",
            1 => &[0x1f, 0x8b, 8, 0],
            _ => &[],
        };
        bytes.splice(0..0, magic.iter().copied());
        run(names[rng.below(names.len())], &bytes);
    }
}
