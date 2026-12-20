//! Hands-on control: absolute moves, tracing a path in the air, the
//! printer's camera checks, nozzle setup, camera switches, finding the
//! printer, and playing music on the motors.
//!
//! Every motion command is refused while a job is loaded. The printer's own
//! soft limits stay on for every move (`M211`), so a move that would leave
//! the travel stops at its edge instead.

use bambu_proto::{limits, Command, NozzleKind, Sensitivity, XcamModule};

use crate::{CommandResult, P1sError, PrinterSession};

/// How readily the printer's spaghetti check pauses a print.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum DetectionSensitivity {
    Low,
    Medium,
    High,
}

impl From<Sensitivity> for DetectionSensitivity {
    fn from(s: Sensitivity) -> Self {
        match s {
            Sensitivity::Low => Self::Low,
            Sensitivity::Medium => Self::Medium,
            Sensitivity::High => Self::High,
        }
    }
}

impl From<DetectionSensitivity> for Sensitivity {
    fn from(s: DetectionSensitivity) -> Self {
        match s {
            DetectionSensitivity::Low => Self::Low,
            DetectionSensitivity::Medium => Self::Medium,
            DetectionSensitivity::High => Self::High,
        }
    }
}

/// The nozzle material, for nozzle setup.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum NozzleMaterial {
    StainlessSteel,
    HardenedSteel,
}

/// A point in the printer's coordinates, in millimetres from the front left.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct BedPoint {
    pub x: f32,
    pub y: f32,
}

/// The travel the remote control may use, for the app to draw and clamp to.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct PrinterTravel {
    pub x_max: f32,
    pub y_max: f32,
    pub z_max: f32,
    pub max_feed_mm_min: u32,
    pub max_path_points: u32,
    pub max_lift_mm: f32,
}

#[uniffi::export]
pub fn printer_travel() -> PrinterTravel {
    PrinterTravel {
        x_max: limits::BED_XY_MM,
        y_max: limits::BED_XY_MM,
        z_max: limits::BED_Z_MM,
        max_feed_mm_min: limits::MAX_FEED_MM_MIN,
        max_path_points: limits::MAX_PATH_POINTS as u32,
        max_lift_mm: limits::MAX_PATH_LIFT_MM,
    }
}

/// Simplify a drawn stroke to at most `max_points`, keeping its shape
/// (Ramer–Douglas–Peucker, tolerance raised until it fits), and keep every
/// point inside the bed.
#[uniffi::export]
pub fn simplify_path(points: Vec<BedPoint>, max_points: u32) -> Vec<BedPoint> {
    let clamp = |p: &BedPoint| BedPoint {
        x: if p.x.is_finite() {
            p.x.clamp(0.0, limits::BED_XY_MM)
        } else {
            0.0
        },
        y: if p.y.is_finite() {
            p.y.clamp(0.0, limits::BED_XY_MM)
        } else {
            0.0
        },
    };
    let mut pts: Vec<BedPoint> = points.iter().map(clamp).collect();
    let max = (max_points as usize).clamp(2, limits::MAX_PATH_POINTS);
    if pts.len() <= max {
        return pts;
    }
    // A long replayed layer can have hundreds of thousands of points; take
    // every nth first so the shape search below stays quick. The result
    // has at most 500 points, so this loses nothing you'd see.
    const WORK: usize = 8_000;
    if pts.len() > WORK {
        let step = pts.len().div_ceil(WORK);
        let last = pts[pts.len() - 1];
        pts = pts.into_iter().step_by(step).collect();
        if pts.last() != Some(&last) {
            pts.push(last);
        }
    }
    let mut tol = 0.05f32;
    loop {
        let out = rdp(&pts, tol);
        if out.len() <= max || tol > 256.0 {
            if out.len() <= max {
                return out;
            }
            // Can't happen with a tolerance this large, but never return
            // more than asked for.
            return vec![pts[0], pts[pts.len() - 1]];
        }
        tol *= 1.6;
    }
}

fn rdp(pts: &[BedPoint], tol: f32) -> Vec<BedPoint> {
    if pts.len() < 3 {
        return pts.to_vec();
    }
    let mut keep = vec![false; pts.len()];
    keep[0] = true;
    keep[pts.len() - 1] = true;
    let mut stack = vec![(0usize, pts.len() - 1)];
    while let Some((a, b)) = stack.pop() {
        let (pa, pb) = (pts[a], pts[b]);
        let (dx, dy) = (pb.x - pa.x, pb.y - pa.y);
        let len = (dx * dx + dy * dy).sqrt();
        let mut far = (0.0f32, a);
        for (i, p) in pts.iter().enumerate().take(b).skip(a + 1) {
            let d = if len < 1e-6 {
                ((p.x - pa.x).powi(2) + (p.y - pa.y).powi(2)).sqrt()
            } else {
                ((p.x - pa.x) * dy - (p.y - pa.y) * dx).abs() / len
            };
            if d > far.0 {
                far = (d, i);
            }
        }
        if far.0 > tol {
            keep[far.1] = true;
            stack.push((a, far.1));
            stack.push((far.1, b));
        }
    }
    pts.iter().zip(keep).filter(|(_, k)| *k).map(|(p, _)| *p).collect()
}

/// The outline to trace before a print: a rectangle around every part that
/// isn't skipped, `margin` millimetres out, as a closed path inside the bed.
/// Empty when no part has a footprint.
#[uniffi::export]
pub fn footprint_path(parts: Vec<crate::PlatePart>, margin: f32) -> Vec<BedPoint> {
    let mut lo = (f32::MAX, f32::MAX);
    let mut hi = (f32::MIN, f32::MIN);
    for p in parts.iter().filter(|p| !p.skipped && p.bbox.len() == 4) {
        if p.bbox.iter().any(|v| !v.is_finite()) {
            continue;
        }
        lo = (lo.0.min(p.bbox[0].min(p.bbox[2])), lo.1.min(p.bbox[1].min(p.bbox[3])));
        hi = (hi.0.max(p.bbox[0].max(p.bbox[2])), hi.1.max(p.bbox[1].max(p.bbox[3])));
    }
    if lo.0 > hi.0 {
        return Vec::new();
    }
    let m = if margin.is_finite() {
        margin.clamp(0.0, 20.0)
    } else {
        0.0
    };
    let c = |v: f32| v.clamp(0.0, limits::BED_XY_MM);
    let (x0, y0, x1, y1) = (c(lo.0 - m), c(lo.1 - m), c(hi.0 + m), c(hi.1 + m));
    vec![
        BedPoint { x: x0, y: y0 },
        BedPoint { x: x1, y: y0 },
        BedPoint { x: x1, y: y1 },
        BedPoint { x: x0, y: y1 },
        BedPoint { x: x0, y: y0 },
    ]
}

#[uniffi::export(async_runtime = "tokio")]
impl PrinterSession {
    /// Relative move at a chosen speed. Refused while a job is loaded.
    pub async fn jog_at(&self, x: f32, y: f32, z: f32, feed_mm_min: u32) -> Result<CommandResult, P1sError> {
        self.refuse_while_printing("move the axes")?;
        self.run(Command::Move { x, y, z, feed_mm_min }).await
    }

    /// Move to a position in the printer's coordinates. Home first: before
    /// homing the printer doesn't know where the toolhead is.
    pub async fn move_to(
        &self,
        x: Option<f32>,
        y: Option<f32>,
        z: Option<f32>,
        feed_mm_min: u32,
    ) -> Result<CommandResult, P1sError> {
        self.refuse_while_printing("move the axes")?;
        self.run(Command::MoveTo { x, y, z, feed_mm_min }).await
    }

    /// Lower the bed by `lift_mm`, then trace the points with no filament.
    pub async fn trace_path(
        &self,
        points: Vec<BedPoint>,
        lift_mm: f32,
        feed_mm_min: u32,
    ) -> Result<CommandResult, P1sError> {
        self.refuse_while_printing("trace a path")?;
        self.run(Command::TracePath {
            points: points.into_iter().map(|p| (p.x, p.y)).collect(),
            lift_mm,
            feed_mm_min,
        })
        .await
    }

    /// The printer's spaghetti check. `None` leaves an option as it is.
    pub async fn set_spaghetti_detection(
        &self,
        enabled: bool,
        pause_print: Option<bool>,
        sensitivity: Option<DetectionSensitivity>,
    ) -> Result<CommandResult, P1sError> {
        self.run(Command::Xcam {
            module: XcamModule::Spaghetti,
            enabled,
            pause_print,
            sensitivity: sensitivity.map(Into::into),
        })
        .await
    }

    /// Tell the printer which nozzle is fitted: 0.2, 0.4, 0.6 or 0.8 mm.
    pub async fn set_nozzle(&self, diameter: f32, material: NozzleMaterial) -> Result<CommandResult, P1sError> {
        self.refuse_while_printing("change the nozzle setting")?;
        let kind = match material {
            NozzleMaterial::StainlessSteel => NozzleKind::StainlessSteel,
            NozzleMaterial::HardenedSteel => NozzleKind::HardenedSteel,
        };
        self.run(Command::SetNozzle { diameter, kind }).await
    }

    pub async fn set_camera_recording(&self, on: bool) -> Result<CommandResult, P1sError> {
        self.run(Command::CameraRecording(on)).await
    }

    pub async fn set_camera_timelapse(&self, on: bool) -> Result<CommandResult, P1sError> {
        self.run(Command::CameraTimelapse(on)).await
    }

    /// Flash the chamber light five times.
    pub async fn blink_light(&self) -> Result<CommandResult, P1sError> {
        self.run(Command::BlinkLight).await
    }

    /// Play notes on the motors (see [`crate::music`]). Refused while a job
    /// is loaded.
    pub async fn play_tune(&self, tune: crate::MotorTune) -> Result<CommandResult, P1sError> {
        self.refuse_while_printing("play music on the motors")?;
        let g = crate::music::tune_gcode(&tune).map_err(|message| P1sError::Invalid { message })?;
        self.run(Command::Gcode(g)).await
    }
}

impl PrinterSession {
    fn refuse_while_printing(&self, what: &str) -> Result<(), P1sError> {
        let busy = self
            .printer
            .current_status()
            .state
            .as_ref()
            .is_some_and(|s| s.is_active());
        if busy {
            return Err(P1sError::Busy {
                message: format!("can't {what} while a job is loaded"),
            });
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn p(x: f32, y: f32) -> BedPoint {
        BedPoint { x, y }
    }

    fn part(skipped: bool, bbox: Vec<f32>) -> crate::PlatePart {
        crate::PlatePart {
            id: 1,
            name: "p".into(),
            skipped,
            bbox,
        }
    }

    #[test]
    fn footprint_wraps_parts_and_skips_skipped() {
        let path = footprint_path(
            vec![
                part(false, vec![100.0, 100.0, 120.0, 130.0]),
                part(false, vec![140.0, 90.0, 150.0, 110.0]),
                part(true, vec![0.0, 0.0, 10.0, 10.0]),
                part(false, vec![]),
            ],
            2.0,
        );
        assert_eq!(path.len(), 5);
        assert_eq!(path[0], p(98.0, 88.0));
        assert_eq!(path[2], p(152.0, 132.0));
        assert_eq!(path[4], path[0]);
        assert!(footprint_path(vec![], 2.0).is_empty());
        let edge = footprint_path(vec![part(false, vec![0.0, 0.0, 256.0, 256.0])], 5.0);
        assert!(edge
            .iter()
            .all(|q| (0.0..=256.0).contains(&q.x) && (0.0..=256.0).contains(&q.y)));
        assert!(footprint_path(vec![part(false, vec![f32::NAN, 0.0, 1.0, 1.0])], 1.0).is_empty());
    }

    #[test]
    fn simplify_keeps_ends_and_fits() {
        let pts: Vec<BedPoint> = (0..2000)
            .map(|i| {
                let t = i as f32 / 2000.0 * std::f32::consts::TAU;
                p(128.0 + 60.0 * t.cos(), 128.0 + 60.0 * t.sin())
            })
            .collect();
        let out = simplify_path(pts.clone(), 120);
        assert!(out.len() <= 120 && out.len() >= 8, "{}", out.len());
        assert_eq!(out[0], pts[0]);
        assert_eq!(*out.last().unwrap(), *pts.last().unwrap());
    }

    #[test]
    fn simplify_clamps_and_survives_junk() {
        let out = simplify_path(vec![p(-50.0, 10.0), p(f32::NAN, 400.0), p(300.0, f32::INFINITY)], 500);
        for q in &out {
            assert!((0.0..=256.0).contains(&q.x) && (0.0..=256.0).contains(&q.y));
        }
        assert!(simplify_path(vec![], 10).is_empty());
        // Asking for 0 or 1 point still gives a valid path of 2.
        let line: Vec<BedPoint> = (0..50).map(|i| p(i as f32, (i % 7) as f32)).collect();
        assert!(simplify_path(line, 0).len() <= 2);
    }
}
