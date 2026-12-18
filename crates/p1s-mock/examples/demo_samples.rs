//! Write the demo printer's sample prints and one camera picture to a folder.
fn main() {
    let dir = std::env::args().nth(1).unwrap_or_else(|| ".".into());
    for s in p1s_mock::demo::samples() {
        let info = p1s_mock::demo::job_info(&s.bytes, "Metadata/plate_1.gcode");
        println!(
            "{}: {} bytes, {} layers, {:.0} min",
            s.file_name,
            s.bytes.len(),
            info.layers,
            info.seconds / 60.0
        );
        std::fs::write(format!("{dir}/{}", s.file_name), &s.bytes).unwrap();
    }
    let mut sim = p1s_mock::SimState::demo(1.0);
    sim.gcode_state = "RUNNING".into();
    sim.tray_now = Some(2);
    sim.progress = 55.0;
    std::fs::write(format!("{dir}/camera.jpg"), p1s_mock::frame::render(&sim, 3)).unwrap();
}
