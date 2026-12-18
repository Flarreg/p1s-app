//! Mangled G-code and sliced 3MF files through the print path reader.
//! Errors are fine; panics, hangs and unbounded memory are not.

use std::io::Write;
use std::panic::{catch_unwind, AssertUnwindSafe};

include!("../../meshconv/tests/common/mangle.rs");

const GCODE: &str = "; HEADER_BLOCK_START\n; total layer number: 2\n; HEADER_BLOCK_END\nM83\nG28\nT0\nG1 Z0.2 F600\n;TYPE:Outer wall\n;LAYER_CHANGE\n;Z:0.2\nG1 X10 Y10 E0.5 F1200\nG1 X20 Y10 E0.5\nG2 X20 Y20 I0 J5 E0.4\nG3 X10 Y20 R5 E0.4\nG91\nG1 X1 Y1 E0.1\nG90\nT1\n;LAYER_CHANGE\n;Z:0.4\nG1 Z0.4\nG1 X10 Y10 E0.5\nM73 P50 R1\n";

fn sliced_3mf(gcode: &[u8]) -> Vec<u8> {
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut zip = zip::ZipWriter::new(&mut buf);
        let o = zip::write::SimpleFileOptions::default();
        zip.start_file("Metadata/slice_info.config", o).unwrap();
        zip.write_all(br##"<config><plate><metadata key="index" value="1"/><metadata key="prediction" value="120"/><filament id="1" type="PLA" color="#FF0000"/></plate></config>"##).unwrap();
        zip.start_file("Metadata/plate_1.gcode", o).unwrap();
        zip.write_all(gcode).unwrap();
        zip.finish().unwrap();
    }
    buf.into_inner()
}

fn run(name: &str, bytes: &[u8]) {
    let r = catch_unwind(AssertUnwindSafe(|| {
        let _ = toolpath::has_print_path(name, bytes, 1);
        let _ = toolpath::from_file(name, bytes, 1, 20_000);
        let _ = toolpath::from_file(name, bytes, 0, 50);
    }));
    assert!(
        r.is_ok(),
        "panicked on {name}: {:?}",
        String::from_utf8_lossy(&bytes[..bytes.len().min(600)])
    );
}

#[test]
fn mangled_gcode_never_panics() {
    let mut rng = Rng(0x1234_5678_9abc_def1);
    run("a.gcode", GCODE.as_bytes());
    for _ in 0..rounds(1500) {
        let m = mangle(&mut rng, GCODE.as_bytes());
        run("a.gcode", &m);
    }
}

#[test]
fn mangled_sliced_projects_never_panic() {
    let mut rng = Rng(0x0fed_cba9_8765_4321);
    let good = sliced_3mf(GCODE.as_bytes());
    run("p.3mf", &good);
    for _ in 0..rounds(400) {
        // A valid zip around mangled G-code, and a mangled zip.
        let inner = mangle(&mut rng, GCODE.as_bytes());
        run("p.3mf", &sliced_3mf(&inner));
        run("p.3mf", &mangle(&mut rng, &good));
    }
}
