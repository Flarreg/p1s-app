//! A streaming G-code reader that keeps only what the preview draws: the
//! extruding moves, as polylines tagged with their feature, filament and
//! layer.

use std::io::BufRead;

use crate::feature::Feature;

/// Arcs are cut into steps no longer than this, and no wider than
/// `ARC_MAX_STEP_RAD`.
const ARC_STEP_MM: f32 = 0.4;
const ARC_MAX_STEP_RAD: f32 = 12.0 * std::f32::consts::PI / 180.0;
/// Paths are simplified this much while reading: well under a line width,
/// so nothing visible changes, but arcs written as many short moves shrink.
pub(crate) const READ_TOLERANCE_MM: f32 = 0.015;
/// Most points kept while reading (about 360 MB). Real prints stay far
/// below this after simplifying; a forged file of full-circle arcs could
/// otherwise turn a few hundred megabytes of text into tens of gigabytes.
pub(crate) const MAX_POINTS: usize = 30_000_000;
/// Coordinates further out than this (a kilometre) are ignored.
const MAX_COORD_MM: f32 = 1.0e6;

#[derive(Debug, Clone, Copy)]
pub(crate) struct Path {
    pub start: u32,
    pub len: u32,
    pub feature: Feature,
    pub tool: u8,
    pub layer: u32,
    /// Feed rate of every move in the path, mm/s. A change of speed starts
    /// a new path, so the speed view can colour each one.
    pub speed: f32,
    /// Estimated seconds spent drawing the path, before scaling.
    pub seconds: f32,
    /// Filament pushed while drawing it, in millimetres.
    pub extruded: f32,
}

/// Everything read from one G-code file.
#[derive(Debug, Default)]
pub(crate) struct Parsed {
    pub points: Vec<[f32; 3]>,
    pub paths: Vec<Path>,
    /// Z of each layer, by layer number from 0.
    pub layer_z: Vec<f32>,
    /// Estimated seconds from the start when each layer ends, from move
    /// lengths and feed rates (no acceleration, so it runs short; callers
    /// scale it to the slicer's total when they have one).
    pub layer_end_s: Vec<f64>,
    pub total_s: f64,
    pub moves: u64,
    /// Net filament pushed: retractions count against it.
    pub filament_mm: f64,
}

struct Reader {
    out: Parsed,
    absolute: bool,
    absolute_e: bool,
    pos: [f32; 3],
    e: f32,
    feed_mm_s: f32,
    feature: Feature,
    tool: u8,
    /// A layer marker was seen and the next extrusion starts a new layer.
    layer_pending: bool,
    /// Whether the file marks its layers with comments. Until the first
    /// marker, layers come from rises in Z.
    has_markers: bool,
    layer: Option<u32>,
    /// The path being read, simplified when it ends.
    current: Vec<[f32; 3]>,
    current_key: Option<(Feature, u8, u32, u32)>,
    current_seconds: f64,
    current_e: f64,
    scratch: Vec<[f32; 3]>,
}

pub(crate) fn read<R: BufRead>(mut input: R) -> std::io::Result<Parsed> {
    let mut r = Reader {
        out: Parsed::default(),
        absolute: true,
        absolute_e: true,
        pos: [0.0; 3],
        e: 0.0,
        feed_mm_s: 50.0,
        feature: Feature::Other,
        tool: 0,
        layer_pending: false,
        has_markers: false,
        layer: None,
        current: Vec::with_capacity(4096),
        current_key: None,
        current_seconds: 0.0,
        current_e: 0.0,
        scratch: Vec::with_capacity(4096),
    };
    let mut line = Vec::with_capacity(256);
    loop {
        line.clear();
        if input.read_until(b'\n', &mut line)? == 0 {
            break;
        }
        r.line(&line);
        if r.out.points.len() + r.current.len() > MAX_POINTS {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidData,
                "the G-code has too many moves to preview on the iPad",
            ));
        }
    }
    r.end_path();
    if let Some(l) = r.layer {
        r.out.layer_end_s[l as usize] = r.out.total_s;
    }
    Ok(r.out)
}

impl Reader {
    fn line(&mut self, raw: &[u8]) {
        let (code, comment) = match raw.iter().position(|&b| b == b';') {
            Some(i) => (&raw[..i], Some(&raw[i + 1..])),
            None => (raw, None),
        };
        if let Some(c) = comment {
            if code.iter().all(u8::is_ascii_whitespace) {
                self.comment(c);
            }
        }
        let code = trim(code);
        if code.is_empty() {
            return;
        }
        let mut words = Words(code);
        let Some(cmd) = words.next() else { return };
        let letter = cmd[0].to_ascii_uppercase();
        let num = parse_u32(&cmd[1..]);
        match (letter, num) {
            (b'G', Some(0 | 1)) => self.linear(words),
            (b'G', Some(2)) => self.arc(words, true),
            (b'G', Some(3)) => self.arc(words, false),
            (b'G', Some(28)) => {
                self.end_path();
                self.pos = [0.0; 3];
            }
            (b'G', Some(90)) => self.absolute = true,
            (b'G', Some(91)) => self.absolute = false,
            (b'G', Some(92)) => {
                for w in words {
                    let v = parse_f32(&w[1..]);
                    match (w[0].to_ascii_uppercase(), v) {
                        (b'E', Some(v)) => self.e = v,
                        (b'X', Some(v)) => self.pos[0] = v,
                        (b'Y', Some(v)) => self.pos[1] = v,
                        (b'Z', Some(v)) => self.pos[2] = v,
                        _ => {}
                    }
                }
            }
            (b'M', Some(82)) => self.absolute_e = true,
            (b'M', Some(83)) => self.absolute_e = false,
            // Filament changes. Bambu also uses T255 and T1000 in its start
            // G-code for other things; real slots are 0 to 15.
            (b'T', Some(t)) if t < 16 && self.tool != t as u8 => {
                self.end_path();
                self.tool = t as u8;
            }
            _ => {}
        }
    }

    fn comment(&mut self, c: &[u8]) {
        let c = trim(c);
        let text = std::str::from_utf8(c).unwrap_or("");
        // `get`, not slicing: a comment with a multi-byte letter where the
        // prefix ends (";TYPE€") would panic on `text[..p.len()]`.
        let upper_starts = |p: &str| text.get(..p.len()).is_some_and(|h| h.eq_ignore_ascii_case(p));
        if upper_starts("FEATURE:") {
            self.feature = Feature::from_comment(&text[8..]);
        } else if upper_starts("TYPE:") {
            self.feature = Feature::from_comment(&text[5..]);
        } else if text.eq_ignore_ascii_case("CHANGE_LAYER")
            || text.eq_ignore_ascii_case("LAYER_CHANGE")
            || upper_starts("LAYER:")
        {
            if !self.has_markers {
                // Everything before the first marker is the printer's start
                // routine (purge lines, nozzle wipes): leave it out.
                self.has_markers = true;
                self.current.clear();
                self.current_key = None;
                self.out.points.clear();
                self.out.paths.clear();
                self.out.layer_z.clear();
                self.out.layer_end_s.clear();
                self.layer = None;
            }
            self.layer_pending = true;
        }
    }

    fn words<'a>(&self, words: impl Iterator<Item = &'a [u8]>) -> Move {
        let mut m = Move::default();
        for w in words {
            let Some(v) = parse_f32(&w[1..]) else { continue };
            match w[0].to_ascii_uppercase() {
                b'X' => m.x = Some(v),
                b'Y' => m.y = Some(v),
                b'Z' => m.z = Some(v),
                b'E' => m.e = Some(v),
                b'F' => m.f = Some(v),
                b'I' => m.i = v,
                b'J' => m.j = v,
                _ => {}
            }
        }
        m
    }

    /// Where a move ends, and how much filament it pushes.
    fn target(&mut self, m: &Move) -> ([f32; 3], f32) {
        let mut to = self.pos;
        for (axis, v) in [m.x, m.y, m.z].into_iter().enumerate() {
            if let Some(v) = v {
                to[axis] = if self.absolute { v } else { self.pos[axis] + v };
            }
        }
        let de = match m.e {
            Some(v) if self.absolute_e => {
                let d = v - self.e;
                self.e = v;
                d
            }
            Some(v) => v,
            None => 0.0,
        };
        if let Some(f) = m.f {
            if f > 0.0 {
                self.feed_mm_s = f / 60.0;
            }
        }
        // Relative moves can add up past what an f32 holds, and squared
        // distances overflow long before that; a position a kilometre out
        // isn't on any printer, so ignore the move rather than let infinity
        // poison the bounds, times and drawing after it.
        if !to.iter().all(|c| c.abs() <= MAX_COORD_MM) {
            to = self.pos;
        }
        (to, de)
    }

    fn linear<'a>(&mut self, words: impl Iterator<Item = &'a [u8]>) {
        let m = self.words(words);
        let (to, de) = self.target(&m);
        self.out.moves += 1;
        self.step(to, de > 1e-5);
        // Net, so a retraction and the push back after it cancel out.
        self.out.filament_mm += de as f64;
        if de > 0.0 {
            self.add_extrusion(de);
        }
    }

    /// Count filament against the path being drawn, if any.
    fn add_extrusion(&mut self, de: f32) {
        if self.current_key.is_some() {
            self.current_e += de as f64;
        }
    }

    fn arc<'a>(&mut self, words: impl Iterator<Item = &'a [u8]>, clockwise: bool) {
        let m = self.words(words);
        let from = self.pos;
        let (to, de) = self.target(&m);
        self.out.moves += 1;
        let extruding = de > 1e-5;
        self.out.filament_mm += de as f64;
        let c = [from[0] + m.i, from[1] + m.j];
        let r = ((from[0] - c[0]).powi(2) + (from[1] - c[1]).powi(2)).sqrt();
        if r.is_nan() || r <= 1e-4 || r > MAX_COORD_MM {
            self.step(to, extruding);
            if de > 0.0 {
                self.add_extrusion(de);
            }
            return;
        }
        let a0 = (from[1] - c[1]).atan2(from[0] - c[0]);
        let a1 = (to[1] - c[1]).atan2(to[0] - c[0]);
        let tau = std::f32::consts::TAU;
        let mut sweep = a1 - a0;
        if clockwise {
            if sweep >= -1e-6 {
                sweep -= tau;
            }
        } else if sweep <= 1e-6 {
            sweep += tau;
        }
        let n = ((sweep.abs() * r / ARC_STEP_MM)
            .max(sweep.abs() / ARC_MAX_STEP_RAD)
            .ceil() as usize)
            .clamp(1, 720);
        for k in 1..=n {
            let t = k as f32 / n as f32;
            let p = if k == n {
                to
            } else {
                let a = a0 + sweep * t;
                [c[0] + r * a.cos(), c[1] + r * a.sin(), from[2] + (to[2] - from[2]) * t]
            };
            self.step(p, extruding);
        }
        if de > 0.0 {
            self.add_extrusion(de);
        }
    }

    /// Move the nozzle to `to`, drawing if it extrudes.
    fn step(&mut self, to: [f32; 3], extruding: bool) {
        let from = self.pos;
        let dist = dist(from, to);
        self.pos = to;
        if dist <= 0.0 {
            return;
        }
        let seconds = (dist / self.feed_mm_s.max(1.0)) as f64;
        self.out.total_s += seconds;
        if let Some(l) = self.layer {
            self.out.layer_end_s[l as usize] = self.out.total_s;
        }
        let xy2 = (to[0] - from[0]).powi(2) + (to[1] - from[1]).powi(2);
        if !extruding || xy2 < 1e-8 {
            // Travel, wipes (moves with a retraction) and Z hops break the path.
            self.end_path();
            return;
        }
        self.enter_layer(to[2]);
        // Speeds are kept to a tenth of a mm/s, so tiny rounding in the
        // file doesn't split paths.
        let speed_key = (self.feed_mm_s * 10.0).round() as u32;
        let key = (self.feature, self.tool, self.layer.unwrap_or(0), speed_key);
        if self.current_key != Some(key) {
            self.end_path();
            self.current_key = Some(key);
            self.current.push(from);
        }
        self.current.push(to);
        self.current_seconds += seconds;
    }

    fn enter_layer(&mut self, z: f32) {
        let new = match self.layer {
            None => true,
            Some(l) => self.layer_pending || (!self.has_markers && z > self.out.layer_z[l as usize] + 0.01),
        };
        if new {
            self.end_path();
            let l = self.layer.map_or(0, |l| l + 1);
            self.layer = Some(l);
            self.out.layer_z.push(z);
            self.out.layer_end_s.push(self.out.total_s);
            self.layer_pending = false;
        }
    }

    fn end_path(&mut self) {
        let seconds = std::mem::take(&mut self.current_seconds) as f32;
        let extruded = std::mem::take(&mut self.current_e) as f32;
        let Some((feature, tool, layer, speed_key)) = self.current_key.take() else {
            self.current.clear();
            return;
        };
        if self.current.len() >= 2 {
            self.scratch.clear();
            simplify_into(&self.current, READ_TOLERANCE_MM, &mut self.scratch);
            let start = self.out.points.len() as u32;
            self.out.points.extend_from_slice(&self.scratch);
            self.out.paths.push(Path {
                start,
                len: self.scratch.len() as u32,
                feature,
                tool,
                layer,
                speed: speed_key as f32 / 10.0,
                seconds,
                extruded,
            });
        }
        self.current.clear();
    }
}

#[derive(Default)]
struct Move {
    x: Option<f32>,
    y: Option<f32>,
    z: Option<f32>,
    e: Option<f32>,
    f: Option<f32>,
    i: f32,
    j: f32,
}

/// The whitespace-separated words of a line: the same words as splitting
/// and dropping empty pieces, in one pass with no closures.
struct Words<'a>(&'a [u8]);

impl<'a> Iterator for Words<'a> {
    type Item = &'a [u8];
    #[inline]
    fn next(&mut self) -> Option<&'a [u8]> {
        let b = self.0;
        let mut i = 0;
        while i < b.len() && b[i].is_ascii_whitespace() {
            i += 1;
        }
        if i == b.len() {
            self.0 = &[];
            return None;
        }
        let start = i;
        while i < b.len() && !b[i].is_ascii_whitespace() {
            i += 1;
        }
        self.0 = &b[i..];
        Some(&b[start..i])
    }
}

fn trim(b: &[u8]) -> &[u8] {
    let start = b.iter().position(|c| !c.is_ascii_whitespace()).unwrap_or(b.len());
    let end = b
        .iter()
        .rposition(|c| !c.is_ascii_whitespace())
        .map_or(start, |e| e + 1);
    &b[start..end]
}

fn parse_u32(b: &[u8]) -> Option<u32> {
    if b.is_empty() || b.len() > 9 {
        return None;
    }
    let mut v = 0u32;
    for &c in b {
        if !c.is_ascii_digit() {
            return None;
        }
        v = v * 10 + (c - b'0') as u32;
    }
    Some(v)
}

/// Powers of ten a decimal's digits are divided by, all exact in `f64`.
const POW10: [f64; 9] = [1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8];

/// A G-code number. Nearly every one is a short plain decimal ("-12.345"),
/// which is read here straight from the digits: about four times quicker
/// than the standard parser, which first checks the bytes are UTF-8.
/// Anything else (exponents, long numbers, odd text) goes to the standard
/// parser, so the results are the same.
fn parse_f32(b: &[u8]) -> Option<f32> {
    let (neg, digits) = match b.first() {
        Some(b'-') => (true, &b[1..]),
        Some(b'+') => (false, &b[1..]),
        _ => (false, b),
    };
    // Up to 15 digits fit an f64 mantissa exactly.
    if !digits.is_empty() && digits.len() <= 16 {
        let mut mantissa = 0u64;
        let mut frac_digits = None;
        let mut count = 0;
        let mut plain = true;
        for (i, &c) in digits.iter().enumerate() {
            match c {
                b'0'..=b'9' => {
                    mantissa = mantissa * 10 + (c - b'0') as u64;
                    count += 1;
                }
                b'.' if frac_digits.is_none() => frac_digits = Some(digits.len() - i - 1),
                _ => {
                    plain = false;
                    break;
                }
            }
        }
        let places = frac_digits.unwrap_or(0);
        if plain && count > 0 && count <= 15 && places <= 8 {
            // An exact integer over an exact power of ten, rounded once to
            // f64 and once to f32. With at most 8 decimal places the value
            // is either exactly halfway between two f32s (and the f64 holds
            // it exactly) or further from halfway than an f64 rounding step,
            // so rounding twice gives what `str::parse` gives.
            let v = mantissa as f64 / POW10[places];
            let v = (if neg { -v } else { v }) as f32;
            return Some(v);
        }
    }
    std::str::from_utf8(b)
        .ok()?
        .parse()
        .ok()
        .filter(|v: &f32| v.is_finite())
}

fn dist(a: [f32; 3], b: [f32; 3]) -> f32 {
    ((a[0] - b[0]).powi(2) + (a[1] - b[1]).powi(2) + (a[2] - b[2]).powi(2)).sqrt()
}

/// Squared distance from `p` to the segment `a`-`b`.
#[cfg(test)]
fn seg_dist2(p: [f32; 3], a: [f32; 3], b: [f32; 3]) -> f32 {
    let ab = [b[0] - a[0], b[1] - a[1], b[2] - a[2]];
    let ap = [p[0] - a[0], p[1] - a[1], p[2] - a[2]];
    let len2 = ab[0] * ab[0] + ab[1] * ab[1] + ab[2] * ab[2];
    let t = if len2 > 0.0 {
        ((ap[0] * ab[0] + ap[1] * ab[1] + ap[2] * ab[2]) / len2).clamp(0.0, 1.0)
    } else {
        0.0
    };
    let d = [ap[0] - ab[0] * t, ap[1] - ab[1] * t, ap[2] - ab[2] * t];
    d[0] * d[0] + d[1] * d[1] + d[2] * d[2]
}

/// Whether every point is within `sqrt(tol2)` of the segment `a`-`b`: the
/// distance test of `seg_dist2`, with the segment's direction and length
/// worked out once rather than for every point, and a multiply by 1/len²
/// in place of a divide.
fn within(pts: &[[f32; 3]], a: [f32; 3], b: [f32; 3], tol2: f32) -> bool {
    let ab = [b[0] - a[0], b[1] - a[1], b[2] - a[2]];
    let len2 = ab[0] * ab[0] + ab[1] * ab[1] + ab[2] * ab[2];
    let inv = if len2 > 0.0 { 1.0 / len2 } else { 0.0 };
    pts.iter().all(|p| {
        let ap = [p[0] - a[0], p[1] - a[1], p[2] - a[2]];
        let t = ((ap[0] * ab[0] + ap[1] * ab[1] + ap[2] * ab[2]) * inv).clamp(0.0, 1.0);
        let d = [ap[0] - ab[0] * t, ap[1] - ab[1] * t, ap[2] - ab[2] * t];
        d[0] * d[0] + d[1] * d[1] + d[2] * d[2] <= tol2
    })
}

/// Drop points that lie within `tol` of the line that replaces them. Each
/// kept stretch is checked against every point it replaces (at most 32), so
/// a gentle curve can't drift into a chord.
pub(crate) fn simplify_into(pts: &[[f32; 3]], tol: f32, out: &mut Vec<[f32; 3]>) {
    if pts.len() <= 2 || tol <= 0.0 {
        out.extend_from_slice(pts);
        return;
    }
    let tol2 = tol * tol;
    out.push(pts[0]);
    let mut anchor = 0;
    let mut j = 2;
    while j < pts.len() {
        let ok = j - anchor <= 33 && within(&pts[anchor + 1..j], pts[anchor], pts[j], tol2);
        if ok {
            j += 1;
        } else {
            anchor = j - 1;
            out.push(pts[anchor]);
            j = anchor + 2;
        }
    }
    out.push(pts[pts.len() - 1]);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn comments_with_multibyte_letters_dont_panic() {
        let g = "G1 X0 Y0\n;TYPE\u{20ac}\n;FEATURE\u{e9}x\n;LAY\u{20ac}\nG1 X10 Y0 E1\n";
        read(g.as_bytes()).unwrap();
    }

    #[test]
    fn relative_moves_that_overflow_stay_finite() {
        let g = "G91\nG1 X3e38 E1\nG1 X3e38 E1\nG1 X3e38 E1\n";
        let p = read(g.as_bytes()).unwrap();
        assert!(p.points.iter().flatten().all(|c| c.is_finite()));
        assert!(p.total_s.is_finite());
    }

    #[test]
    fn too_many_points_is_an_error_not_gigabytes() {
        // Full circles, each cut into hundreds of points.
        struct Circles(usize);
        impl std::io::Read for Circles {
            fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
                const LINE: &[u8] = b"G2 X0 Y0 I500 J0 E1\n";
                let mut n = 0;
                while self.0 > 0 && n + LINE.len() <= buf.len() {
                    buf[n..n + LINE.len()].copy_from_slice(LINE);
                    n += LINE.len();
                    self.0 -= 1;
                }
                Ok(n)
            }
        }
        let input = std::io::Read::chain(&b"M83\n"[..], Circles(200_000));
        let input = std::io::BufReader::new(input);
        assert!(read(input).is_err());
    }

    #[test]
    fn fast_number_parse_matches_the_standard_parser() {
        let mut seed = 0x9E37_79B9_7F4A_7C15u64;
        let mut next = || {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            seed
        };
        let alphabet = b"0123456789.-+e";
        for _ in 0..400_000 {
            let r = next();
            let len = 1 + (r % 14) as usize;
            let text: Vec<u8> = (0..len)
                .map(|k| {
                    let r = next() >> (k % 8);
                    // Mostly digits, with a dot or sign now and then.
                    if r % 7 == 0 {
                        alphabet[10 + (r / 7 % 4) as usize]
                    } else {
                        alphabet[(r / 7 % 10) as usize]
                    }
                })
                .collect();
            let want = std::str::from_utf8(&text)
                .ok()
                .and_then(|t| t.parse::<f32>().ok())
                .filter(|v| v.is_finite());
            let got = parse_f32(&text);
            assert_eq!(
                got.map(f32::to_bits),
                want.map(f32::to_bits),
                "{}",
                String::from_utf8_lossy(&text)
            );
        }
        for t in [
            "16777217",
            "0.1",
            "-0",
            "5.",
            ".5",
            "-.5",
            "+3.25",
            "123.456789",
            "0.00000001",
            "99999999.5",
        ] {
            assert_eq!(
                parse_f32(t.as_bytes()).map(f32::to_bits),
                t.parse::<f32>().ok().map(f32::to_bits),
                "{t}"
            );
        }
    }

    #[test]
    fn simplify_keeps_corners_and_drops_straight_runs() {
        let pts: Vec<[f32; 3]> = (0..=10)
            .map(|i| [i as f32, 0.0, 0.2])
            .chain((1..=10).map(|i| [10.0, i as f32, 0.2]))
            .collect();
        let mut out = Vec::new();
        simplify_into(&pts, 0.01, &mut out);
        assert_eq!(out, vec![[0.0, 0.0, 0.2], [10.0, 0.0, 0.2], [10.0, 10.0, 0.2]]);
    }

    #[test]
    fn simplify_keeps_a_circle_round() {
        let n = 400;
        let pts: Vec<[f32; 3]> = (0..=n)
            .map(|i| {
                let a = i as f32 / n as f32 * std::f32::consts::TAU;
                [10.0 * a.cos(), 10.0 * a.sin(), 0.2]
            })
            .collect();
        let mut out = Vec::new();
        simplify_into(&pts, 0.05, &mut out);
        assert!(out.len() < pts.len() / 3, "{}", out.len());
        // Every original point stays within the tolerance of the result.
        for p in &pts {
            let d = out
                .windows(2)
                .map(|w| seg_dist2(*p, w[0], w[1]))
                .fold(f32::MAX, f32::min);
            assert!(d.sqrt() <= 0.0501, "{d}");
        }
    }
}
