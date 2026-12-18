//! Camera pictures for the demo printer: a simple drawing of the chamber
//! with the part growing layer by layer in the loaded filament's colour.

use crate::sim::SimState;

pub const WIDTH: usize = 640;
pub const HEIGHT: usize = 360;

type Rgb = [f32; 3];

struct Canvas {
    px: Vec<u8>,
}

impl Canvas {
    fn new() -> Self {
        Self {
            px: vec![0; WIDTH * HEIGHT * 3],
        }
    }

    fn set(&mut self, x: i32, y: i32, c: Rgb) {
        if x < 0 || y < 0 || x as usize >= WIDTH || y as usize >= HEIGHT {
            return;
        }
        let i = (y as usize * WIDTH + x as usize) * 3;
        for (out, v) in self.px[i..i + 3].iter_mut().zip(c) {
            *out = (v.clamp(0.0, 1.0) * 255.0) as u8;
        }
    }

    fn rect(&mut self, x0: i32, y0: i32, x1: i32, y1: i32, c: Rgb) {
        for y in y0.max(0)..y1.min(HEIGHT as i32) {
            for x in x0.max(0)..x1.min(WIDTH as i32) {
                self.set(x, y, c);
            }
        }
    }

    /// A quadrilateral whose top and bottom edges are horizontal.
    fn trapezoid(&mut self, y0: i32, y1: i32, top: (f32, f32), bottom: (f32, f32), c: impl Fn(i32, i32) -> Rgb) {
        for y in y0.max(0)..y1.min(HEIGHT as i32) {
            let t = (y - y0) as f32 / (y1 - y0).max(1) as f32;
            let l = top.0 + (bottom.0 - top.0) * t;
            let r = top.1 + (bottom.1 - top.1) * t;
            for x in l as i32..r as i32 {
                self.set(x, y, c(x, y));
            }
        }
    }
}

fn shade(c: Rgb, f: f32) -> Rgb {
    [c[0] * f, c[1] * f, c[2] * f]
}

fn hex(s: &str) -> Option<Rgb> {
    let v = u32::from_str_radix(s.get(..6)?, 16).ok()?;
    Some([
        ((v >> 16) & 0xFF) as f32 / 255.0,
        ((v >> 8) & 0xFF) as f32 / 255.0,
        (v & 0xFF) as f32 / 255.0,
    ])
}

/// Cheap repeatable noise for the plate's texture and sensor grain.
fn noise(x: i32, y: i32, seed: u32) -> f32 {
    let mut h =
        (x as u32).wrapping_mul(374_761_393) ^ (y as u32).wrapping_mul(668_265_263) ^ seed.wrapping_mul(2_246_822_519);
    h = (h ^ (h >> 13)).wrapping_mul(1_274_126_177);
    ((h ^ (h >> 16)) & 0xFFFF) as f32 / 65_535.0
}

/// Draw frame number `n` of the chamber as `sim` describes it, as JPEG.
pub fn render(sim: &SimState, n: u32) -> Vec<u8> {
    let mut c = Canvas::new();
    let light = if sim.chamber_light { 1.0 } else { 0.22 };

    // Back wall and floor of the chamber.
    for y in 0..HEIGHT as i32 {
        let t = y as f32 / HEIGHT as f32;
        let wall = shade([0.20, 0.21, 0.22], (0.75 + 0.35 * (1.0 - t)) * light);
        for x in 0..WIDTH as i32 {
            let vignette = 1.0 - 0.35 * (((x as f32 / WIDTH as f32) - 0.5).abs() * 2.0).powi(2);
            c.set(x, y, shade(wall, vignette));
        }
    }

    // Build plate: textured PEI in perspective.
    let (plate_top, plate_bottom) = (262, 340);
    c.trapezoid(plate_top, plate_bottom, (130.0, 510.0), (40.0, 600.0), |x, y| {
        let g = 0.16 + 0.05 * noise(x / 2, y / 2, 7);
        shade([g, g * 1.02, g * 1.05], light)
    });
    c.rect(
        40,
        plate_bottom,
        600,
        plate_bottom + 6,
        shade([0.08, 0.08, 0.09], light),
    );

    // The part, as far as the print has got.
    let active = matches!(sim.gcode_state.as_str(), "PREPARE" | "RUNNING" | "PAUSE");
    let done = match sim.gcode_state.as_str() {
        "RUNNING" | "PAUSE" => (sim.progress.max(f64::from(sim.percent)) / 100.0) as f32,
        "FINISH" => 1.0,
        // A cancelled job leaves what was printed so far.
        "FAILED" => (sim.progress.max(f64::from(sim.percent)) / 100.0) as f32,
        _ => 0.0,
    };
    let color = sim
        .tray_now
        .and_then(|t| sim.trays.get(t as usize))
        .and_then(|t| t.as_ref())
        .and_then(|t| hex(&t.color))
        .unwrap_or([0.85, 0.85, 0.85]);
    let (cx, base, half, full) = (320, 300, 56, 132);
    let top = base - (full as f32 * done) as i32;
    if done > 0.0 {
        for y in top..base {
            // Faint layer lines.
            let band = if (y - base) % 3 == 0 { 0.9 } else { 1.0 };
            for x in cx - half..cx + half {
                let edge = 1.0 - 0.25 * ((x - cx) as f32 / half as f32).abs();
                c.set(x, y, shade(color, 0.72 * band * edge * light));
            }
        }
        // Top face, seen from slightly above.
        c.trapezoid(
            top - 10,
            top,
            (cx as f32 - half as f32 + 8.0, cx as f32 + half as f32 - 8.0),
            (cx as f32 - half as f32, cx as f32 + half as f32),
            |_, _| shade(color, 0.95 * light),
        );
    }

    // Gantry and toolhead: over the part while printing, parked otherwise.
    let printing = sim.gcode_state == "RUNNING";
    let head_x = if printing {
        cx + ((n as f32 * 0.9).sin() * (half as f32 - 10.0)) as i32
    } else if active {
        cx
    } else {
        520
    };
    let head_bottom = if active || done > 0.0 && sim.gcode_state != "FINISH" {
        top - 12
    } else {
        120
    };
    let head_bottom = head_bottom.clamp(70, 280);
    c.rect(
        0,
        head_bottom - 52,
        WIDTH as i32,
        head_bottom - 40,
        shade([0.11, 0.11, 0.12], light),
    );
    c.rect(
        head_x - 34,
        head_bottom - 62,
        head_x + 34,
        head_bottom - 8,
        shade([0.13, 0.13, 0.14], light),
    );
    c.rect(
        head_x - 30,
        head_bottom - 58,
        head_x + 30,
        head_bottom - 46,
        shade([0.22, 0.22, 0.24], light),
    );
    // Nozzle.
    c.trapezoid(
        head_bottom - 8,
        head_bottom,
        (head_x as f32 - 7.0, head_x as f32 + 7.0),
        (head_x as f32 - 2.0, head_x as f32 + 2.0),
        |_, _| shade([0.62, 0.52, 0.32], light),
    );
    // The hotend glows faintly when hot.
    if sim.nozzle > 150.0 {
        c.rect(head_x - 2, head_bottom - 2, head_x + 2, head_bottom, [0.9, 0.45, 0.15]);
    }

    // Sensor grain, different each frame like a real camera.
    for i in (0..c.px.len()).step_by(3) {
        let p = i / 3;
        let g = (noise((p % WIDTH) as i32, (p / WIDTH) as i32, n) - 0.5) * 10.0;
        for v in &mut c.px[i..i + 3] {
            *v = (f32::from(*v) + g).clamp(0.0, 255.0) as u8;
        }
    }

    let mut out = Vec::with_capacity(32 << 10);
    let encoder = jpeg_encoder::Encoder::new(&mut out, 70);
    if encoder
        .encode(&c.px, WIDTH as u16, HEIGHT as u16, jpeg_encoder::ColorType::Rgb)
        .is_err()
    {
        out.clear();
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn frames_are_jpegs_that_change_with_progress() {
        let mut s = SimState::demo(1.0);
        let idle = render(&s, 0);
        assert!(idle.starts_with(&[0xFF, 0xD8]) && idle.ends_with(&[0xFF, 0xD9]));
        s.gcode_state = "RUNNING".into();
        s.tray_now = Some(2);
        s.progress = 60.0;
        let busy = render(&s, 1);
        assert!(busy.starts_with(&[0xFF, 0xD8]));
        assert_ne!(idle, busy);
        assert!(busy.len() < 120_000, "{} bytes", busy.len());
    }
}
