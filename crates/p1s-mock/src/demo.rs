//! Sample prints for the demo printer, and reading a job's length back.
//!
//! The samples are real sliced 3MF files as far as the app is concerned: a
//! `slice_info.config` with time, weight and filaments, a mesh for the 3D
//! preview, a plate picture, and G-code with walls, infill and top and
//! bottom surfaces for the layer view. The G-code is generated here, so it
//! is simple (no bridging, seams or travel optimisation), but every move in
//! it is one a printer could make.

use std::io::{Cursor, Read, Write};

/// One sample print.
pub struct Sample {
    pub file_name: String,
    pub title: String,
    pub bytes: Vec<u8>,
}

/// What the simulation needs to know about a job.
#[derive(Debug, Clone, PartialEq)]
pub struct JobInfo {
    pub seconds: f64,
    pub layers: u32,
    pub nozzle: Option<f32>,
    pub bed: Option<f32>,
}

impl Default for JobInfo {
    fn default() -> Self {
        Self {
            seconds: 1800.0,
            layers: 120,
            nozzle: None,
            bed: None,
        }
    }
}

/// Read the print time, layer count and temperatures of `plate_path`
/// (`Metadata/plate_N.gcode`) from a sliced 3MF, or a plain G-code file.
pub fn job_info(file: &[u8], plate_path: &str) -> JobInfo {
    let mut info = JobInfo::default();
    let plate_index: u32 = plate_path
        .trim_start_matches("Metadata/plate_")
        .trim_end_matches(".gcode")
        .parse()
        .unwrap_or(1);
    let gcode = match zip::ZipArchive::new(Cursor::new(file)) {
        Ok(mut zip) => {
            if let Ok(project) = threemf::Project::from_bytes(file) {
                if let Some(s) = project.plate(plate_index).and_then(|p| p.print_seconds) {
                    info.seconds = f64::from(s.max(60));
                }
            }
            let mut head = Vec::new();
            if let Ok(entry) = zip.by_name(plate_path) {
                let _ = entry.take(4 << 20).read_to_end(&mut head);
            }
            head
        }
        Err(_) => file[..file.len().min(4 << 20)].to_vec(),
    };
    let text = String::from_utf8_lossy(&gcode);
    let mut changes = 0u32;
    for line in text.lines() {
        let line = line.trim();
        if let Some(n) = line.strip_prefix("; total layer number:") {
            if let Ok(n) = n.trim().parse::<u32>() {
                info.layers = n.max(1);
                changes = u32::MAX;
            }
        } else if line.eq_ignore_ascii_case("; CHANGE_LAYER") || line.eq_ignore_ascii_case(";LAYER_CHANGE") {
            changes = changes.saturating_add(1);
        } else if info.nozzle.is_none() && (line.starts_with("M104 ") || line.starts_with("M109 ")) {
            info.nozzle = s_value(line).filter(|&t| t > 0.0);
        } else if info.bed.is_none() && (line.starts_with("M140 ") || line.starts_with("M190 ")) {
            info.bed = s_value(line).filter(|&t| t > 0.0);
        }
    }
    if changes != u32::MAX && changes > 0 {
        info.layers = changes;
    }
    info
}

fn s_value(line: &str) -> Option<f32> {
    line.split_whitespace().find_map(|w| w.strip_prefix('S')?.parse().ok())
}

/// The demo's sample prints, generated on each call (about 50 ms).
pub fn samples() -> Vec<Sample> {
    vec![
        build(
            "Calibration cube",
            "calibration-cube.gcode.3mf",
            &Part::Cube { size: 20.0 },
            &Material::PLA_WHITE,
            &[(0.0, 0.0)],
        ),
        build(
            "Pen holder",
            "pen-holder.gcode.3mf",
            &Part::Cup {
                radius: 30.0,
                height: 60.0,
            },
            &Material::PETG_PINK,
            &[(0.0, 0.0)],
        ),
        // Four parts, so Skip Parts has something to skip.
        build(
            "Four test cubes",
            "four-test-cubes.gcode.3mf",
            &Part::Cube { size: 20.0 },
            &Material::PLA_WHITE,
            &[(-28.0, -28.0), (28.0, -28.0), (-28.0, 28.0), (28.0, 28.0)],
        ),
    ]
}

/// A sliced 3MF whose model is a sphere of about `triangles` triangles, for
/// stress-testing the 3D preview (its G-code is a small cube).
pub fn stress_sample(triangles: u32) -> Sample {
    let triangles = triangles.clamp(200, 2_000_000) as usize;
    // A UV sphere: rings × segments quads, two triangles each.
    let segments = ((triangles / 2) as f64).sqrt().ceil() as usize;
    let rings = (triangles / 2).div_ceil(segments).max(2);
    let r = 40.0f32;
    let mut v = Vec::with_capacity((rings + 1) * segments);
    for i in 0..=rings {
        let phi = std::f32::consts::PI * i as f32 / rings as f32;
        for j in 0..segments {
            let theta = std::f32::consts::TAU * j as f32 / segments as f32;
            v.push([
                r * phi.sin() * theta.cos(),
                r * phi.sin() * theta.sin(),
                r - r * phi.cos(),
            ]);
        }
    }
    let mut t = Vec::with_capacity(rings * segments * 2);
    for i in 0..rings {
        for j in 0..segments {
            let a = (i * segments + j) as u32;
            let b = (i * segments + (j + 1) % segments) as u32;
            let c = a + segments as u32;
            let d = b + segments as u32;
            t.push([a, c, b]);
            t.push([b, c, d]);
        }
    }
    let cube = build(
        "Large test model",
        "large-test-model.gcode.3mf",
        &Part::Cube { size: 10.0 },
        &Material::PLA_WHITE,
        &[(0.0, 0.0)],
    );
    // Swap the cube's model for the sphere; the rest of the file stays.
    let mut zip = zip::ZipArchive::new(Cursor::new(cube.bytes)).expect("in-memory zip");
    let mut out = zip::ZipWriter::new(Cursor::new(Vec::new()));
    let deflate = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
    for k in 0..zip.len() {
        let f = zip.by_index_raw(k).expect("in-memory zip");
        if f.name().is_ok_and(|n| n == "3D/3dmodel.model") {
            drop(f);
            out.start_file("3D/3dmodel.model", deflate).expect("in-memory zip");
            out.write_all(model_xml(&v, &t).as_bytes()).expect("in-memory zip");
        } else {
            out.raw_copy_file(f).expect("in-memory zip");
        }
    }
    Sample {
        file_name: "large-test-model.gcode.3mf".into(),
        title: "Large test model".into(),
        bytes: out.finish().expect("in-memory zip").into_inner(),
    }
}

/// A filament as the slicer describes it.
struct Material {
    kind: &'static str,
    tray_info_idx: &'static str,
    color: &'static str,
    nozzle: u32,
    bed: u32,
    /// Grams per metre of 1.75 mm filament.
    grams_per_m: f64,
}

impl Material {
    const PLA_WHITE: Self = Self {
        kind: "PLA",
        tray_info_idx: "GFA00",
        color: "#FFFFFF",
        nozzle: 220,
        bed: 55,
        grams_per_m: 2.98,
    };
    const PETG_PINK: Self = Self {
        kind: "PETG",
        tray_info_idx: "GFG02",
        color: "#F95D73",
        nozzle: 250,
        bed: 70,
        grams_per_m: 3.05,
    };
}

enum Part {
    /// A solid cube with sparse infill, standing on the plate's centre.
    Cube { size: f64 },
    /// A cylinder with a solid floor and two walls, open at the top.
    Cup { radius: f64, height: f64 },
}

const CENTER: (f64, f64) = (128.0, 128.0);
const LAYER: f64 = 0.2;
const WIDTH: f64 = 0.42;
/// Filament per mm of line: line area over the filament's cross-section.
const E_PER_MM: f64 = WIDTH * LAYER / (std::f64::consts::PI * 0.875 * 0.875);
const CUP_SEGMENTS: usize = 96;

impl Part {
    /// Half the footprint's width, for the part's box on the plate.
    fn half_width(&self) -> f64 {
        match *self {
            Part::Cube { size } => size / 2.0,
            Part::Cup { radius, .. } => radius,
        }
    }

    fn height(&self) -> f64 {
        match *self {
            Part::Cube { size } => size,
            Part::Cup { height, .. } => height,
        }
    }

    /// Wall loops at a given inset, as closed polygons.
    fn outline(&self, inset: f64) -> Vec<(f64, f64)> {
        match *self {
            Part::Cube { size } => {
                let h = size / 2.0 - inset;
                vec![(-h, -h), (h, -h), (h, h), (-h, h)]
            }
            Part::Cup { radius, .. } => (0..CUP_SEGMENTS)
                .map(|i| {
                    let a = i as f64 / CUP_SEGMENTS as f64 * std::f64::consts::TAU;
                    ((radius - inset) * a.cos(), (radius - inset) * a.sin())
                })
                .collect(),
        }
    }

    /// Half the width of the area inside the walls along a line at `y`
    /// (rotated frame), or `None` if the line misses it.
    fn span(&self, inset: f64, y: f64) -> Option<f64> {
        match *self {
            Part::Cube { size } => {
                let h = size / 2.0 - inset;
                (y.abs() < h).then_some(h)
            }
            Part::Cup { radius, .. } => {
                let r = radius - inset;
                (y.abs() < r).then(|| (r * r - y * y).sqrt())
            }
        }
    }
}

struct Writer {
    out: String,
    /// Where the nozzle is, relative to the current copy's centre.
    pos: (f64, f64),
    /// The current copy's offset from the plate's centre.
    off: (f64, f64),
    z: f64,
    extruded_mm: f64,
    seconds: f64,
}

impl Writer {
    /// Move on to another copy, keeping the nozzle where it is.
    fn set_offset(&mut self, off: (f64, f64)) {
        self.pos = (self.pos.0 + self.off.0 - off.0, self.pos.1 + self.off.1 - off.1);
        self.off = off;
    }

    fn travel(&mut self, x: f64, y: f64) {
        let d = dist(self.pos, (x, y));
        self.seconds += move_time(d, 300.0) + 0.15;
        self.out.push_str(&format!(
            "G1 X{:.3} Y{:.3} F18000\n",
            x + self.off.0 + CENTER.0,
            y + self.off.1 + CENTER.1
        ));
        self.pos = (x, y);
    }

    fn extrude(&mut self, x: f64, y: f64, speed_mm_s: f64) {
        let d = dist(self.pos, (x, y));
        let e = d * E_PER_MM;
        self.extruded_mm += e;
        self.seconds += move_time(d, speed_mm_s);
        self.out.push_str(&format!(
            "G1 X{:.3} Y{:.3} E{:.5} F{:.0}\n",
            x + self.off.0 + CENTER.0,
            y + self.off.1 + CENTER.1,
            e,
            speed_mm_s * 60.0
        ));
        self.pos = (x, y);
    }

    fn feature(&mut self, name: &str) {
        self.out.push_str("; FEATURE: ");
        self.out.push_str(name);
        self.out.push('\n');
    }

    fn loop_at(&mut self, points: &[(f64, f64)], speed: f64) {
        let Some(&first) = points.first() else { return };
        self.out.push_str("G1 E0.8 F1800\n");
        self.travel(first.0, first.1);
        for &(x, y) in points.iter().skip(1).chain(std::iter::once(&first)) {
            self.extrude(x, y, speed);
        }
        self.out.push_str("G1 E-0.8 F1800\n");
    }

    /// Straight lines filling the area inside `inset`, `spacing` apart, at
    /// `angle` degrees, alternating direction.
    fn fill(&mut self, part: &Part, inset: f64, spacing: f64, angle: f64, speed: f64) {
        let (sin, cos) = angle.to_radians().sin_cos();
        let rot = |u: f64, v: f64| (u * cos - v * sin, u * sin + v * cos);
        let reach = match *part {
            Part::Cube { size } => size * 0.75,
            Part::Cup { radius, .. } => radius,
        };
        let mut v = -reach + spacing / 2.0;
        let mut forward = true;
        while v < reach {
            if let Some((a, b)) = clip(part, inset, v, rot) {
                let (start, end) = if forward { (a, b) } else { (b, a) };
                let (sx, sy) = rot(start, v);
                let (ex, ey) = rot(end, v);
                if dist(self.pos, (sx, sy)) > 2.0 {
                    self.out.push_str("G1 E-0.8 F1800\n");
                    self.travel(sx, sy);
                    self.out.push_str("G1 E0.8 F1800\n");
                } else {
                    self.extrude(sx, sy, speed);
                }
                self.extrude(ex, ey, speed);
                forward = !forward;
            }
            v += spacing;
        }
    }
}

/// Where the line `v` (in a frame rotated by `rot`) enters and leaves the
/// area inside the walls.
fn clip(part: &Part, inset: f64, v: f64, rot: impl Fn(f64, f64) -> (f64, f64)) -> Option<(f64, f64)> {
    match *part {
        Part::Cup { .. } => part.span(inset, v).map(|h| (-h, h)),
        Part::Cube { size } => {
            // Intersect the rotated line with the square, sampled finely:
            // exact enough for a preview and short to write.
            let h = size / 2.0 - inset;
            let inside = |u: f64| {
                let (x, y) = rot(u, v);
                x.abs() <= h && y.abs() <= h
            };
            let reach = size;
            let step = 0.05;
            let mut first = None;
            let mut last = None;
            let mut u = -reach;
            while u <= reach {
                if inside(u) {
                    first.get_or_insert(u);
                    last = Some(u);
                }
                u += step;
            }
            match (first, last) {
                (Some(a), Some(b)) if b - a > WIDTH => Some((a, b)),
                _ => None,
            }
        }
    }
}

/// Seconds for a move of `d` mm at `v` mm/s, starting and ending at rest,
/// with the modest acceleration a P1S uses for quality prints.
fn move_time(d: f64, v: f64) -> f64 {
    const ACCEL: f64 = 2000.0;
    if d > v * v / ACCEL {
        d / v + v / ACCEL
    } else {
        2.0 * (d / ACCEL).sqrt()
    }
}

fn dist(a: (f64, f64), b: (f64, f64)) -> f64 {
    ((a.0 - b.0).powi(2) + (a.1 - b.1).powi(2)).sqrt()
}

fn gcode(part: &Part, m: &Material, copies: &[(f64, f64)]) -> (String, u32, f64, f64) {
    let layers = (part.height() / LAYER).round() as u32;
    let mut w = Writer {
        out: String::with_capacity(4 << 20),
        pos: (0.0, 0.0),
        off: (0.0, 0.0),
        z: 0.0,
        extruded_mm: 0.0,
        seconds: 0.0,
    };
    w.out
        .push_str("; HEADER_BLOCK_START\n; generated by the P1S app's demo printer\n");
    w.out
        .push_str(&format!("; total layer number: {layers}\n; HEADER_BLOCK_END\n"));
    w.out.push_str(&format!(
        "M140 S{bed}\nM104 S{noz}\nM190 S{bed}\nM109 S{noz}\nG28\nG90\nM83\n",
        bed = m.bed,
        noz = m.nozzle
    ));
    let (bottom, top) = (3u32, 4u32);
    for layer in 0..layers {
        w.z = f64::from(layer + 1) * LAYER;
        w.out.push_str(&format!(
            "; CHANGE_LAYER\n; Z_HEIGHT: {:.2}\n; LAYER_HEIGHT: {LAYER}\nG1 Z{:.2} F1200\n",
            w.z, w.z
        ));
        // Lifting, wiping and the layer's first travel.
        w.seconds += 1.5;
        if layer == 1 {
            w.out.push_str("M106 S255\n");
        }
        let first = layer == 0;
        for (k, &off) in copies.iter().enumerate() {
            w.set_offset(off);
            if copies.len() > 1 {
                w.out
                    .push_str(&format!("; start printing object, unique label id: {}\n", k + 1));
            }
            let wall_speed = if first { 50.0 } else { 200.0 };
            w.feature("Outer wall");
            w.loop_at(&part.outline(WIDTH / 2.0), if first { 50.0 } else { 150.0 });
            w.feature("Inner wall");
            w.loop_at(&part.outline(WIDTH * 1.5), wall_speed);
            let angle = if layer % 2 == 0 { 45.0 } else { -45.0 };
            let inset = WIDTH * 2.0;
            match part {
                Part::Cube { .. } => {
                    if layer < bottom {
                        w.feature("Bottom surface");
                        w.fill(part, inset, WIDTH, angle, if first { 50.0 } else { 200.0 });
                    } else if layer >= layers - top {
                        w.feature(if layer == layers - 1 {
                            "Top surface"
                        } else {
                            "Internal solid infill"
                        });
                        w.fill(part, inset, WIDTH, angle, 200.0);
                    } else {
                        w.feature("Sparse infill");
                        w.fill(part, inset, 4.0, angle, 270.0);
                    }
                }
                Part::Cup { .. } => {
                    if layer < bottom {
                        w.feature("Bottom surface");
                        w.fill(part, inset, WIDTH, angle, if first { 50.0 } else { 200.0 });
                    }
                }
            }
            if copies.len() > 1 {
                w.out
                    .push_str(&format!("; stop printing object, unique label id: {}\n", k + 1));
            }
        }
    }
    w.out
        .push_str(&format!("M106 S0\nM104 S0\nM140 S0\nG1 Z{:.1} F600\n", w.z + 10.0));
    // Heating, homing and levelling take a few minutes on a real P1S.
    let seconds = w.seconds + 240.0;
    (w.out, layers, w.extruded_mm, seconds)
}

/// The part as a triangle mesh in 3MF's XML, and as binary STL for the
/// plate picture.
fn mesh(part: &Part) -> (Vec<[f32; 3]>, Vec<[u32; 3]>) {
    let mut v = Vec::new();
    let mut t = Vec::new();
    match *part {
        Part::Cube { size } => {
            let s = size as f32;
            let h = s / 2.0;
            for z in [0.0, s] {
                for (x, y) in [(-h, -h), (h, -h), (h, h), (-h, h)] {
                    v.push([x, y, z]);
                }
            }
            let quads = [
                [0, 3, 2, 1],
                [4, 5, 6, 7],
                [0, 1, 5, 4],
                [1, 2, 6, 5],
                [2, 3, 7, 6],
                [3, 0, 4, 7],
            ];
            for q in quads {
                t.push([q[0], q[1], q[2]]);
                t.push([q[0], q[2], q[3]]);
            }
        }
        Part::Cup { radius, height } => {
            let n = CUP_SEGMENTS as u32;
            let (ro, ri) = (radius as f32, (radius - WIDTH * 2.0) as f32);
            let (h, floor) = (height as f32, (LAYER * 3.0) as f32);
            let ring = |r: f32, z: f32, v: &mut Vec<[f32; 3]>| {
                for i in 0..CUP_SEGMENTS {
                    let a = i as f32 / CUP_SEGMENTS as f32 * std::f32::consts::TAU;
                    v.push([r * a.cos(), r * a.sin(), z]);
                }
            };
            ring(ro, 0.0, &mut v); // 0: outer bottom
            ring(ro, h, &mut v); // n: outer top
            ring(ri, h, &mut v); // 2n: inner top
            ring(ri, floor, &mut v); // 3n: inner floor
            let c_bottom = v.len() as u32;
            v.push([0.0, 0.0, 0.0]);
            let c_floor = v.len() as u32;
            v.push([0.0, 0.0, floor]);
            for i in 0..n {
                let j = (i + 1) % n;
                let quad = |a: u32, b: u32, t: &mut Vec<[u32; 3]>| {
                    t.push([a + i, a + j, b + j]);
                    t.push([a + i, b + j, b + i]);
                };
                quad(0, n, &mut t); // outer wall
                quad(n, 2 * n, &mut t); // rim
                quad(2 * n, 3 * n, &mut t); // inner wall
                t.push([c_bottom, j, i]); // underside
                t.push([c_floor, 3 * n + i, 3 * n + j]); // floor
            }
        }
    }
    (v, t)
}

fn model_xml(v: &[[f32; 3]], t: &[[u32; 3]]) -> String {
    let mut s = String::from(
        r#"<?xml version="1.0" encoding="UTF-8"?>
<model unit="millimeter" xml:lang="en-US" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">
 <resources>
  <object id="1" type="model">
   <mesh>
    <vertices>
"#,
    );
    for p in v {
        s.push_str(&format!(
            "     <vertex x=\"{:.3}\" y=\"{:.3}\" z=\"{:.3}\"/>\n",
            p[0] + CENTER.0 as f32,
            p[1] + CENTER.1 as f32,
            p[2]
        ));
    }
    s.push_str("    </vertices>\n    <triangles>\n");
    for tri in t {
        s.push_str(&format!(
            "     <triangle v1=\"{}\" v2=\"{}\" v3=\"{}\"/>\n",
            tri[0], tri[1], tri[2]
        ));
    }
    s.push_str("    </triangles>\n   </mesh>\n  </object>\n </resources>\n <build>\n  <item objectid=\"1\"/>\n </build>\n</model>\n");
    s
}

fn stl(v: &[[f32; 3]], t: &[[u32; 3]]) -> Vec<u8> {
    let mut out = vec![0u8; 80];
    out.extend_from_slice(&(t.len() as u32).to_le_bytes());
    for tri in t {
        out.extend_from_slice(&[0u8; 12]);
        for &i in tri {
            for c in v[i as usize] {
                out.extend_from_slice(&c.to_le_bytes());
            }
        }
        out.extend_from_slice(&[0, 0]);
    }
    out
}

fn build(title: &str, file_name: &str, part: &Part, m: &Material, copies: &[(f64, f64)]) -> Sample {
    let (code, _layers, extruded_mm, seconds) = gcode(part, m, copies);
    let (one_v, one_t) = mesh(part);
    let mut v = Vec::with_capacity(one_v.len() * copies.len());
    let mut t = Vec::with_capacity(one_t.len() * copies.len());
    for &(ox, oy) in copies {
        let base = v.len() as u32;
        v.extend(one_v.iter().map(|p| [p[0] + ox as f32, p[1] + oy as f32, p[2]]));
        t.extend(one_t.iter().map(|tri| [tri[0] + base, tri[1] + base, tri[2] + base]));
    }
    // Ids as Bambu Studio writes them: `identify_id` in slice_info and `id`
    // with the footprint in plate_1.json, for Skip Parts.
    let name = |k: usize| {
        if copies.len() == 1 {
            title.to_string()
        } else {
            format!("Cube {}", k + 1)
        }
    };
    let objects: String = (0..copies.len())
        .map(|k| {
            format!(
                "    <object identify_id=\"{}\" name=\"{}\" skipped=\"false\"/>\n",
                k + 1,
                name(k)
            )
        })
        .collect();
    let half = part.half_width();
    let boxes: Vec<serde_json::Value> = copies
        .iter()
        .enumerate()
        .map(|(k, &(ox, oy))| {
            let (cx, cy) = (CENTER.0 + ox, CENTER.1 + oy);
            serde_json::json!({"id": k + 1, "name": name(k), "bbox": [cx - half, cy - half, cx + half, cy + half]})
        })
        .collect();
    let plate_json = serde_json::json!({"bbox_objects": boxes}).to_string();
    let used_m = extruded_mm / 1000.0;
    let used_g = used_m * m.grams_per_m;
    let slice_info = format!(
        r#"<?xml version="1.0" encoding="UTF-8"?>
<config>
  <header>
    <header_item key="X-BBL-Client-Type" value="slicer"/>
    <header_item key="X-BBL-Client-Version" value="P1S app demo"/>
  </header>
  <plate>
    <metadata key="index" value="1"/>
    <metadata key="printer_model_id" value="C12"/>
    <metadata key="nozzle_diameters" value="0.4"/>
    <metadata key="prediction" value="{seconds:.0}"/>
    <metadata key="weight" value="{used_g:.2}"/>
{objects}    <filament id="1" tray_info_idx="{idx}" type="{kind}" color="{color}" used_m="{used_m:.2}" used_g="{used_g:.2}"/>
  </plate>
</config>
"#,
        idx = m.tray_info_idx,
        kind = m.kind,
        color = m.color,
    );
    let content_types = r#"<?xml version="1.0" encoding="UTF-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
 <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
 <Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/>
 <Default Extension="png" ContentType="image/png"/>
 <Default Extension="gcode" ContentType="text/x.gcode"/>
</Types>
"#;
    let rels = r#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
 <Relationship Target="/3D/3dmodel.model" Id="rel-1" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/>
</Relationships>
"#;
    let png = meshconv::preview_png("part.stl", &stl(&v, &t), &|_| None, 512);

    let mut zip = zip::ZipWriter::new(Cursor::new(Vec::new()));
    let deflate = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
    let stored = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
    let mut put = |name: &str, data: &[u8], opts| {
        zip.start_file(name, opts).expect("in-memory zip");
        zip.write_all(data).expect("in-memory zip");
    };
    put("[Content_Types].xml", content_types.as_bytes(), deflate);
    put("_rels/.rels", rels.as_bytes(), deflate);
    put("3D/3dmodel.model", model_xml(&v, &t).as_bytes(), deflate);
    put("Metadata/slice_info.config", slice_info.as_bytes(), deflate);
    put("Metadata/plate_1.gcode", code.as_bytes(), deflate);
    put("Metadata/plate_1.json", plate_json.as_bytes(), deflate);
    if let Some(png) = &png {
        put("Metadata/plate_1.png", png, stored);
    }
    let bytes = zip.finish().expect("in-memory zip").into_inner();
    Sample {
        file_name: file_name.into(),
        title: title.into(),
        bytes,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn samples_are_sliced_and_readable() {
        for s in samples() {
            let project = threemf::Project::from_bytes(&s.bytes).unwrap();
            let plate = project.plate(1).unwrap();
            assert!(plate.sliced, "{}", s.title);
            assert!(plate.thumbnail_png.is_some(), "{} has a plate picture", s.title);
            assert_eq!(plate.filaments.len(), 1);
            let secs = plate.print_seconds.unwrap();
            assert!((600..20_000).contains(&secs), "{}: {secs} s", s.title);
            let info = job_info(&s.bytes, "Metadata/plate_1.gcode");
            assert!(info.layers >= 100, "{}: {} layers", s.title, info.layers);
            assert!(info.nozzle.is_some() && info.bed.is_some());
            assert_eq!(info.seconds, f64::from(secs));
            // The 3D preview and the layer view can read it.
            let shape = meshconv::shape(&s.file_name, &s.bytes, 1, &|_| None, 50_000).unwrap();
            assert!(!shape.triangles.is_empty());
            let path = toolpath::from_3mf(Cursor::new(&s.bytes), 1, 200_000).unwrap().unwrap();
            assert_eq!(path.layers.len() as u32, info.layers, "{}", s.title);
            // Every part has an id and a footprint for Skip Parts.
            assert!(!plate.parts.is_empty());
            assert!(plate.parts.iter().all(|p| p.bbox.is_some()), "{}", s.title);
        }
        let four = samples().into_iter().find(|s| s.title == "Four test cubes").unwrap();
        let plate = threemf::Project::from_bytes(&four.bytes).unwrap().plates.remove(0);
        assert_eq!(plate.parts.iter().map(|p| p.id).collect::<Vec<_>>(), vec![1, 2, 3, 4]);
        assert_eq!(plate.parts[0].bbox, Some([90.0, 90.0, 110.0, 110.0]));
    }

    #[test]
    fn stress_sample_has_the_triangles_asked_for() {
        let s = stress_sample(600_000);
        let shape = meshconv::shape(&s.file_name, &s.bytes, 1, &|_| None, 2_000_000).unwrap();
        assert!(
            (600_000..=602_000).contains(&shape.source_triangles),
            "{}",
            shape.source_triangles
        );
        assert!(threemf::Project::from_bytes(&s.bytes).unwrap().is_sliced());
    }

    #[test]
    fn job_info_defaults_for_unknown_files() {
        assert_eq!(job_info(b"not a zip", "Metadata/plate_1.gcode"), JobInfo::default());
        let g = b"M140 S60\nM104 S215\n; CHANGE_LAYER\nG1 Z0.2\n; CHANGE_LAYER\nG1 Z0.4\n";
        let info = job_info(g, "x");
        assert_eq!((info.layers, info.nozzle, info.bed), (2, Some(215.0), Some(60.0)));
    }
}
