//! The CAD tab's sketch solver and mesh export.
//!
//! Sketches cross as JSON in the shape `p1s_cad::Sketch` serialises to, so
//! the Swift document model can keep them as Codable values and save them
//! as they are. Meshes cross as little-endian byte buffers.

use crate::P1sError;
use p1s_cad::export::Body;
use p1s_cad::{find_chain, find_regions, solve, Sketch, SolveOptions};

fn invalid(message: impl Into<String>) -> P1sError {
    P1sError::Invalid {
        message: message.into(),
    }
}

/// A point being dragged on the sketch canvas.
#[derive(Debug, Clone, Copy, uniffi::Record)]
pub struct CadDrag {
    pub point: u32,
    pub x: f64,
    pub y: f64,
}

/// Solves a sketch and finds its regions.
///
/// Returns JSON `{"sketch": …, "report": …, "regions": […], "chain": […]|null}`:
/// the sketch with its points moved to satisfy the constraints, the solver's
/// report (status, degrees of freedom, failing and redundant constraints,
/// which points are fully defined), the closed regions largest first, and
/// the open path through the curves, for sweeps, when there is one.
#[uniffi::export]
pub fn cad_solve_sketch(sketch_json: String, drag: Option<CadDrag>) -> Result<String, P1sError> {
    let mut sketch: Sketch =
        serde_json::from_str(&sketch_json).map_err(|e| invalid(format!("Couldn't read the sketch: {e}")))?;
    if sketch.points.is_empty() {
        sketch.points.push(p1s_cad::sketch::Point::new(0.0, 0.0));
    }
    let options = SolveOptions {
        drag: drag.map(|d| (d.point as usize, d.x, d.y)),
        max_iterations: 0,
    };
    let report = solve(&mut sketch, &options);
    let (regions, chain) = if report.status == p1s_cad::SolveStatus::Invalid {
        (Vec::new(), None)
    } else {
        (find_regions(&sketch), find_chain(&sketch))
    };
    let out = serde_json::json!({
        "sketch": sketch,
        "report": report,
        "regions": regions,
        "chain": chain,
    });
    Ok(out.to_string())
}

/// One body's triangles for export.
#[derive(Debug, Clone, uniffi::Record)]
pub struct CadBody {
    pub name: String,
    /// Little-endian `f32` x, y, z per corner, in millimetres.
    pub positions: Vec<u8>,
    /// Little-endian `u32`, three per triangle.
    pub indices: Vec<u8>,
}

fn bodies(list: Vec<CadBody>) -> Result<Vec<Body>, P1sError> {
    list.into_iter()
        .map(|b| {
            if b.positions.len() % 12 != 0 || b.indices.len() % 12 != 0 {
                return Err(invalid(format!("{} has a broken mesh", b.name)));
            }
            Ok(Body {
                positions: b
                    .positions
                    .as_chunks::<4>()
                    .0
                    .iter()
                    .map(|c| f32::from_le_bytes(*c))
                    .collect(),
                indices: b
                    .indices
                    .as_chunks::<4>()
                    .0
                    .iter()
                    .map(|c| u32::from_le_bytes(*c))
                    .collect(),
                name: b.name,
            })
        })
        .collect()
}

/// A 3MF with one object per body.
#[uniffi::export]
pub fn cad_export_3mf(bodies_in: Vec<CadBody>) -> Result<Vec<u8>, P1sError> {
    p1s_cad::export::write_3mf(&bodies(bodies_in)?).map_err(invalid)
}

/// A binary STL of every body together.
#[uniffi::export]
pub fn cad_export_stl(bodies_in: Vec<CadBody>) -> Result<Vec<u8>, P1sError> {
    p1s_cad::export::write_stl(&bodies(bodies_in)?).map_err(invalid)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn solves_a_rectangle_from_json() {
        let mut s = Sketch::new();
        let [b, r, _, _] = s.add_rectangle(0.0, 0.0, 18.0, 9.0);
        s.constrain(p1s_cad::Constraint::Length { line: b, value: 20.0 });
        s.constrain(p1s_cad::Constraint::Length { line: r, value: 10.0 });
        let json = serde_json::to_string(&s).unwrap();
        let out: serde_json::Value = serde_json::from_str(&cad_solve_sketch(json, None).unwrap()).unwrap();
        assert_eq!(out["report"]["status"], "solved");
        let area = out["regions"][0]["area"].as_f64().unwrap();
        assert!((area - 200.0).abs() < 1e-6, "{area}");
        assert!(cad_solve_sketch("{".into(), None).is_err());
    }

    #[test]
    fn exports_bytes() {
        let f = |v: &[f32]| v.iter().flat_map(|x| x.to_le_bytes()).collect::<Vec<u8>>();
        let u = |v: &[u32]| v.iter().flat_map(|x| x.to_le_bytes()).collect::<Vec<u8>>();
        let body = CadBody {
            name: "Part".into(),
            positions: f(&[0., 0., 0., 1., 0., 0., 0., 1., 0., 0., 0., 1.]),
            indices: u(&[0, 2, 1, 0, 1, 3, 1, 2, 3, 0, 3, 2]),
        };
        assert_eq!(cad_export_stl(vec![body.clone()]).unwrap().len(), 284);
        assert!(cad_export_3mf(vec![body]).unwrap().starts_with(b"PK"));
        let bad = CadBody {
            name: "x".into(),
            positions: vec![0; 5],
            indices: vec![],
        };
        assert!(cad_export_stl(vec![bad]).is_err());
    }
}
