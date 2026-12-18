//! The print path of a sliced file, for a layer-by-layer preview.
//!
//! Reads the G-code (plain, or `Metadata/plate_N.gcode` inside a Bambu
//! 3MF) as it streams, keeps only the extruding moves and returns them as
//! line segments in print order, each corner coloured by feature and by
//! filament, with where every layer ends. Big prints are simplified to fit
//! a segment budget so the iPad can draw every layer at once.

mod feature;
mod parse;

use std::io::{BufRead, BufReader, Cursor, Read, Seek};

pub use feature::Feature;

/// Segments the preview draws at most. About 15 MB of buffers, and a few
/// milliseconds a frame on an A14.
pub const PREVIEW_SEGMENTS: usize = 700_000;

/// How far simplification may move a line, tried in order until the print
/// fits the budget.
const TOLERANCES_MM: [f32; 7] = [0.03, 0.06, 0.12, 0.25, 0.5, 1.0, 2.0];

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("not a 3MF (zip) file: {0}")]
    Zip(#[from] zip::result::ZipError),
    #[error("couldn't read the file: {0}")]
    Io(#[from] std::io::Error),
}

/// One layer of the preview.
#[derive(Debug, Clone, PartialEq)]
pub struct Layer {
    /// The slicer's layer number, from 1.
    pub number: u32,
    pub z_mm: f32,
    /// One past the last segment of this layer. Segments are in print order,
    /// so layer `n` is `layers[n-1].end_segment .. layers[n].end_segment`.
    pub end_segment: u32,
    /// Seconds from the start of the print when this layer is done.
    pub end_seconds: f32,
}

/// What the colour key shows: a name, its colour and how much of the print
/// is drawn in it.
#[derive(Debug, Clone, PartialEq)]
pub struct Legend {
    pub name: String,
    pub rgb: [u8; 3],
    pub segments: u32,
    /// The feature (`Feature as u8`) or filament slot (T0 = 0) this line is
    /// for. `segment_features` uses the same feature numbers.
    pub code: u8,
    /// Estimated seconds spent printing it, scaled like the layer times.
    /// Travel isn't counted, so these add up to less than the total.
    pub seconds: f32,
    /// Filament it uses, in millimetres.
    pub filament_mm: f32,
}

/// The colours of the speed view, slow to fast.
pub const SPEED_RAMP: [[u8; 3]; 5] = [
    [0x2C, 0x5B, 0xD8],
    [0x2F, 0xB5, 0xC9],
    [0x5C, 0xC1, 0x5A],
    [0xF2, 0xC1, 0x4E],
    [0xE8, 0x55, 0x3B],
];

/// The speed view colour for `t` from 0 (slowest) to 1 (fastest).
pub fn speed_rgb(t: f32) -> [u8; 3] {
    let t = if t.is_nan() { 0.0 } else { t.clamp(0.0, 1.0) };
    let x = t * (SPEED_RAMP.len() - 1) as f32;
    let i = (x.floor() as usize).min(SPEED_RAMP.len() - 2);
    let f = x - i as f32;
    let (a, b) = (SPEED_RAMP[i], SPEED_RAMP[i + 1]);
    std::array::from_fn(|k| (a[k] as f32 + (b[k] as f32 - a[k] as f32) * f).round() as u8)
}

#[derive(Debug, Clone, Default)]
pub struct Toolpath {
    /// Corners in plate millimetres, Z up, as the G-code has them.
    pub positions: Vec<[f32; 3]>,
    /// RGBA for each corner, by feature. Alternate layers are a shade
    /// darker so layers stand apart from the side.
    pub feature_colors: Vec<[u8; 4]>,
    /// RGBA for each corner, by filament, shaded the same way.
    pub filament_colors: Vec<[u8; 4]>,
    /// RGBA for each corner, by print speed on `SPEED_RAMP` from
    /// `speed_min` to `speed_max`, shaded the same way.
    pub speed_colors: Vec<[u8; 4]>,
    /// The feature of each segment (`Feature as u8`), to hide line types.
    pub segment_features: Vec<u8>,
    /// The speed range the speed view spans, mm/s. The slowest and fastest
    /// 1% of lines are left out so one odd move doesn't flatten the rest.
    pub speed_min: f32,
    pub speed_max: f32,
    /// Pairs of corner numbers, in print order.
    pub segments: Vec<[u32; 2]>,
    pub layers: Vec<Layer>,
    /// 1, or every how many layers are drawn when even the coarsest
    /// simplification didn't fit the budget.
    pub layer_step: u32,
    /// How far simplification moved lines, at most.
    pub tolerance_mm: f32,
    pub min: [f32; 3],
    pub max: [f32; 3],
    pub features: Vec<Legend>,
    pub filaments: Vec<Legend>,
    /// G0 to G3 moves in the file.
    pub source_moves: u64,
    /// Line segments as read, before simplifying to the budget.
    pub source_segments: u64,
    /// Filament pushed through the nozzle, in millimetres.
    pub filament_mm: f32,
    /// Total print time: the slicer's when it was given, otherwise an
    /// estimate from move lengths and feed rates.
    pub total_seconds: f32,
}

impl Toolpath {
    pub fn position_bytes(&self) -> Vec<u8> {
        self.positions.iter().flatten().flat_map(|v| v.to_le_bytes()).collect()
    }
    pub fn index_bytes(&self) -> Vec<u8> {
        self.segments.iter().flatten().flat_map(|v| v.to_le_bytes()).collect()
    }
    pub fn feature_color_bytes(&self) -> Vec<u8> {
        self.feature_colors.iter().flatten().copied().collect()
    }
    pub fn filament_color_bytes(&self) -> Vec<u8> {
        self.filament_colors.iter().flatten().copied().collect()
    }
    pub fn speed_color_bytes(&self) -> Vec<u8> {
        self.speed_colors.iter().flatten().copied().collect()
    }
}

/// Colours for filaments the file doesn't name, by slot.
const DEFAULT_FILAMENTS: [[u8; 3]; 8] = [
    [0x3B, 0x82, 0xF6],
    [0xE8, 0x74, 0x3B],
    [0x2F, 0xA3, 0x6B],
    [0xF2, 0xC1, 0x4E],
    [0xA0, 0x4C, 0xC2],
    [0xF2, 0x8C, 0xA8],
    [0x4F, 0xB0, 0xC6],
    [0x9A, 0xA0, 0xA6],
];

/// Options for building the preview.
#[derive(Debug, Clone)]
pub struct Options {
    pub budget: usize,
    /// `RRGGBB` colour of each filament slot (T0 first).
    pub filament_colors: Vec<[u8; 3]>,
    /// Material of each slot, for the colour key ("PLA Basic").
    pub filament_names: Vec<String>,
    /// The slicer's total print time, to scale the per-layer times to.
    pub print_seconds: Option<u32>,
}

impl Default for Options {
    fn default() -> Self {
        Options {
            budget: PREVIEW_SEGMENTS,
            filament_colors: Vec::new(),
            filament_names: Vec::new(),
            print_seconds: None,
        }
    }
}

/// Read G-code from any buffered reader.
pub fn from_gcode<R: BufRead>(input: R, options: &Options) -> Result<Toolpath, Error> {
    let parsed = parse::read(input)?;
    Ok(build(parsed, options))
}

/// Whether bytes look like G-code text rather than a model or archive.
pub fn looks_like_gcode(bytes: &[u8]) -> bool {
    let head = &bytes[..bytes.len().min(64 * 1024)];
    if head.contains(&0) {
        return false;
    }
    let text = String::from_utf8_lossy(head);
    let mut moves = 0;
    for line in text.lines().take(4000) {
        let l = line.trim_start();
        if l.starts_with("G0 ") || l.starts_with("G1 ") || l.starts_with("G2 ") || l.starts_with("G3 ") {
            moves += 1;
            if moves >= 3 {
                return true;
            }
        }
    }
    false
}

/// Whether a file has a print path to show, without reading it: a 3MF with
/// G-code for the plate (from 1), or G-code text. Reads only the zip's
/// directory, so it's quick even for big files.
pub fn has_print_path(name: &str, bytes: &[u8], plate: u32) -> bool {
    if bytes.starts_with(b"PK\x03\x04") {
        let Ok(zip) = zip::ZipArchive::new(Cursor::new(bytes)) else {
            return false;
        };
        let entry = format!("Metadata/plate_{}.gcode", plate.max(1));
        return zip.file_names().any(|n| n.is_ok_and(|n| n == entry));
    }
    let lower = name.to_ascii_lowercase();
    [".gcode", ".gco", ".g", ".nc"].iter().any(|e| lower.ends_with(e)) || looks_like_gcode(bytes)
}

/// The print path of a file: a 3MF's plate (from 1), or plain G-code.
/// `Ok(None)` when it has none, like an unsliced project or a mesh file.
pub fn from_file(name: &str, bytes: &[u8], plate: u32, budget: usize) -> Result<Option<Toolpath>, Error> {
    if bytes.starts_with(b"PK\x03\x04") {
        return from_3mf(Cursor::new(bytes), plate, budget);
    }
    let lower = name.to_ascii_lowercase();
    let named = [".gcode", ".gco", ".g", ".nc"].iter().any(|e| lower.ends_with(e));
    if !(named || looks_like_gcode(bytes)) {
        return Ok(None);
    }
    let options = Options {
        budget,
        ..Default::default()
    };
    let path = from_gcode(Cursor::new(bytes), &options)?;
    Ok((!path.segments.is_empty()).then_some(path))
}

/// The print path of one plate of a sliced 3MF, streamed out of the zip
/// without unpacking the whole G-code first.
pub fn from_3mf<R: Read + Seek>(reader: R, plate: u32, budget: usize) -> Result<Option<Toolpath>, Error> {
    let mut zip = zip::ZipArchive::new(reader)?;
    let plate = plate.max(1);
    let info = match zip.by_name("Metadata/slice_info.config") {
        Ok(f) => {
            // A few kilobytes in real files; capped so a zip bomb can't fill memory.
            let mut xml = String::new();
            f.take(16 * 1024 * 1024).read_to_string(&mut xml)?;
            threemf::parse_slice_info(&xml).ok()
        }
        Err(_) => None,
    };
    let plate_info = info.as_ref().and_then(|p| p.plate(plate));
    let mut options = Options {
        budget,
        ..Default::default()
    };
    if let Some(p) = plate_info {
        options.print_seconds = p.print_seconds;
        for f in &p.filaments {
            let slot = f.id.saturating_sub(1) as usize;
            if slot >= 16 {
                continue;
            }
            if options.filament_colors.len() <= slot {
                options.filament_colors.resize(slot + 1, [0; 3]);
                options.filament_names.resize(slot + 1, String::new());
            }
            options.filament_colors[slot] = f.rgb().unwrap_or(DEFAULT_FILAMENTS[slot % 8]);
            options.filament_names[slot] = f.material.clone();
        }
    }
    let gcode = match zip.by_name(&format!("Metadata/plate_{plate}.gcode")) {
        Ok(f) => f,
        Err(zip::result::ZipError::FileNotFound) => return Ok(None),
        Err(e) => return Err(e.into()),
    };
    let path = from_gcode(BufReader::with_capacity(256 * 1024, gcode), &options)?;
    Ok((!path.segments.is_empty()).then_some(path))
}

fn segments_in(paths: &[parse::Path]) -> usize {
    paths.iter().map(|p| p.len.saturating_sub(1) as usize).sum()
}

fn simplified(parsed: &parse::Parsed, tol: f32) -> (Vec<[f32; 3]>, Vec<parse::Path>) {
    let mut points = Vec::with_capacity(parsed.points.len() / 2);
    let mut paths = Vec::with_capacity(parsed.paths.len());
    for p in &parsed.paths {
        let start = points.len() as u32;
        let pts = &parsed.points[p.start as usize..(p.start + p.len) as usize];
        parse::simplify_into(pts, tol, &mut points);
        paths.push(parse::Path {
            start,
            len: points.len() as u32 - start,
            ..*p
        });
    }
    (points, paths)
}

fn shade(rgb: [u8; 3], dark: bool) -> [u8; 4] {
    let k = if dark { 0.82 } else { 1.0 };
    [
        (rgb[0] as f32 * k) as u8,
        (rgb[1] as f32 * k) as u8,
        (rgb[2] as f32 * k) as u8,
        255,
    ]
}

fn build(parsed: parse::Parsed, options: &Options) -> Toolpath {
    let source_segments = segments_in(&parsed.paths) as u64;
    let budget = options.budget.max(1);
    let mut tolerance = parse::READ_TOLERANCE_MM;
    let mut owned: Option<(Vec<[f32; 3]>, Vec<parse::Path>)> = None;
    if source_segments as usize > budget {
        for tol in TOLERANCES_MM {
            let s = simplified(&parsed, tol);
            tolerance = tol;
            let fits = segments_in(&s.1) <= budget;
            owned = Some(s);
            if fits {
                break;
            }
        }
    }
    let (points, paths): (&[[f32; 3]], &[parse::Path]) = match &owned {
        Some((pts, paths)) => (pts, paths),
        None => (&parsed.points, &parsed.paths),
    };
    // Still too much: draw every k-th layer.
    let segments = segments_in(paths);
    let step = if segments > budget {
        segments.div_ceil(budget) as u32
    } else {
        1
    };
    let last_layer = paths.last().map_or(0, |p| p.layer);
    let keep = |layer: u32| step == 1 || layer.is_multiple_of(step) || layer == last_layer;

    let scale = match options.print_seconds {
        Some(s) if parsed.total_s > 0.0 => s as f64 / parsed.total_s,
        _ => 1.0,
    };
    let filament_rgb = |tool: u8| -> [u8; 3] {
        let t = tool as usize;
        match options.filament_colors.get(t) {
            Some(c) if *c != [0, 0, 0] || options.filament_names.get(t).is_some_and(|n| !n.is_empty()) => *c,
            _ => DEFAULT_FILAMENTS[t % 8],
        }
    };

    // The speed range, from the lines drawn, by how many segments run at
    // each speed. Purge lines and the like ("Other") don't count.
    let (speed_min, speed_max) = {
        let mut speeds: Vec<(f32, u32)> = paths
            .iter()
            .filter(|p| keep(p.layer) && p.feature != Feature::Other)
            .map(|p| (p.speed, p.len.saturating_sub(1)))
            .collect();
        speeds.sort_by(|a, b| a.0.total_cmp(&b.0));
        let total: u64 = speeds.iter().map(|s| s.1 as u64).sum();
        let at = |q: f64| -> f32 {
            let target = (total as f64 * q) as u64;
            let mut seen = 0u64;
            for &(speed, n) in &speeds {
                seen += n as u64;
                if seen > target {
                    return speed;
                }
            }
            speeds.last().map_or(0.0, |s| s.0)
        };
        if total == 0 {
            (0.0, 0.0)
        } else {
            (at(0.01).floor(), at(0.99).ceil())
        }
    };
    let speed_t = |speed: f32| -> f32 {
        if speed_max > speed_min {
            (speed - speed_min) / (speed_max - speed_min)
        } else {
            0.5
        }
    };

    let mut out = Toolpath {
        speed_min,
        speed_max,
        layer_step: step,
        tolerance_mm: tolerance,
        source_moves: parsed.moves,
        source_segments,
        filament_mm: parsed.filament_mm.max(0.0) as f32,
        total_seconds: (parsed.total_s * scale) as f32,
        ..Default::default()
    };
    let kept: usize = paths.iter().filter(|p| keep(p.layer)).map(|p| p.len as usize).sum();
    out.positions.reserve(kept);
    out.feature_colors.reserve(kept);
    out.filament_colors.reserve(kept);
    out.speed_colors.reserve(kept);
    out.segments.reserve(kept);
    out.segment_features.reserve(kept);

    let mut feature_counts = [0u32; 15];
    let mut tool_counts = [0u32; 16];
    let mut min = [f32::MAX; 3];
    let mut max = [f32::MIN; 3];
    let mut all_min = [f32::MAX; 3];
    let mut all_max = [f32::MIN; 3];
    let mut current_layer: Option<u32> = None;
    for p in paths.iter().filter(|p| keep(p.layer)) {
        if current_layer != Some(p.layer) {
            if let Some(l) = current_layer {
                out.layers.push(layer_record(&parsed, l, out.segments.len(), scale));
            }
            current_layer = Some(p.layer);
        }
        let dark = (p.layer / step) % 2 == 1;
        let fc = shade(p.feature.rgb(), dark);
        let tc = shade(filament_rgb(p.tool), dark);
        let sc = shade(speed_rgb(speed_t(p.speed)), dark);
        let base = out.positions.len() as u32;
        let pts = &points[p.start as usize..(p.start + p.len) as usize];
        for (i, &pt) in pts.iter().enumerate() {
            out.positions.push(pt);
            out.feature_colors.push(fc);
            out.filament_colors.push(tc);
            out.speed_colors.push(sc);
            for a in 0..3 {
                all_min[a] = all_min[a].min(pt[a]);
                all_max[a] = all_max[a].max(pt[a]);
                if p.feature != Feature::Other {
                    min[a] = min[a].min(pt[a]);
                    max[a] = max[a].max(pt[a]);
                }
            }
            if i > 0 {
                out.segments.push([base + i as u32 - 1, base + i as u32]);
                out.segment_features.push(p.feature as u8);
            }
        }
        let n = p.len.saturating_sub(1);
        feature_counts[p.feature as usize] += n;
        tool_counts[(p.tool as usize).min(15)] += n;
    }
    if let Some(l) = current_layer {
        out.layers.push(layer_record(&parsed, l, out.segments.len(), scale));
    }
    // Time and filament per line type and per filament come from every
    // path read, so they stay right when layers were thinned or simplified.
    let mut feature_s = [0f64; 15];
    let mut feature_e = [0f64; 15];
    let mut tool_s = [0f64; 16];
    let mut tool_e = [0f64; 16];
    for p in &parsed.paths {
        feature_s[p.feature as usize] += p.seconds as f64;
        feature_e[p.feature as usize] += p.extruded as f64;
        tool_s[(p.tool as usize).min(15)] += p.seconds as f64;
        tool_e[(p.tool as usize).min(15)] += p.extruded as f64;
    }
    if min[0] > max[0] {
        (min, max) = (all_min, all_max);
    }
    if min[0] > max[0] {
        (min, max) = ([0.0; 3], [0.0; 3]);
    }
    out.min = min;
    out.max = max;
    out.features = Feature::ALL
        .iter()
        .filter(|f| feature_counts[**f as usize] > 0)
        .map(|f| Legend {
            name: f.name().to_string(),
            rgb: f.rgb(),
            segments: feature_counts[*f as usize],
            code: *f as u8,
            seconds: (feature_s[*f as usize] * scale) as f32,
            filament_mm: feature_e[*f as usize] as f32,
        })
        .collect();
    out.filaments = (0..16u8)
        .filter(|t| tool_counts[*t as usize] > 0)
        .map(|t| {
            let material = options.filament_names.get(t as usize).filter(|n| !n.is_empty());
            Legend {
                name: match material {
                    Some(m) => format!("Filament {} · {m}", t + 1),
                    None => format!("Filament {}", t + 1),
                },
                rgb: filament_rgb(t),
                segments: tool_counts[t as usize],
                code: t,
                seconds: (tool_s[t as usize] * scale) as f32,
                filament_mm: tool_e[t as usize] as f32,
            }
        })
        .collect();
    out
}

fn layer_record(parsed: &parse::Parsed, layer: u32, end_segment: usize, scale: f64) -> Layer {
    let i = layer as usize;
    Layer {
        number: layer + 1,
        z_mm: parsed.layer_z.get(i).copied().unwrap_or(0.0),
        end_segment: end_segment as u32,
        end_seconds: (parsed.layer_end_s.get(i).copied().unwrap_or(parsed.total_s) * scale) as f32,
    }
}
