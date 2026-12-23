//! The sketch model: points, curves that refer to them, and constraints.

use serde::{Deserialize, Serialize};

/// A sketch point. Lines, circles and arcs refer to points by index, so two
/// curves that share a point stay joined while the solver moves it.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Point {
    pub x: f64,
    pub y: f64,
}

impl Point {
    pub fn new(x: f64, y: f64) -> Self {
        Point { x, y }
    }
}

/// A curve. Construction curves guide other geometry and never make faces.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum Entity {
    Line {
        a: usize,
        b: usize,
        #[serde(default)]
        construction: bool,
    },
    Circle {
        center: usize,
        radius: f64,
        #[serde(default)]
        construction: bool,
    },
    /// Counter-clockwise from `start` to `end` around `center`. The solver
    /// keeps both ends at the same distance from the centre.
    Arc {
        center: usize,
        start: usize,
        end: usize,
        #[serde(default)]
        construction: bool,
    },
    /// A smooth curve through its fit points, in order. Closed splines run
    /// from the last point back to the first.
    Spline {
        fit: Vec<usize>,
        #[serde(default)]
        closed: bool,
        #[serde(default)]
        construction: bool,
    },
}

/// Points along a centripetal Catmull-Rom spline through `fit`, ends
/// included (a closed spline repeats its first point at the end). The curve
/// passes through every fit point and doesn't overshoot on uneven spacing.
pub fn spline_samples(fit: &[[f64; 2]], closed: bool) -> Vec<[f64; 2]> {
    let n = fit.len();
    if n < 2 {
        return fit.to_vec();
    }
    if n == 2 && !closed {
        return fit.to_vec();
    }
    const STEPS: usize = 16;
    let at = |i: isize| -> [f64; 2] {
        if closed {
            fit[i.rem_euclid(n as isize) as usize]
        } else if i < 0 {
            // Reflect the first span so the end tangent follows it.
            let (a, b) = (fit[0], fit[1]);
            [2.0 * a[0] - b[0], 2.0 * a[1] - b[1]]
        } else if i as usize >= n {
            let (a, b) = (fit[n - 1], fit[n - 2]);
            [2.0 * a[0] - b[0], 2.0 * a[1] - b[1]]
        } else {
            fit[i as usize]
        }
    };
    let spans = if closed { n } else { n - 1 };
    let mut out = Vec::with_capacity(spans * STEPS + 1);
    out.push(fit[0]);
    for k in 0..spans {
        let k = k as isize;
        let (p0, p1, p2, p3) = (at(k - 1), at(k), at(k + 1), at(k + 2));
        let knot = |a: [f64; 2], b: [f64; 2]| ((b[0] - a[0]).hypot(b[1] - a[1])).sqrt().max(1e-9);
        let t0 = 0.0;
        let t1 = t0 + knot(p0, p1);
        let t2 = t1 + knot(p1, p2);
        let t3 = t2 + knot(p2, p3);
        let lerp = |a: [f64; 2], b: [f64; 2], ta: f64, tb: f64, t: f64| {
            let w = (t - ta) / (tb - ta);
            [a[0] + (b[0] - a[0]) * w, a[1] + (b[1] - a[1]) * w]
        };
        for s in 1..=STEPS {
            if s == STEPS {
                out.push(p2);
                break;
            }
            let t = t1 + (t2 - t1) * s as f64 / STEPS as f64;
            let a1 = lerp(p0, p1, t0, t1, t);
            let a2 = lerp(p1, p2, t1, t2, t);
            let a3 = lerp(p2, p3, t2, t3, t);
            let b1 = lerp(a1, a2, t0, t2, t);
            let b2 = lerp(a2, a3, t1, t3, t);
            out.push(lerp(b1, b2, t1, t2, t));
        }
    }
    out
}

impl Entity {
    pub fn construction(&self) -> bool {
        match self {
            Entity::Line { construction, .. }
            | Entity::Circle { construction, .. }
            | Entity::Arc { construction, .. }
            | Entity::Spline { construction, .. } => *construction,
        }
    }

    pub fn points(&self) -> Vec<usize> {
        match *self {
            Entity::Line { a, b, .. } => vec![a, b],
            Entity::Circle { center, .. } => vec![center],
            Entity::Arc { center, start, end, .. } => vec![center, start, end],
            Entity::Spline { ref fit, .. } => fit.clone(),
        }
    }
}

/// A geometric or dimensional constraint. Indices are into `Sketch::points`
/// (`p`, `q`) or `Sketch::entities` (`line`, `circle`, `e`). Dimensions are
/// in millimetres; angles in radians.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum Constraint {
    Coincident {
        p: usize,
        q: usize,
    },
    Fixed {
        p: usize,
        x: f64,
        y: f64,
    },
    Horizontal {
        line: usize,
    },
    Vertical {
        line: usize,
    },
    /// Two points on a horizontal line.
    HorizontalPoints {
        p: usize,
        q: usize,
    },
    VerticalPoints {
        p: usize,
        q: usize,
    },
    Parallel {
        a: usize,
        b: usize,
    },
    Perpendicular {
        a: usize,
        b: usize,
    },
    /// Line and circle/arc, or two circles/arcs.
    Tangent {
        a: usize,
        b: usize,
    },
    /// Equal length for two lines, equal radius for two circles/arcs.
    Equal {
        a: usize,
        b: usize,
    },
    Collinear {
        a: usize,
        b: usize,
    },
    Concentric {
        a: usize,
        b: usize,
    },
    PointOnLine {
        p: usize,
        line: usize,
    },
    PointOnCircle {
        p: usize,
        circle: usize,
    },
    Midpoint {
        p: usize,
        line: usize,
    },
    /// `p` and `q` mirror each other across `line`.
    Symmetric {
        p: usize,
        q: usize,
        line: usize,
    },
    Distance {
        p: usize,
        q: usize,
        value: f64,
    },
    HorizontalDistance {
        p: usize,
        q: usize,
        value: f64,
    },
    VerticalDistance {
        p: usize,
        q: usize,
        value: f64,
    },
    PointLineDistance {
        p: usize,
        line: usize,
        value: f64,
    },
    Length {
        line: usize,
        value: f64,
    },
    Radius {
        circle: usize,
        value: f64,
    },
    Diameter {
        circle: usize,
        value: f64,
    },
    /// Angle from line `a` to line `b`, counter-clockwise.
    Angle {
        a: usize,
        b: usize,
        value: f64,
    },
}

impl Constraint {
    /// Whether this is a dimension (shown with a number the user can edit).
    pub fn is_dimension(&self) -> bool {
        matches!(
            self,
            Constraint::Distance { .. }
                | Constraint::HorizontalDistance { .. }
                | Constraint::VerticalDistance { .. }
                | Constraint::PointLineDistance { .. }
                | Constraint::Length { .. }
                | Constraint::Radius { .. }
                | Constraint::Diameter { .. }
                | Constraint::Angle { .. }
        )
    }

    pub fn value(&self) -> Option<f64> {
        match *self {
            Constraint::Distance { value, .. }
            | Constraint::HorizontalDistance { value, .. }
            | Constraint::VerticalDistance { value, .. }
            | Constraint::PointLineDistance { value, .. }
            | Constraint::Length { value, .. }
            | Constraint::Radius { value, .. }
            | Constraint::Diameter { value, .. }
            | Constraint::Angle { value, .. } => Some(value),
            _ => None,
        }
    }

    pub fn set_value(&mut self, v: f64) {
        match self {
            Constraint::Distance { value, .. }
            | Constraint::HorizontalDistance { value, .. }
            | Constraint::VerticalDistance { value, .. }
            | Constraint::PointLineDistance { value, .. }
            | Constraint::Length { value, .. }
            | Constraint::Radius { value, .. }
            | Constraint::Diameter { value, .. }
            | Constraint::Angle { value, .. } => *value = v,
            _ => {}
        }
    }
}

/// A sketch. Point 0 is the origin of the sketch plane and is always fixed.
#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
pub struct Sketch {
    pub points: Vec<Point>,
    pub entities: Vec<Entity>,
    pub constraints: Vec<Constraint>,
}

impl Sketch {
    /// An empty sketch with its origin point.
    pub fn new() -> Self {
        Sketch {
            points: vec![Point::new(0.0, 0.0)],
            entities: Vec::new(),
            constraints: Vec::new(),
        }
    }

    pub fn add_point(&mut self, x: f64, y: f64) -> usize {
        self.points.push(Point::new(x, y));
        self.points.len() - 1
    }

    pub fn add_line(&mut self, a: usize, b: usize) -> usize {
        self.entities.push(Entity::Line {
            a,
            b,
            construction: false,
        });
        self.entities.len() - 1
    }

    pub fn add_circle(&mut self, center: usize, radius: f64) -> usize {
        self.entities.push(Entity::Circle {
            center,
            radius,
            construction: false,
        });
        self.entities.len() - 1
    }

    pub fn add_arc(&mut self, center: usize, start: usize, end: usize) -> usize {
        self.entities.push(Entity::Arc {
            center,
            start,
            end,
            construction: false,
        });
        self.entities.len() - 1
    }

    pub fn constrain(&mut self, c: Constraint) -> usize {
        self.constraints.push(c);
        self.constraints.len() - 1
    }

    /// A rectangle from two corners: four lines, joined, two horizontal and
    /// two vertical. Returns the line indices (bottom, right, top, left).
    pub fn add_rectangle(&mut self, x0: f64, y0: f64, x1: f64, y1: f64) -> [usize; 4] {
        let p = [
            self.add_point(x0, y0),
            self.add_point(x1, y0),
            self.add_point(x1, y1),
            self.add_point(x0, y1),
        ];
        let l = [
            self.add_line(p[0], p[1]),
            self.add_line(p[1], p[2]),
            self.add_line(p[2], p[3]),
            self.add_line(p[3], p[0]),
        ];
        self.constrain(Constraint::Horizontal { line: l[0] });
        self.constrain(Constraint::Horizontal { line: l[2] });
        self.constrain(Constraint::Vertical { line: l[1] });
        self.constrain(Constraint::Vertical { line: l[3] });
        l
    }

    /// Checks every index, so a damaged document can't panic the solver.
    pub fn validate(&self) -> Result<(), String> {
        let np = self.points.len();
        let ne = self.entities.len();
        if np == 0 {
            return Err("the sketch has no origin point".into());
        }
        for (i, p) in self.points.iter().enumerate() {
            if !p.x.is_finite() || !p.y.is_finite() {
                return Err(format!("point {i} is not a number"));
            }
        }
        for (i, e) in self.entities.iter().enumerate() {
            if e.points().iter().any(|&p| p >= np) {
                return Err(format!("curve {i} refers to a missing point"));
            }
            if let Entity::Circle { radius, .. } = e {
                if !radius.is_finite() || *radius <= 0.0 {
                    return Err(format!("circle {i} has no size"));
                }
            }
            if let Entity::Spline { fit, closed, .. } = e {
                if fit.len() < 2 || (*closed && fit.len() < 3) {
                    return Err(format!("spline {i} needs more points"));
                }
            }
        }
        for (i, c) in self.constraints.iter().enumerate() {
            let (pts, lines, circles, curves): (Vec<usize>, Vec<usize>, Vec<usize>, Vec<usize>) = match *c {
                Constraint::Coincident { p, q }
                | Constraint::HorizontalPoints { p, q }
                | Constraint::VerticalPoints { p, q }
                | Constraint::Distance { p, q, .. }
                | Constraint::HorizontalDistance { p, q, .. }
                | Constraint::VerticalDistance { p, q, .. } => (vec![p, q], vec![], vec![], vec![]),
                Constraint::Fixed { p, .. } => (vec![p], vec![], vec![], vec![]),
                Constraint::Horizontal { line } | Constraint::Vertical { line } | Constraint::Length { line, .. } => {
                    (vec![], vec![line], vec![], vec![])
                }
                Constraint::Parallel { a, b }
                | Constraint::Perpendicular { a, b }
                | Constraint::Collinear { a, b }
                | Constraint::Angle { a, b, .. } => (vec![], vec![a, b], vec![], vec![]),
                Constraint::Tangent { a, b } | Constraint::Equal { a, b } => (vec![], vec![], vec![], vec![a, b]),
                Constraint::Concentric { a, b } => (vec![], vec![], vec![a, b], vec![]),
                Constraint::PointOnLine { p, line }
                | Constraint::Midpoint { p, line }
                | Constraint::PointLineDistance { p, line, .. } => (vec![p], vec![line], vec![], vec![]),
                Constraint::PointOnCircle { p, circle } => (vec![p], vec![], vec![circle], vec![]),
                Constraint::Symmetric { p, q, line } => (vec![p, q], vec![line], vec![], vec![]),
                Constraint::Radius { circle, .. } | Constraint::Diameter { circle, .. } => {
                    (vec![], vec![], vec![circle], vec![])
                }
            };
            let bad = pts.iter().any(|&p| p >= np)
                || curves.iter().any(|&e| e >= ne)
                || lines
                    .iter()
                    .any(|&e| !matches!(self.entities.get(e), Some(Entity::Line { .. })))
                || circles
                    .iter()
                    .any(|&e| !matches!(self.entities.get(e), Some(Entity::Circle { .. } | Entity::Arc { .. })));
            if bad {
                return Err(format!("constraint {i} refers to the wrong kind of geometry"));
            }
            if let Some(v) = c.value() {
                if !v.is_finite() {
                    return Err(format!("constraint {i} has no value"));
                }
                // A length or radius below zero would turn the shape inside
                // out (or flatten it) while the solver tried to meet it.
                // Offsets along an axis or from a line can be negative.
                let positive = matches!(
                    c,
                    Constraint::Length { .. } | Constraint::Radius { .. } | Constraint::Diameter { .. }
                );
                if (positive && v <= 0.0) || (matches!(c, Constraint::Distance { .. }) && v < 0.0) {
                    return Err(format!("dimension {i} has to be more than zero"));
                }
            }
        }
        Ok(())
    }
}
