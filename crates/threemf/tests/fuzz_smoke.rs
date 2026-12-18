//! Mangled project files and slice info. Errors are fine; panics are not.

use std::io::Write;
use std::panic::{catch_unwind, AssertUnwindSafe};

include!("../../meshconv/tests/common/mangle.rs");

const INFO: &str = r##"<?xml version="1.0" encoding="UTF-8"?><config><header><header_item key="X-BBL-Client-Version" value="02.00"/></header><plate><metadata key="index" value="1"/><metadata key="prediction" value="3600"/><metadata key="weight" value="12.5"/><filament id="1" tray_info_idx="GFA00" type="PLA" color="#00AE42" used_m="4.2" used_g="12.5"/><filament id="3" type="PETG" color="#FFFFFFFF" used_m="1" used_g="2"/></plate><plate><metadata key="index" value="2"/></plate></config>"##;

fn project(info: &[u8]) -> Vec<u8> {
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut zip = zip::ZipWriter::new(&mut buf);
        let o = zip::write::SimpleFileOptions::default();
        zip.start_file("Metadata/slice_info.config", o).unwrap();
        zip.write_all(info).unwrap();
        zip.start_file("Metadata/plate_1.gcode", o).unwrap();
        zip.write_all(b"G1 X1 Y1 E1\n").unwrap();
        zip.start_file("Metadata/plate_1.png", o).unwrap();
        zip.write_all(b"\x89PNG").unwrap();
        zip.finish().unwrap();
    }
    buf.into_inner()
}

fn run(bytes: &[u8]) {
    let r = catch_unwind(AssertUnwindSafe(|| {
        if let Ok(p) = threemf::Project::from_bytes(bytes) {
            for f in p.plates.iter().flat_map(|p| &p.filaments) {
                let _ = f.rgb();
            }
            let _ = p.plate(1).map(threemf::Plate::gcode_path);
        }
        let _ = threemf::with_plate_pictures(bytes, b"\x89PNG");
    }));
    assert!(r.is_ok(), "panicked on {:02x?}", &bytes[..bytes.len().min(400)]);
}

#[test]
fn mangled_slice_info_never_panics() {
    let mut rng = Rng(0xdead_beef_cafe_f00d);
    for _ in 0..rounds(1500) {
        let m = mangle(&mut rng, INFO.as_bytes());
        let text = String::from_utf8_lossy(&m);
        let r = catch_unwind(|| threemf::parse_slice_info(&text).map(|p| p.plates.len()));
        assert!(r.is_ok(), "panicked on {text:?}");
        run(&project(&m));
    }
}

#[test]
fn mangled_zips_never_panic() {
    let mut rng = Rng(0x5151_7272_9393_b4b4);
    let good = project(INFO.as_bytes());
    run(&good);
    for _ in 0..rounds(800) {
        run(&mangle(&mut rng, &good));
    }
}
