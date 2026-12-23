//! The constraint solver.
//!
//! Each constraint becomes one or two residual equations in the point
//! coordinates and circle radii. The solver runs damped Gauss–Newton with
//! minimum-norm steps, `dx = -W⁻¹Jᵀ(JW⁻¹Jᵀ + μI)⁻¹r`, so an under-constrained
//! sketch moves as little as it can and a dragged point (heavy weight) stays
//! where the finger is while the rest follows. After solving, the Jacobian's
//! row echelon form gives the degrees of freedom left, which points are fully
//! defined (drawn black, like a desktop CAD) and which constraints repeat what
//! others already say.

use crate::linalg::{echelon, solve_square, Matrix};
use crate::sketch::{Constraint, Entity, Sketch};
use serde::{Deserialize, Serialize};
use std::f64::consts::PI;

#[derive(Debug, Clone, Default)]
pub struct SolveOptions {
    /// A point being dragged and where to: it is moved there first and then
    /// held heavily, so other geometry gives way before it does.
    pub drag: Option<(usize, f64, f64)>,
    pub max_iterations: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SolveStatus {
    /// Every constraint holds.
    Solved,
    /// Some constraints contradict each other; `failing` lists them.
    Conflict,
    /// The sketch refers to missing geometry.
    Invalid,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SolveReport {
    pub status: SolveStatus,
    /// Degrees of freedom left. Zero means fully defined.
    pub dof: usize,
    pub max_residual: f64,
    pub iterations: usize,
    /// Constraints that don't hold after solving.
    pub failing: Vec<usize>,
    /// Constraints that add nothing, because earlier ones already fix it.
    pub redundant: Vec<usize>,
    /// Points whose position is fully defined.
    pub point_defined: Vec<bool>,
    /// Curves whose every point (and radius) is fully defined.
    pub entity_defined: Vec<bool>,
    /// Set when `status` is `Invalid`.
    pub message: Option<String>,
}

/// Parameter layout: x, y of each point, then the radius of each circle.
struct Layout {
    np: usize,
    radius_of: Vec<Option<usize>>,
    /// Full parameter index → unknown index (the origin is not unknown).
    unknown: Vec<Option<usize>>,
    n_unknown: usize,
}

impl Layout {
    fn new(s: &Sketch) -> Self {
        let np = s.points.len();
        let mut radius_of = vec![None; s.entities.len()];
        let mut n = 2 * np;
        for (i, e) in s.entities.iter().enumerate() {
            if matches!(e, Entity::Circle { .. }) {
                radius_of[i] = Some(n);
                n += 1;
            }
        }
        let mut unknown = vec![None; n];
        let mut k = 0;
        for (i, u) in unknown.iter_mut().enumerate() {
            if i >= 2 {
                *u = Some(k);
                k += 1;
            }
        }
        Layout {
            np,
            radius_of,
            unknown,
            n_unknown: k,
        }
    }

    fn pack(&self, s: &Sketch) -> Vec<f64> {
        let mut v = Vec::with_capacity(self.unknown.len());
        for p in &s.points {
            v.push(p.x);
            v.push(p.y);
        }
        for e in &s.entities {
            if let Entity::Circle { radius, .. } = e {
                v.push(*radius);
            }
        }
        v
    }

    fn unpack(&self, v: &[f64], s: &mut Sketch) {
        for (i, p) in s.points.iter_mut().enumerate() {
            p.x = v[2 * i];
            p.y = v[2 * i + 1];
        }
        for (i, e) in s.entities.iter_mut().enumerate() {
            if let (Entity::Circle { radius, .. }, Some(k)) = (e, self.radius_of[i]) {
                *radius = v[k].abs().max(1e-9);
            }
        }
    }
}

/// Evaluates residuals against a parameter vector.
struct Eval<'a> {
    s: &'a Sketch,
    l: &'a Layout,
    /// Per constraint, for circle–circle tangents: true when one is inside
    /// the other. Chosen from the starting geometry.
    internal: Vec<bool>,
    /// Per constraint, for line–circle tangents: which side of the line.
    side: Vec<f64>,
}

#[inline]
fn pt(v: &[f64], i: usize) -> (f64, f64) {
    (v[2 * i], v[2 * i + 1])
}

#[inline]
fn sub(a: (f64, f64), b: (f64, f64)) -> (f64, f64) {
    (a.0 - b.0, a.1 - b.1)
}

#[inline]
fn cross(a: (f64, f64), b: (f64, f64)) -> f64 {
    a.0 * b.1 - a.1 * b.0
}

#[inline]
fn dot(a: (f64, f64), b: (f64, f64)) -> f64 {
    a.0 * b.0 + a.1 * b.1
}

#[inline]
fn norm(a: (f64, f64)) -> f64 {
    a.0.hypot(a.1)
}

const TINY: f64 = 1e-12;

fn wrap(a: f64) -> f64 {
    let mut a = a % (2.0 * PI);
    if a > PI {
        a -= 2.0 * PI;
    } else if a <= -PI {
        a += 2.0 * PI;
    }
    a
}

impl Eval<'_> {
    fn line(&self, v: &[f64], e: usize) -> ((f64, f64), (f64, f64)) {
        match self.s.entities[e] {
            Entity::Line { a, b, .. } => (pt(v, a), pt(v, b)),
            _ => ((0.0, 0.0), (0.0, 0.0)),
        }
    }

    fn center(&self, v: &[f64], e: usize) -> (f64, f64) {
        match self.s.entities[e] {
            Entity::Circle { center, .. } | Entity::Arc { center, .. } => pt(v, center),
            _ => (0.0, 0.0),
        }
    }

    fn radius(&self, v: &[f64], e: usize) -> f64 {
        match self.s.entities[e] {
            Entity::Circle { .. } => v[self.l.radius_of[e].unwrap_or(0)],
            Entity::Arc { center, start, .. } => norm(sub(pt(v, start), pt(v, center))),
            _ => 0.0,
        }
    }

    fn is_line(&self, e: usize) -> bool {
        matches!(self.s.entities[e], Entity::Line { .. })
    }

    fn signed_dist(&self, v: &[f64], p: (f64, f64), line: usize) -> f64 {
        let (a, b) = self.line(v, line);
        let d = sub(b, a);
        cross(d, sub(p, a)) / norm(d).max(TINY)
    }

    /// Residuals of constraint `ci`, appended to `out`.
    fn constraint(&self, v: &[f64], ci: usize, out: &mut Vec<f64>) {
        match self.s.constraints[ci] {
            Constraint::Coincident { p, q } => {
                let d = sub(pt(v, p), pt(v, q));
                out.push(d.0);
                out.push(d.1);
            }
            Constraint::Fixed { p, x, y } => {
                let a = pt(v, p);
                out.push(a.0 - x);
                out.push(a.1 - y);
            }
            Constraint::Horizontal { line } => {
                let (a, b) = self.line(v, line);
                out.push(a.1 - b.1);
            }
            Constraint::Vertical { line } => {
                let (a, b) = self.line(v, line);
                out.push(a.0 - b.0);
            }
            Constraint::HorizontalPoints { p, q } => out.push(pt(v, p).1 - pt(v, q).1),
            Constraint::VerticalPoints { p, q } => out.push(pt(v, p).0 - pt(v, q).0),
            Constraint::Parallel { a, b } | Constraint::Perpendicular { a, b } => {
                let (a0, a1) = self.line(v, a);
                let (b0, b1) = self.line(v, b);
                let (da, db) = (sub(a1, a0), sub(b1, b0));
                let n = (norm(da) * norm(db)).max(TINY);
                if matches!(self.s.constraints[ci], Constraint::Parallel { .. }) {
                    out.push(cross(da, db) / n);
                } else {
                    out.push(dot(da, db) / n);
                }
            }
            Constraint::Collinear { a, b } => {
                let (b0, b1) = self.line(v, b);
                out.push(self.signed_dist(v, b0, a));
                out.push(self.signed_dist(v, b1, a));
            }
            Constraint::Tangent { a, b } => {
                if self.is_line(a) || self.is_line(b) {
                    let (line, circle) = if self.is_line(a) { (a, b) } else { (b, a) };
                    let d = self.signed_dist(v, self.center(v, circle), line);
                    out.push(d * self.side[ci] - self.radius(v, circle));
                } else {
                    let d = norm(sub(self.center(v, a), self.center(v, b)));
                    let (ra, rb) = (self.radius(v, a), self.radius(v, b));
                    out.push(if self.internal[ci] {
                        d - (ra - rb).abs()
                    } else {
                        d - (ra + rb)
                    });
                }
            }
            Constraint::Equal { a, b } => {
                if self.is_line(a) && self.is_line(b) {
                    let (a0, a1) = self.line(v, a);
                    let (b0, b1) = self.line(v, b);
                    out.push(norm(sub(a1, a0)) - norm(sub(b1, b0)));
                } else {
                    out.push(self.radius(v, a) - self.radius(v, b));
                }
            }
            Constraint::Concentric { a, b } => {
                let d = sub(self.center(v, a), self.center(v, b));
                out.push(d.0);
                out.push(d.1);
            }
            Constraint::PointOnLine { p, line } => out.push(self.signed_dist(v, pt(v, p), line)),
            Constraint::PointOnCircle { p, circle } => {
                out.push(norm(sub(pt(v, p), self.center(v, circle))) - self.radius(v, circle))
            }
            Constraint::Midpoint { p, line } => {
                let (a, b) = self.line(v, line);
                let m = pt(v, p);
                out.push(m.0 - (a.0 + b.0) / 2.0);
                out.push(m.1 - (a.1 + b.1) / 2.0);
            }
            Constraint::Symmetric { p, q, line } => {
                let (a, b) = self.line(v, line);
                let d = sub(b, a);
                let (pp, qq) = (pt(v, p), pt(v, q));
                let m = ((pp.0 + qq.0) / 2.0, (pp.1 + qq.1) / 2.0);
                let n = norm(d).max(TINY);
                out.push(cross(d, sub(m, a)) / n);
                out.push(dot(d, sub(qq, pp)) / n);
            }
            Constraint::Distance { p, q, value } => out.push(norm(sub(pt(v, p), pt(v, q))) - value),
            Constraint::HorizontalDistance { p, q, value } => out.push((pt(v, q).0 - pt(v, p).0).abs() - value),
            Constraint::VerticalDistance { p, q, value } => out.push((pt(v, q).1 - pt(v, p).1).abs() - value),
            Constraint::PointLineDistance { p, line, value } => {
                out.push(self.signed_dist(v, pt(v, p), line).abs() - value)
            }
            Constraint::Length { line, value } => {
                let (a, b) = self.line(v, line);
                out.push(norm(sub(b, a)) - value);
            }
            Constraint::Radius { circle, value } => out.push(self.radius(v, circle) - value),
            Constraint::Diameter { circle, value } => out.push(2.0 * self.radius(v, circle) - value),
            Constraint::Angle { a, b, value } => {
                let (a0, a1) = self.line(v, a);
                let (b0, b1) = self.line(v, b);
                let (da, db) = (sub(a1, a0), sub(b1, b0));
                out.push(wrap(cross(da, db).atan2(dot(da, db)) - value));
            }
        }
    }

    /// All residuals: arc radius consistency first (never blamed), then
    /// each constraint in order. Returns row ranges per constraint.
    fn residuals(&self, v: &[f64], out: &mut Vec<f64>) -> Vec<(usize, usize)> {
        out.clear();
        for e in &self.s.entities {
            if let Entity::Arc { center, start, end, .. } = *e {
                let c = pt(v, center);
                out.push(norm(sub(pt(v, end), c)) - norm(sub(pt(v, start), c)));
            }
        }
        let mut ranges = Vec::with_capacity(self.s.constraints.len());
        for ci in 0..self.s.constraints.len() {
            let start = out.len();
            self.constraint(v, ci, out);
            ranges.push((start, out.len()));
        }
        ranges
    }

    fn jacobian(&self, v: &[f64], m: usize) -> Matrix {
        let mut j = Matrix::zeros(m, self.l.n_unknown);
        let mut work = v.to_vec();
        let (mut rp, mut rm) = (Vec::with_capacity(m), Vec::with_capacity(m));
        for (full, u) in self.l.unknown.iter().enumerate() {
            let Some(col) = *u else { continue };
            let x = v[full];
            let h = 1e-7 * x.abs().max(1.0);
            work[full] = x + h;
            self.residuals(&work, &mut rp);
            work[full] = x - h;
            self.residuals(&work, &mut rm);
            work[full] = x;
            for r in 0..m {
                let d = (rp[r] - rm[r]) / (2.0 * h);
                if d != 0.0 {
                    j.set(r, col, d);
                }
            }
        }
        j
    }
}

fn sum_sq(r: &[f64]) -> f64 {
    r.iter().map(|x| x * x).sum()
}

fn max_abs(r: &[f64]) -> f64 {
    r.iter().fold(0.0f64, |m, x| m.max(x.abs()))
}

/// Solves `sketch` in place and reports what is left free and what failed.
pub fn solve(sketch: &mut Sketch, options: &SolveOptions) -> SolveReport {
    let invalid = |msg: String, s: &Sketch| SolveReport {
        status: SolveStatus::Invalid,
        dof: 0,
        max_residual: f64::INFINITY,
        iterations: 0,
        failing: Vec::new(),
        redundant: Vec::new(),
        point_defined: vec![false; s.points.len()],
        entity_defined: vec![false; s.entities.len()],
        message: Some(msg),
    };
    if let Err(e) = sketch.validate() {
        return invalid(e, sketch);
    }
    for (i, c) in sketch.constraints.iter().enumerate() {
        if let Constraint::Equal { a, b } = *c {
            let la = matches!(sketch.entities[a], Entity::Line { .. });
            let lb = matches!(sketch.entities[b], Entity::Line { .. });
            if la != lb {
                return invalid(format!("constraint {i} makes a line equal to a circle"), sketch);
            }
        }
    }
    // The origin never moves.
    sketch.points[0].x = 0.0;
    sketch.points[0].y = 0.0;

    let layout = Layout::new(sketch);
    let mut v = layout.pack(sketch);
    let mut heavy = vec![false; v.len()];
    if let Some((p, x, y)) = options.drag {
        if p > 0 && p < layout.np && x.is_finite() && y.is_finite() {
            v[2 * p] = x;
            v[2 * p + 1] = y;
            heavy[2 * p] = true;
            heavy[2 * p + 1] = true;
        }
    }

    let mut eval = Eval {
        s: sketch,
        l: &layout,
        internal: vec![false; sketch.constraints.len()],
        side: vec![1.0; sketch.constraints.len()],
    };
    for (ci, c) in sketch.constraints.iter().enumerate() {
        if let Constraint::Tangent { a, b } = *c {
            if eval.is_line(a) || eval.is_line(b) {
                let (line, circle) = if eval.is_line(a) { (a, b) } else { (b, a) };
                let d = eval.signed_dist(&v, eval.center(&v, circle), line);
                eval.side[ci] = if d < 0.0 { -1.0 } else { 1.0 };
            } else {
                let d = norm(sub(eval.center(&v, a), eval.center(&v, b)));
                let (ra, rb) = (eval.radius(&v, a), eval.radius(&v, b));
                eval.internal[ci] = (d - (ra - rb).abs()).abs() < (d - (ra + rb)).abs();
            }
        }
    }

    // Tolerance scales with the sketch size.
    let extent = v.iter().fold(1.0f64, |m, x| m.max(x.abs()));
    let tol = 1e-9 * extent;
    let max_iter = if options.max_iterations == 0 {
        60
    } else {
        options.max_iterations
    };

    let mut r = Vec::new();
    eval.residuals(&v, &mut r);
    let m = r.len();
    let n = layout.n_unknown;
    let winv: Vec<f64> = (0..v.len())
        .filter(|&i| layout.unknown[i].is_some())
        .map(|i| if heavy[i] { 1e-4 } else { 1.0 })
        .collect();
    let mut mu = 1e-10;
    let mut iterations = 0;
    let mut trial = vec![0.0; v.len()];
    let mut rt = Vec::with_capacity(m);
    while iterations < max_iter && m > 0 && max_abs(&r) > tol {
        iterations += 1;
        let j = eval.jacobian(&v, m);
        // A = J W⁻¹ Jᵀ + μI
        let mut a = Matrix::zeros(m, m);
        for p in 0..m {
            let rp = j.row(p);
            for q in p..m {
                let rq = j.row(q);
                let mut s = 0.0;
                for c in 0..n {
                    s += rp[c] * winv[c] * rq[c];
                }
                a.set(p, q, s);
                a.set(q, p, s);
            }
        }
        let scale = (0..m).fold(0.0f64, |acc, i| acc.max(a.at(i, i))).max(1e-12);
        for i in 0..m {
            let d = a.at(i, i) + mu * scale;
            a.set(i, i, d);
        }
        let Some(y) = solve_square(a, r.clone()) else {
            mu = (mu * 100.0).max(1e-6);
            continue;
        };
        let mut dx = vec![0.0; n];
        for (p, &yp) in y.iter().enumerate().take(m) {
            if yp == 0.0 {
                continue;
            }
            let row = j.row(p);
            for c in 0..n {
                dx[c] -= winv[c] * row[c] * yp;
            }
        }
        let f0 = sum_sq(&r);
        let mut alpha = 1.0;
        let mut improved = false;
        for _ in 0..8 {
            trial.copy_from_slice(&v);
            for (full, u) in layout.unknown.iter().enumerate() {
                if let Some(c) = *u {
                    trial[full] += alpha * dx[c];
                }
            }
            eval.residuals(&trial, &mut rt);
            if sum_sq(&rt) < f0 {
                improved = true;
                break;
            }
            alpha *= 0.5;
        }
        if improved {
            std::mem::swap(&mut v, &mut trial);
            std::mem::swap(&mut r, &mut rt);
            mu = (mu * 0.1).max(1e-14);
        } else {
            mu *= 100.0;
            if mu > 1e6 {
                break;
            }
        }
    }
    let ranges = eval.residuals(&v, &mut r);
    let max_residual = max_abs(&r);

    let failing: Vec<usize> = ranges
        .iter()
        .enumerate()
        .filter(|(_, &(a, b))| r[a..b].iter().any(|x| x.abs() > tol * 10.0))
        .map(|(i, _)| i)
        .collect();
    let status = if failing.is_empty() && max_residual <= tol * 10.0 {
        SolveStatus::Solved
    } else {
        SolveStatus::Conflict
    };

    // Freedom analysis at the solution.
    let (dof, redundant, determined) = if n == 0 {
        (0, Vec::new(), Vec::new())
    } else if m == 0 {
        (n, Vec::new(), vec![false; n])
    } else {
        let j = eval.jacobian(&v, m);
        let ech = echelon(&j, 1e-7);
        let mut red: Vec<usize> = Vec::new();
        for &row in &ech.dependent_rows {
            if let Some(ci) = ranges.iter().position(|&(a, b)| row >= a && row < b) {
                if !red.contains(&ci) {
                    red.push(ci);
                }
            }
        }
        (n - ech.rank, red, ech.determined(n, 1e-7))
    };
    let defined_param = |full: usize| match layout.unknown[full] {
        None => true,
        Some(c) => determined.get(c).copied().unwrap_or(false),
    };
    let point_defined: Vec<bool> = (0..layout.np)
        .map(|i| defined_param(2 * i) && defined_param(2 * i + 1))
        .collect();
    let entity_defined: Vec<bool> = sketch
        .entities
        .iter()
        .enumerate()
        .map(|(i, e)| {
            e.points().iter().all(|&p| point_defined[p]) && layout.radius_of[i].map(defined_param).unwrap_or(true)
        })
        .collect();

    layout.unpack(&v, sketch);
    SolveReport {
        status,
        dof,
        max_residual,
        iterations,
        failing: if status == SolveStatus::Solved {
            Vec::new()
        } else {
            failing
        },
        redundant,
        point_defined,
        entity_defined,
        message: None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sketch::Constraint as C;

    fn close(a: f64, b: f64) -> bool {
        (a - b).abs() < 1e-6
    }

    #[test]
    fn rectangle_becomes_fully_defined() {
        let mut s = Sketch::new();
        let l = s.add_rectangle(1.0, 2.0, 31.0, 18.0);
        let r = solve(&mut s, &SolveOptions::default());
        assert_eq!(r.status, SolveStatus::Solved);
        assert_eq!(r.dof, 4, "x, y, width, height");
        // Pin a corner to the origin and give it a size.
        let corner = match s.entities[l[0]] {
            Entity::Line { a, .. } => a,
            _ => unreachable!(),
        };
        s.constrain(C::Coincident { p: corner, q: 0 });
        s.constrain(C::Length {
            line: l[0],
            value: 40.0,
        });
        s.constrain(C::Length {
            line: l[1],
            value: 25.0,
        });
        let r = solve(&mut s, &SolveOptions::default());
        assert_eq!(r.status, SolveStatus::Solved, "{r:?}");
        assert_eq!(r.dof, 0);
        assert!(r.point_defined.iter().all(|&d| d));
        assert!(r.entity_defined.iter().all(|&d| d));
        let p2 = s.points[3];
        assert!(close(p2.x, 40.0) && close(p2.y, 25.0), "{p2:?}");
    }

    #[test]
    fn redundant_and_conflicting_constraints_are_named() {
        let mut s = Sketch::new();
        let l = s.add_rectangle(0.0, 0.0, 10.0, 5.0);
        let extra = s.constrain(C::Parallel { a: l[0], b: l[2] });
        let r = solve(&mut s, &SolveOptions::default());
        assert_eq!(r.status, SolveStatus::Solved);
        assert_eq!(r.redundant, vec![extra]);

        s.constraints.pop();
        s.constrain(C::Length {
            line: l[0],
            value: 10.0,
        });
        let bad = s.constrain(C::Distance {
            p: 1,
            q: 2,
            value: 30.0,
        });
        let r = solve(&mut s, &SolveOptions::default());
        assert_eq!(r.status, SolveStatus::Conflict);
        assert!(!r.failing.is_empty());
        assert!(r.failing.contains(&bad) || r.failing.len() > 1);
    }

    #[test]
    fn tangent_arc_slot() {
        // A slot: two horizontal lines joined by two tangent arcs.
        let mut s = Sketch::new();
        let c1 = s.add_point(0.0, 0.0);
        let c2 = s.add_point(30.0, 0.5);
        let a = s.add_point(0.0, -5.0);
        let b = s.add_point(30.0, -5.2);
        let c = s.add_point(30.0, 5.0);
        let d = s.add_point(0.0, 5.3);
        let bottom = s.add_line(a, b);
        let right = s.add_arc(c2, b, c);
        let top = s.add_line(c, d);
        let left = s.add_arc(c1, d, a);
        s.constrain(C::Coincident { p: c1, q: 0 });
        s.constrain(C::Horizontal { line: bottom });
        s.constrain(C::Tangent { a: bottom, b: right });
        s.constrain(C::Tangent { a: top, b: right });
        s.constrain(C::Tangent { a: bottom, b: left });
        s.constrain(C::Tangent { a: top, b: left });
        s.constrain(C::Equal { a: left, b: right });
        s.constrain(C::Radius {
            circle: left,
            value: 5.0,
        });
        s.constrain(C::Distance {
            p: c1,
            q: c2,
            value: 30.0,
        });
        let r = solve(&mut s, &SolveOptions::default());
        assert_eq!(r.status, SolveStatus::Solved, "{r:?}");
        assert!(close(s.points[c2].y, 0.0), "{:?}", s.points[c2]);
        assert!(close(s.points[c2].x.abs(), 30.0));
        assert!(
            close(s.points[a].y, -5.0) && close(s.points[d].y, 5.0),
            "{:?}",
            s.points
        );
        assert_eq!(r.dof, 0, "{r:?}");
    }

    #[test]
    fn dragging_moves_free_geometry_only() {
        let mut s = Sketch::new();
        let a = s.add_point(0.0, 0.0);
        let b = s.add_point(10.0, 0.0);
        let line = s.add_line(a, b);
        s.constrain(C::Coincident { p: a, q: 0 });
        s.constrain(C::Length { line, value: 10.0 });
        let r = solve(
            &mut s,
            &SolveOptions {
                drag: Some((b, 0.0, 20.0)),
                max_iterations: 0,
            },
        );
        assert_eq!(r.status, SolveStatus::Solved);
        let p = s.points[b];
        assert!(close(p.x, 0.0) && close(p.y, 10.0), "{p:?}");
        assert_eq!(r.dof, 1);
        assert!(!r.point_defined[b] && r.point_defined[a]);
    }

    #[test]
    fn angle_symmetry_and_circles() {
        let mut s = Sketch::new();
        let p1 = s.add_point(0.0, 0.0);
        let p2 = s.add_point(20.0, 1.0);
        let p3 = s.add_point(15.0, 10.0);
        let base = s.add_line(p1, p2);
        let side = s.add_line(p1, p3);
        s.constrain(C::Coincident { p: p1, q: 0 });
        s.constrain(C::Horizontal { line: base });
        s.constrain(C::Angle {
            a: base,
            b: side,
            value: PI / 3.0,
        });
        s.constrain(C::Length {
            line: side,
            value: 10.0,
        });
        let axis_end = s.add_point(0.0, 30.0);
        let axis = s.add_line(p1, axis_end);
        s.constrain(C::Vertical { line: axis });
        let m = s.add_point(-4.0, 9.0);
        s.constrain(C::Symmetric {
            p: p3,
            q: m,
            line: axis,
        });
        let c = s.add_circle(m, 2.0);
        s.constrain(C::Diameter { circle: c, value: 6.0 });
        let r = solve(&mut s, &SolveOptions::default());
        assert_eq!(r.status, SolveStatus::Solved, "{r:?}");
        assert!(close(s.points[p3].x, 5.0) && close(s.points[p3].y, 10.0 * (PI / 3.0).sin()));
        assert!(close(s.points[m].x, -5.0) && close(s.points[m].y, s.points[p3].y));
        assert!(matches!(s.entities[c], Entity::Circle { radius, .. } if close(radius, 3.0)));
    }

    #[test]
    fn bad_indices_are_reported_not_panicked() {
        let mut s = Sketch::new();
        s.constrain(C::Horizontal { line: 3 });
        let r = solve(&mut s, &SolveOptions::default());
        assert_eq!(r.status, SolveStatus::Invalid);
    }

    #[test]
    fn a_dimension_that_isnt_a_number_never_breaks_the_sketch() {
        // A typed value can arrive as NaN or infinity (a cleared field, a
        // division by zero in an expression). The sketch must stay drawable.
        for bad in [f64::NAN, f64::INFINITY, -f64::INFINITY] {
            let mut s = Sketch::new();
            let l = s.add_rectangle(0.0, 0.0, 30.0, 20.0);
            s.constrain(C::Length { line: l[0], value: bad });
            let r = solve(&mut s, &SolveOptions::default());
            assert_ne!(r.status, SolveStatus::Solved, "{bad}: {r:?}");
            assert!(
                s.points.iter().all(|p| p.x.is_finite() && p.y.is_finite()),
                "{bad}: points became {:?}",
                s.points
            );
        }
    }

    #[test]
    fn a_negative_or_zero_length_is_refused_not_drawn_inside_out() {
        let mut s = Sketch::new();
        let l = s.add_rectangle(0.0, 0.0, 30.0, 20.0);
        let before = s.points.clone();
        s.constrain(C::Length {
            line: l[0],
            value: -10.0,
        });
        let r = solve(&mut s, &SolveOptions::default());
        assert_ne!(r.status, SolveStatus::Solved, "{r:?}");
        assert_eq!(s.points, before, "nothing moved for a value that can't be");
    }

    #[test]
    fn a_big_sketch_solves_quickly() {
        // 100 rectangles side by side, each sized and pinned: 400 lines.
        let mut s = Sketch::new();
        for i in 0..100 {
            let x = f64::from(i) * 12.0;
            let l = s.add_rectangle(x, 0.0, x + 10.0, 8.0);
            s.constrain(C::Length {
                line: l[0],
                value: 10.0,
            });
            s.constrain(C::Length { line: l[1], value: 8.0 });
        }
        let started = std::time::Instant::now();
        let r = solve(&mut s, &SolveOptions::default());
        let took = started.elapsed();
        assert_eq!(r.status, SolveStatus::Solved, "{r:?}");
        // An iPad 10th gen is several times slower than the machine this runs on.
        assert!(took.as_millis() < 1500, "took {took:?}");
    }
}
