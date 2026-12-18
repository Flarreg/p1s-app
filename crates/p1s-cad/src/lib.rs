//! CAD sketches for the iPad app.
//!
//! A sketch is a set of 2D entities (points, lines, circles, arcs) and
//! geometric constraints between them, drawn on a plane of the part. This
//! crate solves the constraints ([`solve`]) and finds the closed regions the
//! curves enclose ([`regions`]), which the OpenCascade kernel on the iPad
//! turns into faces for extrude, revolve, sweep and loft.
//!
//! Everything is in millimetres and radians.

pub mod export;
pub mod linalg;
pub mod regions;
pub mod sketch;
pub mod solve;

pub use regions::{find_chain, find_regions, regions_of, Loop, Region, Segment};
pub use sketch::{Constraint, Entity, Sketch};
pub use solve::{solve, SolveOptions, SolveReport, SolveStatus};
