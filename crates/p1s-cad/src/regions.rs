//! Closed regions of a sketch, like the shaded profiles a desktop CAD offers
//! for extrude.
//!
//! Curves are split where they cross or touch, joined at shared ends, and
//! dangling ends are dropped. The rest is a planar graph; walking it with the
//! region on the left gives every bounded face (counter-clockwise, positive
//! area) and each connected piece's outer boundary (clockwise). A piece that
//! sits inside a face of another piece becomes a hole in the smallest face
//! that holds it, so a circle drawn inside a rectangle gives a plate with a
//! hole, and the circle on its own as a second region.

use crate::sketch::{spline_samples, Entity, Sketch};
use serde::{Deserialize, Serialize};
use std::f64::consts::{PI, TAU};

/// One boundary piece, as the kernel needs it.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum Segment {
    Line {
        a: [f64; 2],
        b: [f64; 2],
    },
    /// From angle `start`, turning by `sweep` (positive is counter-clockwise).
    Arc {
        center: [f64; 2],
        radius: f64,
        start: f64,
        sweep: f64,
    },
    Circle {
        center: [f64; 2],
        radius: f64,
    },
    /// A smooth curve, given as close points along it; the kernel fits a
    /// B-spline through them.
    Spline {
        points: Vec<[f64; 2]>,
    },
}

/// Distance along a polyline at each of its points.
fn cumulative(points: &[[f64; 2]]) -> Vec<f64> {
    let mut out = Vec::with_capacity(points.len());
    let mut total = 0.0;
    out.push(0.0);
    for w in points.windows(2) {
        total += (w[1][0] - w[0][0]).hypot(w[1][1] - w[0][1]);
        out.push(total);
    }
    out
}

/// The point at distance `d` along a polyline, and the span it falls in.
fn along(points: &[[f64; 2]], cum: &[f64], d: f64) -> ([f64; 2], usize) {
    let last = points.len() - 1;
    if d <= 0.0 {
        return (points[0], 0);
    }
    for i in 0..last {
        if d <= cum[i + 1] {
            let len = cum[i + 1] - cum[i];
            let w = if len > 0.0 { (d - cum[i]) / len } else { 0.0 };
            let (a, b) = (points[i], points[i + 1]);
            return ([a[0] + (b[0] - a[0]) * w, a[1] + (b[1] - a[1]) * w], i);
        }
    }
    (points[last], last.saturating_sub(1))
}

impl Segment {
    /// The straight pieces of a spline; other segments as they are.
    fn pieces(&self) -> Vec<Segment> {
        match self {
            Segment::Spline { points } => points.windows(2).map(|w| Segment::Line { a: w[0], b: w[1] }).collect(),
            other => vec![other.clone()],
        }
    }

    pub fn start_point(&self) -> [f64; 2] {
        match *self {
            Segment::Line { a, .. } => a,
            Segment::Arc {
                center, radius, start, ..
            } => [center[0] + radius * start.cos(), center[1] + radius * start.sin()],
            Segment::Circle { center, radius } => [center[0] + radius, center[1]],
            Segment::Spline { ref points } => points[0],
        }
    }

    pub fn end_point(&self) -> [f64; 2] {
        match *self {
            Segment::Line { b, .. } => b,
            Segment::Arc {
                center,
                radius,
                start,
                sweep,
            } => [
                center[0] + radius * (start + sweep).cos(),
                center[1] + radius * (start + sweep).sin(),
            ],
            Segment::Circle { .. } => self.start_point(),
            Segment::Spline { ref points } => points[points.len() - 1],
        }
    }

    fn reversed(&self) -> Segment {
        match *self {
            Segment::Line { a, b } => Segment::Line { a: b, b: a },
            Segment::Arc {
                center,
                radius,
                start,
                sweep,
            } => Segment::Arc {
                center,
                radius,
                start: start + sweep,
                sweep: -sweep,
            },
            // A clockwise full turn.
            Segment::Circle { center, radius } => Segment::Arc {
                center,
                radius,
                start: 0.0,
                sweep: -TAU,
            },
            Segment::Spline { ref points } => Segment::Spline {
                points: points.iter().rev().copied().collect(),
            },
        }
    }

    fn point_at(&self, t: f64) -> [f64; 2] {
        match *self {
            Segment::Line { a, b } => [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t],
            Segment::Arc {
                center,
                radius,
                start,
                sweep,
            } => {
                let ang = start + sweep * t;
                [center[0] + radius * ang.cos(), center[1] + radius * ang.sin()]
            }
            Segment::Circle { center, radius } => {
                let ang = TAU * t;
                [center[0] + radius * ang.cos(), center[1] + radius * ang.sin()]
            }
            Segment::Spline { ref points } => {
                let cum = cumulative(points);
                along(points, &cum, t * cum[cum.len() - 1]).0
            }
        }
    }

    fn length(&self) -> f64 {
        match *self {
            Segment::Line { a, b } => (b[0] - a[0]).hypot(b[1] - a[1]),
            Segment::Arc { radius, sweep, .. } => radius * sweep.abs(),
            Segment::Circle { radius, .. } => TAU * radius,
            Segment::Spline { ref points } => cumulative(points).last().copied().unwrap_or(0.0),
        }
    }

    /// Signed area between the segment and the origin (shoelace plus the
    /// circular segment for arcs). Summed round a loop it gives the area.
    fn area_term(&self) -> f64 {
        let p = self.start_point();
        let q = self.end_point();
        let tri = (p[0] * q[1] - q[0] * p[1]) / 2.0;
        match *self {
            Segment::Line { .. } => tri,
            Segment::Arc { radius, sweep, .. } => tri + radius * radius / 2.0 * (sweep - sweep.sin()),
            Segment::Circle { radius, .. } => PI * radius * radius,
            Segment::Spline { ref points } => points
                .windows(2)
                .map(|w| (w[0][0] * w[1][1] - w[1][0] * w[0][1]) / 2.0)
                .sum(),
        }
    }

    /// Points along the segment, end included, start left out.
    fn tessellate(&self, out: &mut Vec<[f64; 2]>) {
        if let Segment::Spline { points } = self {
            out.extend_from_slice(&points[1..]);
            return;
        }
        let steps = match *self {
            Segment::Line { .. } => 1,
            Segment::Arc { sweep, .. } => ((sweep.abs() / (PI / 36.0)).ceil() as usize).clamp(2, 144),
            Segment::Circle { .. } => 72,
            Segment::Spline { .. } => 1,
        };
        for i in 1..=steps {
            out.push(self.point_at(i as f64 / steps as f64));
        }
    }
}

/// A closed boundary.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Loop {
    pub segments: Vec<Segment>,
    /// Signed area: positive when counter-clockwise.
    pub area: f64,
    /// The boundary as points, for drawing and hit testing.
    pub outline: Vec<[f64; 2]>,
}

impl Loop {
    fn new(segments: Vec<Segment>) -> Self {
        let area = segments.iter().map(Segment::area_term).sum();
        let mut outline = vec![segments[0].start_point()];
        for s in &segments {
            s.tessellate(&mut outline);
        }
        outline.pop();
        Loop {
            segments,
            area,
            outline,
        }
    }

    fn reversed(&self) -> Loop {
        Loop::new(self.segments.iter().rev().map(Segment::reversed).collect())
    }

    fn contains(&self, p: [f64; 2]) -> bool {
        point_in(&self.outline, p)
    }
}

fn point_in(poly: &[[f64; 2]], p: [f64; 2]) -> bool {
    let mut inside = false;
    let n = poly.len();
    let mut j = n - 1;
    for i in 0..n {
        let (a, b) = (poly[i], poly[j]);
        if (a[1] > p[1]) != (b[1] > p[1]) {
            let x = a[0] + (p[1] - a[1]) / (b[1] - a[1]) * (b[0] - a[0]);
            if p[0] < x {
                inside = !inside;
            }
        }
        j = i;
    }
    inside
}

/// A face the user can pick: an outer boundary (counter-clockwise) and holes
/// (clockwise).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Region {
    pub outer: Loop,
    pub holes: Vec<Loop>,
    /// Net area in mm².
    pub area: f64,
    /// A point well inside the region, for its label and for picking.
    pub label: [f64; 2],
}

impl Region {
    pub fn contains(&self, p: [f64; 2]) -> bool {
        self.outer.contains(p) && !self.holes.iter().any(|h| h.contains(p))
    }
}

fn entity_segment(s: &Sketch, e: &Entity) -> Option<Segment> {
    let p = |i: usize| [s.points[i].x, s.points[i].y];
    match *e {
        Entity::Spline { ref fit, closed, .. } => {
            let pts: Vec<[f64; 2]> = fit.iter().map(|&i| p(i)).collect();
            let points = spline_samples(&pts, closed);
            (points.len() >= 2).then_some(Segment::Spline { points })
        }
        Entity::Line { a, b, .. } => Some(Segment::Line { a: p(a), b: p(b) }),
        Entity::Circle { center, radius, .. } => Some(Segment::Circle {
            center: p(center),
            radius,
        }),
        Entity::Arc { center, start, end, .. } => {
            let c = p(center);
            let (s0, e0) = (p(start), p(end));
            let radius = (s0[0] - c[0]).hypot(s0[1] - c[1]);
            let a0 = (s0[1] - c[1]).atan2(s0[0] - c[0]);
            let a1 = (e0[1] - c[1]).atan2(e0[0] - c[0]);
            let mut sweep = (a1 - a0).rem_euclid(TAU);
            if sweep < 1e-12 {
                sweep = TAU;
            }
            (radius > 0.0).then_some(Segment::Arc {
                center: c,
                radius,
                start: a0,
                sweep,
            })
        }
    }
}

/// Parameters along `a` (0–1, or the circle's turn fraction) where it meets `b`.
fn intersections(a: &Segment, b: &Segment, eps: f64, out: &mut Vec<f64>) {
    let add_points = |pts: &[[f64; 2]], out: &mut Vec<f64>| {
        for &q in pts {
            if let (Some(ta), true) = (param_of(a, q, eps), param_of(b, q, eps).is_some()) {
                out.push(ta);
            }
        }
    };
    if matches!(a, Segment::Spline { .. }) || matches!(b, Segment::Spline { .. }) {
        // Through the straight pieces, then back to parameters on the whole.
        let mut pts = Vec::new();
        for pa in a.pieces() {
            for pb in b.pieces() {
                let mut ts = Vec::new();
                intersections(&pa, &pb, eps, &mut ts);
                pts.extend(ts.into_iter().map(|t| pa.point_at(t)));
            }
        }
        add_points(&pts, out);
        return;
    }
    match (a, b) {
        (Segment::Line { a: p, b: q }, Segment::Line { a: r, b: s }) => {
            let d1 = [q[0] - p[0], q[1] - p[1]];
            let d2 = [s[0] - r[0], s[1] - r[1]];
            let den = d1[0] * d2[1] - d1[1] * d2[0];
            let l1 = d1[0].hypot(d1[1]);
            let l2 = d2[0].hypot(d2[1]);
            if den.abs() > 1e-12 * l1 * l2 {
                let w = [r[0] - p[0], r[1] - p[1]];
                let t = (w[0] * d2[1] - w[1] * d2[0]) / den;
                let pt = [p[0] + d1[0] * t, p[1] + d1[1] * t];
                add_points(&[pt], out);
            } else {
                // Parallel: overlapping collinear lines meet at each other's ends.
                add_points(&[*r, *s, *p, *q], out);
            }
        }
        _ => {
            let pts = curve_points(a, b);
            add_points(&pts, out);
        }
    }
}

fn circle_of(s: &Segment) -> Option<([f64; 2], f64)> {
    match *s {
        Segment::Arc { center, radius, .. } | Segment::Circle { center, radius } => Some((center, radius)),
        Segment::Line { .. } | Segment::Spline { .. } => None,
    }
}

/// Meeting points of a line or circle with a circle, ignoring extents.
fn curve_points(a: &Segment, b: &Segment) -> Vec<[f64; 2]> {
    match (circle_of(a), circle_of(b)) {
        (Some((c1, r1)), Some((c2, r2))) => {
            let dx = c2[0] - c1[0];
            let dy = c2[1] - c1[1];
            let d = dx.hypot(dy);
            if d < 1e-12 || d > r1 + r2 + 1e-9 * (r1 + r2) || d < (r1 - r2).abs() - 1e-9 * (r1 + r2) {
                return Vec::new();
            }
            let along = (d * d + r1 * r1 - r2 * r2) / (2.0 * d);
            let h = (r1 * r1 - along * along).max(0.0).sqrt();
            let m = [c1[0] + dx * along / d, c1[1] + dy * along / d];
            if h < 1e-9 * r1 {
                vec![m]
            } else {
                vec![
                    [m[0] - dy * h / d, m[1] + dx * h / d],
                    [m[0] + dy * h / d, m[1] - dx * h / d],
                ]
            }
        }
        (None, Some((c, r))) | (Some((c, r)), None) => {
            let line = if circle_of(a).is_none() { a } else { b };
            let Segment::Line { a: p, b: q } = *line else {
                return Vec::new();
            };
            let d = [q[0] - p[0], q[1] - p[1]];
            let f = [p[0] - c[0], p[1] - c[1]];
            let aa = d[0] * d[0] + d[1] * d[1];
            if aa < 1e-24 {
                return Vec::new();
            }
            let bb = 2.0 * (f[0] * d[0] + f[1] * d[1]);
            let cc = f[0] * f[0] + f[1] * f[1] - r * r;
            let disc = bb * bb - 4.0 * aa * cc;
            let tol = 1e-9 * bb.abs().max(aa * r.max(1.0));
            if disc < -tol {
                return Vec::new();
            }
            let sq = disc.max(0.0).sqrt();
            let ts = if sq < 1e-12 {
                vec![-bb / (2.0 * aa)]
            } else {
                vec![(-bb - sq) / (2.0 * aa), (-bb + sq) / (2.0 * aa)]
            };
            ts.into_iter().map(|t| [p[0] + d[0] * t, p[1] + d[1] * t]).collect()
        }
        (None, None) => Vec::new(),
    }
}

/// Where `q` lies along `s` (within `eps`), as a 0–1 parameter.
fn param_of(s: &Segment, q: [f64; 2], eps: f64) -> Option<f64> {
    match *s {
        Segment::Line { a, b } => {
            let d = [b[0] - a[0], b[1] - a[1]];
            let len2 = d[0] * d[0] + d[1] * d[1];
            if len2 < 1e-24 {
                return None;
            }
            let t = ((q[0] - a[0]) * d[0] + (q[1] - a[1]) * d[1]) / len2;
            let along = [a[0] + d[0] * t, a[1] + d[1] * t];
            let off = (q[0] - along[0]).hypot(q[1] - along[1]);
            let te = eps / len2.sqrt();
            (off <= eps && t >= -te && t <= 1.0 + te).then_some(t.clamp(0.0, 1.0))
        }
        Segment::Arc {
            center,
            radius,
            start,
            sweep,
        } => {
            let off = ((q[0] - center[0]).hypot(q[1] - center[1]) - radius).abs();
            if off > eps {
                return None;
            }
            let ang = (q[1] - center[1]).atan2(q[0] - center[0]);
            let rel = if sweep >= 0.0 {
                (ang - start).rem_euclid(TAU)
            } else {
                (start - ang).rem_euclid(TAU)
            };
            let te = eps / radius;
            let total = sweep.abs();
            if rel <= total + te {
                Some((rel / total).clamp(0.0, 1.0))
            } else if rel >= TAU - te {
                Some(0.0)
            } else {
                None
            }
        }
        Segment::Circle { center, radius } => {
            let off = ((q[0] - center[0]).hypot(q[1] - center[1]) - radius).abs();
            if off > eps {
                return None;
            }
            let ang = (q[1] - center[1]).atan2(q[0] - center[0]);
            Some(ang.rem_euclid(TAU) / TAU)
        }
        Segment::Spline { ref points } => {
            let cum = cumulative(points);
            let total = cum[cum.len() - 1];
            if total <= 0.0 {
                return None;
            }
            let mut best: Option<(f64, f64)> = None;
            for i in 0..points.len() - 1 {
                let line = Segment::Line {
                    a: points[i],
                    b: points[i + 1],
                };
                if let Some(tl) = param_of(&line, q, eps) {
                    let pt = line.point_at(tl);
                    let off = (q[0] - pt[0]).hypot(q[1] - pt[1]);
                    let t = (cum[i] + tl * (cum[i + 1] - cum[i])) / total;
                    if best.is_none_or(|b| off < b.0) {
                        best = Some((off, t));
                    }
                }
            }
            best.map(|b| b.1)
        }
    }
}

/// The piece of `s` between parameters `t0` and `t1`.
fn piece(s: &Segment, t0: f64, t1: f64) -> Segment {
    match *s {
        Segment::Line { .. } => Segment::Line {
            a: s.point_at(t0),
            b: s.point_at(t1),
        },
        Segment::Arc {
            center,
            radius,
            start,
            sweep,
        } => Segment::Arc {
            center,
            radius,
            start: start + sweep * t0,
            sweep: sweep * (t1 - t0),
        },
        Segment::Circle { center, radius } => Segment::Arc {
            center,
            radius,
            start: TAU * t0,
            sweep: TAU * (t1 - t0),
        },
        Segment::Spline { ref points } => {
            let cum = cumulative(points);
            let total = cum[cum.len() - 1];
            let (d0, d1) = (t0 * total, t1 * total);
            let (p0, i0) = along(points, &cum, d0);
            let (p1, i1) = along(points, &cum, d1);
            let mut pts = vec![p0];
            for i in (i0 + 1)..=i1.min(points.len() - 1) {
                if cum[i] > d0 && cum[i] < d1 {
                    pts.push(points[i]);
                }
            }
            pts.push(p1);
            Segment::Spline { points: pts }
        }
    }
}

struct Graph {
    verts: Vec<[f64; 2]>,
    /// (from, to, segment from→to)
    edges: Vec<(usize, usize, Segment)>,
}

impl Graph {
    fn vertex(&mut self, p: [f64; 2], eps: f64) -> usize {
        if let Some(i) = self.verts.iter().position(|v| (v[0] - p[0]).hypot(v[1] - p[1]) <= eps) {
            return i;
        }
        self.verts.push(p);
        self.verts.len() - 1
    }
}

/// Every closed region the sketch's non-construction curves enclose,
/// largest first.
pub fn find_regions(sketch: &Sketch) -> Vec<Region> {
    if sketch.validate().is_err() {
        return Vec::new();
    }
    let segs: Vec<Segment> = sketch
        .entities
        .iter()
        .filter(|e| !e.construction())
        .filter_map(|e| entity_segment(sketch, e))
        .filter(|s| s.length() > 1e-9)
        .collect();
    regions_of(&segs)
}

/// Regions of loose segments.
pub fn regions_of(segs: &[Segment]) -> Vec<Region> {
    if segs.is_empty() {
        return Vec::new();
    }
    let extent = segs
        .iter()
        .flat_map(|s| {
            let p = s.start_point();
            let q = s.end_point();
            let r = circle_of(s).map(|(c, r)| c[0].abs().max(c[1].abs()) + r).unwrap_or(0.0);
            [p[0].abs(), p[1].abs(), q[0].abs(), q[1].abs(), r]
        })
        .fold(1.0f64, f64::max);
    let eps = 1e-7 * extent;

    // Split at crossings.
    let mut graph = Graph {
        verts: Vec::new(),
        edges: Vec::new(),
    };
    let mut lone_circles: Vec<Segment> = Vec::new();
    for (i, s) in segs.iter().enumerate() {
        let mut ts: Vec<f64> = Vec::new();
        for (j, o) in segs.iter().enumerate() {
            if i != j {
                intersections(s, o, eps, &mut ts);
            }
        }
        let is_circle = matches!(s, Segment::Circle { .. });
        if is_circle {
            if ts.is_empty() {
                lone_circles.push(s.clone());
                continue;
            }
        } else {
            ts.push(0.0);
            ts.push(1.0);
        }
        ts.sort_by(f64::total_cmp);
        let min_dt = eps / s.length().max(eps);
        ts.dedup_by(|a, b| (*a - *b).abs() <= min_dt);
        if is_circle {
            // Wrap round: the last piece runs past a full turn to the first.
            if ts.len() > 1 && (ts[0] + 1.0 - ts[ts.len() - 1]).abs() <= min_dt {
                ts.pop();
            }
            let first = ts[0];
            ts.push(first + 1.0);
        }
        for w in ts.windows(2) {
            if w[1] - w[0] <= min_dt {
                continue;
            }
            let p = piece(s, w[0], w[1]);
            if p.length() <= eps {
                continue;
            }
            let a = graph.vertex(p.start_point(), eps * 10.0);
            let b = graph.vertex(p.end_point(), eps * 10.0);
            if a == b && matches!(p, Segment::Line { .. }) {
                continue;
            }
            graph.edges.push((a, b, p));
        }
    }

    // Drop duplicate edges (two curves drawn over each other) and dangling ends.
    let mut keep = vec![true; graph.edges.len()];
    for i in 0..graph.edges.len() {
        for j in 0..i {
            if !keep[j] {
                continue;
            }
            let (a1, b1, ref s1) = graph.edges[i];
            let (a2, b2, ref s2) = graph.edges[j];
            let same_ends = (a1 == a2 && b1 == b2) || (a1 == b2 && b1 == a2);
            if same_ends {
                let m1 = s1.point_at(0.5);
                let m2 = s2.point_at(0.5);
                if (m1[0] - m2[0]).hypot(m1[1] - m2[1]) <= eps * 10.0 {
                    keep[i] = false;
                }
            }
        }
    }
    loop {
        let mut degree = vec![0usize; graph.verts.len()];
        for (k, &(a, b, _)) in graph.edges.iter().enumerate() {
            if keep[k] {
                degree[a] += 1;
                degree[b] += 1;
            }
        }
        let mut changed = false;
        for (k, &(a, b, _)) in graph.edges.iter().enumerate() {
            if keep[k] && a != b && (degree[a] == 1 || degree[b] == 1) {
                keep[k] = false;
                changed = true;
            }
        }
        if !changed {
            break;
        }
    }
    let edges: Vec<(usize, usize, Segment)> = graph
        .edges
        .into_iter()
        .zip(keep)
        .filter(|(_, k)| *k)
        .map(|(e, _)| e)
        .collect();

    // Half-edges: 2k is edge k forwards, 2k+1 backwards.
    let half = |h: usize| -> (usize, usize, Segment) {
        let (a, b, ref s) = edges[h / 2];
        if h.is_multiple_of(2) {
            (a, b, s.clone())
        } else {
            (b, a, s.reversed())
        }
    };
    let probe = 1e-3 * extent;
    let mut outgoing: Vec<Vec<(f64, usize)>> = vec![Vec::new(); graph.verts.len()];
    for h in 0..edges.len() * 2 {
        let (from, _, s) = half(h);
        let t = (probe / s.length()).min(0.25);
        let o = graph.verts[from];
        let q = s.point_at(t);
        outgoing[from].push(((q[1] - o[1]).atan2(q[0] - o[0]), h));
    }
    for list in &mut outgoing {
        list.sort_by(|a, b| a.0.total_cmp(&b.0));
    }
    let next_of = |h: usize| -> usize {
        let (_, to, _) = half(h);
        let twin = h ^ 1;
        let list = &outgoing[to];
        let pos = list.iter().position(|&(_, x)| x == twin).unwrap_or(0);
        list[(pos + list.len() - 1) % list.len()].1
    };

    let mut seen = vec![false; edges.len() * 2];
    let mut faces: Vec<(Loop, usize)> = Vec::new(); // (loop, component vertex)
    for start in 0..edges.len() * 2 {
        if seen[start] {
            continue;
        }
        let mut segsl = Vec::new();
        let mut h = start;
        let mut guard = 0;
        while !seen[h] && guard <= edges.len() * 2 {
            seen[h] = true;
            segsl.push(half(h).2);
            h = next_of(h);
            guard += 1;
        }
        if h == start && !segsl.is_empty() {
            faces.push((Loop::new(segsl), half(start).0));
        }
    }

    // Components by vertex.
    let mut comp: Vec<usize> = (0..graph.verts.len()).collect();
    fn find(c: &mut [usize], x: usize) -> usize {
        let mut r = x;
        while c[r] != r {
            r = c[r];
        }
        let mut y = x;
        while c[y] != r {
            let n = c[y];
            c[y] = r;
            y = n;
        }
        r
    }
    for &(a, b, _) in &edges {
        let (ra, rb) = (find(&mut comp, a), find(&mut comp, b));
        comp[ra] = rb;
    }

    struct Face {
        outer: Loop,
        holes: Vec<Loop>,
        comp: usize,
    }
    let mut bounded: Vec<Face> = Vec::new();
    let mut outers: Vec<(Loop, usize)> = Vec::new(); // CCW boundary of a component, component id
    for (l, v) in faces {
        let c = find(&mut comp, v);
        if l.area > eps * eps {
            bounded.push(Face {
                outer: l,
                holes: Vec::new(),
                comp: c,
            });
        } else if l.area < -eps * eps {
            outers.push((l.reversed(), c));
        }
    }
    let lone_base = graph.verts.len();
    for (i, c) in lone_circles.iter().enumerate() {
        let l = Loop::new(vec![c.clone()]);
        bounded.push(Face {
            outer: l.clone(),
            holes: Vec::new(),
            comp: lone_base + i,
        });
        outers.push((l, lone_base + i));
    }

    // Each component's outline goes into the smallest face of another
    // component that holds it.
    for (outline, c) in outers {
        let sample = outline.outline[0];
        let mut best: Option<usize> = None;
        for (i, f) in bounded.iter().enumerate() {
            if f.comp == c || f.outer.area <= outline.area || !f.outer.contains(sample) {
                continue;
            }
            if best.is_none_or(|b| f.outer.area < bounded[b].outer.area) {
                best = Some(i);
            }
        }
        if let Some(b) = best {
            bounded[b].holes.push(outline.reversed());
        }
    }

    let mut regions: Vec<Region> = bounded
        .into_iter()
        .map(|f| {
            let area = f.outer.area + f.holes.iter().map(|h| h.area).sum::<f64>();
            let label = label_point(&f.outer, &f.holes);
            Region {
                outer: f.outer,
                holes: f.holes,
                area,
                label,
            }
        })
        .collect();
    regions.sort_by(|a, b| b.area.total_cmp(&a.area));
    regions
}

/// The middle of the widest run across the region's middle row.
fn label_point(outer: &Loop, holes: &[Loop]) -> [f64; 2] {
    let (mut y0, mut y1) = (f64::INFINITY, f64::NEG_INFINITY);
    for p in &outer.outline {
        y0 = y0.min(p[1]);
        y1 = y1.max(p[1]);
    }
    let mut best = outer.outline[0];
    let mut best_w = -1.0;
    for frac in [0.5, 0.37, 0.63, 0.25, 0.75] {
        let y = y0 + (y1 - y0) * frac + (y1 - y0) * 1.234e-6;
        let mut xs: Vec<f64> = Vec::new();
        for poly in std::iter::once(&outer.outline).chain(holes.iter().map(|h| &h.outline)) {
            let n = poly.len();
            for i in 0..n {
                let (a, b) = (poly[i], poly[(i + 1) % n]);
                if (a[1] > y) != (b[1] > y) {
                    xs.push(a[0] + (y - a[1]) / (b[1] - a[1]) * (b[0] - a[0]));
                }
            }
        }
        xs.sort_by(f64::total_cmp);
        for pair in xs.chunks(2) {
            if let [a, b] = pair {
                if b - a > best_w {
                    best_w = b - a;
                    best = [(a + b) / 2.0, y];
                }
            }
        }
        if best_w > 0.0 {
            break;
        }
    }
    best
}

/// The sketch's non-construction curves as one connected chain, for a sweep
/// path: ordered and oriented end to start. `None` when they branch or
/// don't connect.
pub fn find_chain(sketch: &Sketch) -> Option<Vec<Segment>> {
    if sketch.validate().is_err() {
        return None;
    }
    let mut segs: Vec<Segment> = sketch
        .entities
        .iter()
        .filter(|e| !e.construction())
        .filter_map(|e| entity_segment(sketch, e))
        .collect();
    if segs.is_empty() {
        return None;
    }
    if segs.len() == 1 {
        return Some(segs);
    }
    if segs.iter().any(|s| matches!(s, Segment::Circle { .. })) {
        return None;
    }
    let eps = 1e-6
        * segs
            .iter()
            .flat_map(|s| s.start_point().into_iter().chain(s.end_point()))
            .fold(1.0f64, |m, v| m.max(v.abs()));
    let near = |a: [f64; 2], b: [f64; 2]| (a[0] - b[0]).hypot(a[1] - b[1]) <= eps;
    // Start from an end that only one segment touches, if any (open chain).
    let touches = |p: [f64; 2], segs: &[Segment]| {
        segs.iter()
            .filter(|s| near(s.start_point(), p) || near(s.end_point(), p))
            .count()
    };
    let start = segs
        .iter()
        .position(|s| touches(s.start_point(), &segs) == 1)
        .map(|i| (i, false))
        .or_else(|| {
            segs.iter()
                .position(|s| touches(s.end_point(), &segs) == 1)
                .map(|i| (i, true))
        })
        .unwrap_or((0, false));
    let mut chain = Vec::with_capacity(segs.len());
    let first = segs.remove(start.0);
    chain.push(if start.1 { first.reversed() } else { first });
    while !segs.is_empty() {
        let end = chain.last().map(Segment::end_point)?;
        if let Some(i) = segs.iter().position(|s| near(s.start_point(), end)) {
            chain.push(segs.remove(i));
        } else {
            let i = segs.iter().position(|s| near(s.end_point(), end))?;
            chain.push(segs.remove(i).reversed());
        }
    }
    Some(chain)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sketch::Constraint;

    fn close(a: f64, b: f64) -> bool {
        (a - b).abs() < 1e-6 * b.abs().max(1.0)
    }

    #[test]
    fn rectangle_with_hole() {
        let mut s = Sketch::new();
        s.add_rectangle(0.0, 0.0, 40.0, 20.0);
        let c = s.add_point(10.0, 10.0);
        s.add_circle(c, 4.0);
        let r = find_regions(&s);
        assert_eq!(r.len(), 2);
        assert!(close(r[0].area, 800.0 - PI * 16.0), "{}", r[0].area);
        assert_eq!(r[0].holes.len(), 1);
        assert!(r[0].holes[0].area < 0.0);
        assert!(close(r[1].area, PI * 16.0));
        assert!(r[0].contains(r[0].label) && !r[1].contains(r[0].label));
        assert!(r[0].contains([30.0, 10.0]) && !r[0].contains([10.0, 10.0]));
    }

    #[test]
    fn splines_close_regions_and_split_where_lines_cross() {
        // A closed spline through the four corners of a 20 mm diamond: a
        // rounded shape between the diamond (200 mm²) and its circle.
        let mut s = Sketch::new();
        let fit: Vec<usize> = [(10.0, 0.0), (0.0, 10.0), (-10.0, 0.0), (0.0, -10.0)]
            .iter()
            .map(|&(x, y)| s.add_point(x, y))
            .collect();
        s.entities.push(Entity::Spline {
            fit: fit.clone(),
            closed: true,
            construction: false,
        });
        let r = find_regions(&s);
        assert_eq!(r.len(), 1);
        assert!(r[0].area > 200.0 && r[0].area < PI * 100.0 + 1.0, "{}", r[0].area);
        assert!(r[0].contains([0.0, 0.0]) && !r[0].contains([9.0, 9.0]));
        // A line across the middle splits it into two halves.
        let a = s.add_point(-20.0, 0.5);
        let b = s.add_point(20.0, 0.5);
        s.entities.push(Entity::Line {
            a,
            b,
            construction: false,
        });
        let r2 = find_regions(&s);
        assert_eq!(r2.len(), 2, "{r2:?}");
        assert!(close(r2[0].area + r2[1].area, r[0].area));
        assert!(r2
            .iter()
            .all(|g| g.outer.segments.iter().any(|x| matches!(x, Segment::Spline { .. }))));
        // An open spline closed by a line makes a region too.
        let mut o = Sketch::new();
        let p: Vec<usize> = [(0.0, 0.0), (10.0, 8.0), (20.0, 0.0)]
            .iter()
            .map(|&(x, y)| o.add_point(x, y))
            .collect();
        o.entities.push(Entity::Spline {
            fit: p.clone(),
            closed: false,
            construction: false,
        });
        o.add_line(p[2], p[0]);
        let r3 = find_regions(&o);
        assert_eq!(r3.len(), 1);
        assert!(r3[0].area > 80.0 && r3[0].area < 200.0, "{}", r3[0].area);
        assert!(find_chain(&o).is_some());
    }

    #[test]
    fn overlapping_shapes_split_into_pieces() {
        let mut s = Sketch::new();
        s.add_rectangle(0.0, 0.0, 20.0, 20.0);
        s.add_rectangle(10.0, 10.0, 30.0, 30.0);
        let r = find_regions(&s);
        assert_eq!(r.len(), 3, "{:?}", r.iter().map(|x| x.area).collect::<Vec<_>>());
        let mut areas: Vec<f64> = r.iter().map(|x| x.area).collect();
        areas.sort_by(f64::total_cmp);
        assert!(close(areas[0], 100.0) && close(areas[1], 300.0) && close(areas[2], 300.0));
    }

    #[test]
    fn circle_crossing_a_line_and_a_slot() {
        let mut s = Sketch::new();
        let c = s.add_point(0.0, 0.0);
        s.add_circle(c, 10.0);
        let a = s.add_point(-20.0, 0.0);
        let b = s.add_point(20.0, 0.0);
        s.add_line(a, b);
        let r = find_regions(&s);
        assert_eq!(r.len(), 2);
        assert!(close(r[0].area, 50.0 * PI) && close(r[1].area, 50.0 * PI));

        // Slot: lines and arcs sharing points.
        let mut s = Sketch::new();
        let c1 = s.add_point(0.0, 0.0);
        let c2 = s.add_point(30.0, 0.0);
        let p = [
            s.add_point(0.0, -5.0),
            s.add_point(30.0, -5.0),
            s.add_point(30.0, 5.0),
            s.add_point(0.0, 5.0),
        ];
        s.add_line(p[0], p[1]);
        s.add_arc(c2, p[1], p[2]);
        s.add_line(p[2], p[3]);
        s.add_arc(c1, p[3], p[0]);
        let r = find_regions(&s);
        assert_eq!(r.len(), 1);
        assert!(close(r[0].area, 300.0 + 25.0 * PI), "{}", r[0].area);
        assert_eq!(r[0].outer.segments.len(), 4);
    }

    #[test]
    fn construction_dangling_and_nesting() {
        let mut s = Sketch::new();
        let l = s.add_rectangle(0.0, 0.0, 100.0, 100.0);
        if let Entity::Line { construction, .. } = &mut s.entities[l[0]] {
            *construction = true;
        }
        assert!(find_regions(&s).is_empty());
        if let Entity::Line { construction, .. } = &mut s.entities[l[0]] {
            *construction = false;
        }
        // A dangling line inside does nothing; nested squares make a ring.
        let a = s.add_point(5.0, 5.0);
        let b = s.add_point(15.0, 5.0);
        s.add_line(a, b);
        s.add_rectangle(20.0, 20.0, 80.0, 80.0);
        let c = s.add_point(50.0, 50.0);
        s.add_circle(c, 10.0);
        s.constrain(Constraint::Coincident { p: 1, q: 0 });
        let r = find_regions(&s);
        assert_eq!(r.len(), 3);
        assert!(close(r[0].area, 10000.0 - 3600.0));
        assert!(close(r[1].area, 3600.0 - 100.0 * PI));
        assert!(close(r[2].area, 100.0 * PI));
    }

    #[test]
    fn chains_for_sweeps() {
        let mut s = Sketch::new();
        let a = s.add_point(0.0, 0.0);
        let b = s.add_point(0.0, 50.0);
        let c = s.add_point(20.0, 50.0);
        let ctr = s.add_point(20.0, 70.0);
        let d = s.add_point(40.0, 70.0);
        s.add_line(b, c); // drawn out of order
        s.add_line(a, b);
        s.add_arc(ctr, c, d);
        let chain = find_chain(&s).unwrap();
        assert_eq!(chain.len(), 3);
        for w in chain.windows(2) {
            let (e, st) = (w[0].end_point(), w[1].start_point());
            assert!((e[0] - st[0]).hypot(e[1] - st[1]) < 1e-9);
        }
        let x = s.add_point(100.0, 100.0);
        let y = s.add_point(120.0, 100.0);
        s.add_line(x, y);
        assert!(find_chain(&s).is_none());
    }

    /// Four lines drawn by hand, the last corner `gap` mm short of the first.
    fn nearly_closed(gap: f64) -> Sketch {
        let mut s = Sketch::new();
        let a = s.add_point(0.0, 0.0);
        let b = s.add_point(30.0, 0.0);
        let c = s.add_point(30.0, 20.0);
        let d = s.add_point(0.0, 20.0);
        let e = s.add_point(0.0, gap);
        s.add_line(a, b);
        s.add_line(b, c);
        s.add_line(c, d);
        s.add_line(d, e);
        s
    }

    #[test]
    fn a_shape_closed_by_eye_makes_a_region() {
        // Points dropped on top of each other by touch land a hair apart.
        let r = find_regions(&nearly_closed(1e-7));
        assert_eq!(r.len(), 1, "closed within a ten-thousandth of a millimetre");
        assert!(close(r[0].area, 600.0), "{}", r[0].area);
    }

    #[test]
    fn a_shape_with_a_visible_gap_makes_no_region() {
        assert!(
            find_regions(&nearly_closed(0.5)).is_empty(),
            "a half-millimetre gap is open"
        );
    }

    #[test]
    fn many_overlapping_circles_still_finish() {
        let mut s = Sketch::new();
        for i in 0..40 {
            let c = s.add_point(f64::from(i) * 3.0, 0.0);
            s.add_circle(c, 5.0);
        }
        let started = std::time::Instant::now();
        let r = find_regions(&s);
        assert!(!r.is_empty());
        assert!(started.elapsed().as_millis() < 2000, "took {:?}", started.elapsed());
    }
}
