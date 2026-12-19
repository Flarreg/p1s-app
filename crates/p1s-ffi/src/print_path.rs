//! The print path of a sliced file, for the layer-by-layer view.

use crate::P1sError;

/// One layer of the print path.
#[derive(Debug, Clone, uniffi::Record)]
pub struct PathLayer {
    /// The slicer's layer number, from 1.
    pub number: u32,
    pub z_mm: f32,
    /// One past this layer's last segment. Segments are in print order, so
    /// the layer is the previous layer's `end_segment` up to this one.
    pub end_segment: u32,
    /// Seconds from the start of the print when this layer is done.
    pub end_seconds: f32,
}

/// A line of the colour key.
#[derive(Debug, Clone, uniffi::Record)]
pub struct PathLegend {
    pub name: String,
    /// `RRGGBB`.
    pub color_hex: String,
    pub segments: u32,
    /// The line type or filament slot: matches the bytes of
    /// `PrintPath.segment_features` for line types.
    pub code: u8,
    /// Estimated seconds printing it (travel not counted).
    pub seconds: f32,
    pub filament_mm: f32,
}

/// What the layer view draws. The buffers go to the GPU as they are.
#[derive(Debug, Clone, uniffi::Record)]
pub struct PrintPath {
    /// Corners, little-endian `f32` x, y, z in plate millimetres (Z up).
    pub positions: Vec<u8>,
    /// RGBA8 for each corner, coloured by feature (walls, infill, support).
    pub feature_colors: Vec<u8>,
    /// RGBA8 for each corner, coloured by filament.
    pub filament_colors: Vec<u8>,
    /// RGBA8 for each corner, coloured by speed from `speed_min_mm_s`
    /// (first ramp colour) to `speed_max_mm_s` (last).
    pub speed_colors: Vec<u8>,
    /// The line type of each segment, one byte each, as `PathLegend.code`.
    pub segment_features: Vec<u8>,
    pub speed_min_mm_s: f32,
    pub speed_max_mm_s: f32,
    /// The speed view's colours, slow to fast, `RRGGBB`.
    pub speed_ramp: Vec<String>,
    /// Line segments in print order, two little-endian `u32` corners each.
    pub indices: Vec<u8>,
    pub vertex_count: u32,
    pub segment_count: u32,
    pub layers: Vec<PathLayer>,
    /// 1, or every how many layers are drawn when a huge print had to be thinned.
    pub layer_step: u32,
    /// How far simplification moved lines, at most, in millimetres.
    pub tolerance_mm: f32,
    pub min_x_mm: f32,
    pub min_y_mm: f32,
    pub min_z_mm: f32,
    pub max_x_mm: f32,
    pub max_y_mm: f32,
    pub max_z_mm: f32,
    pub features: Vec<PathLegend>,
    pub filaments: Vec<PathLegend>,
    pub source_moves: u64,
    pub source_segments: u64,
    pub filament_mm: f32,
    pub total_seconds: f32,
}

fn hex([r, g, b]: [u8; 3]) -> String {
    format!("{r:02X}{g:02X}{b:02X}")
}

fn legend(l: toolpath::Legend) -> PathLegend {
    PathLegend {
        name: l.name,
        color_hex: hex(l.rgb),
        segments: l.segments,
        code: l.code,
        seconds: l.seconds,
        filament_mm: l.filament_mm,
    }
}

impl From<toolpath::Toolpath> for PrintPath {
    fn from(t: toolpath::Toolpath) -> Self {
        PrintPath {
            positions: t.position_bytes(),
            feature_colors: t.feature_color_bytes(),
            filament_colors: t.filament_color_bytes(),
            speed_colors: t.speed_color_bytes(),
            segment_features: t.segment_features.clone(),
            speed_min_mm_s: t.speed_min,
            speed_max_mm_s: t.speed_max,
            speed_ramp: toolpath::SPEED_RAMP.iter().map(|c| hex(*c)).collect(),
            indices: t.index_bytes(),
            vertex_count: t.positions.len() as u32,
            segment_count: t.segments.len() as u32,
            layers: t
                .layers
                .iter()
                .map(|l| PathLayer {
                    number: l.number,
                    z_mm: l.z_mm,
                    end_segment: l.end_segment,
                    end_seconds: l.end_seconds,
                })
                .collect(),
            layer_step: t.layer_step,
            tolerance_mm: t.tolerance_mm,
            min_x_mm: t.min[0],
            min_y_mm: t.min[1],
            min_z_mm: t.min[2],
            max_x_mm: t.max[0],
            max_y_mm: t.max[1],
            max_z_mm: t.max[2],
            features: t.features.into_iter().map(legend).collect(),
            filaments: t.filaments.into_iter().map(legend).collect(),
            source_moves: t.source_moves,
            source_segments: t.source_segments,
            filament_mm: t.filament_mm,
            total_seconds: t.total_seconds,
        }
    }
}

pub(crate) fn read(file_name: &str, bytes: &[u8], plate: u32) -> Result<Option<PrintPath>, P1sError> {
    toolpath::from_file(file_name, bytes, plate.max(1), toolpath::PREVIEW_SEGMENTS)
        .map(|p| p.map(PrintPath::from))
        .map_err(|e| P1sError::Invalid { message: e.to_string() })
}

/// The print path of a sliced file: a sliced 3MF's plate (from 1) or plain
/// G-code. `None` when the file has no G-code, like an unsliced project or
/// a mesh. About a quarter of a second per 100,000 moves on an A14, so call
/// it off the main thread.
#[uniffi::export]
pub fn model_print_path(file_name: String, bytes: Vec<u8>, plate: u32) -> Result<Option<PrintPath>, P1sError> {
    read(&file_name, &bytes, plate)
}

/// Whether a file has a print path to show (a sliced 3MF plate or G-code),
/// without reading it. Quick enough for the main thread.
#[uniffi::export]
pub fn model_has_print_path(file_name: String, bytes: Vec<u8>, plate: u32) -> bool {
    toolpath::has_print_path(&file_name, &bytes, plate)
}

/// One layer of a sliced file as a path for the toolhead to replay in the
/// air ("ghost replay"): the layer's lines in print order, at most
/// `max_points` points, inside the bed. `layer` counts from 0 and is
/// clamped to the file's layers. Empty when the file has no print path.
#[uniffi::export]
pub fn ghost_layer_path(
    file_name: String,
    bytes: Vec<u8>,
    plate: u32,
    layer: u32,
    max_points: u32,
) -> Vec<crate::BedPoint> {
    let Ok(Some(path)) = read(&file_name, &bytes, plate) else {
        return Vec::new();
    };
    if path.layers.is_empty() {
        return Vec::new();
    }
    let li = (layer as usize).min(path.layers.len() - 1);
    let start = if li == 0 {
        0
    } else {
        path.layers[li - 1].end_segment as usize
    };
    let end = (path.layers[li].end_segment as usize).min(path.segment_count as usize);
    let corner = |k: usize| -> Option<(f32, f32)> {
        let o = k * 12;
        let x = f32::from_le_bytes(path.positions.get(o..o + 4)?.try_into().ok()?);
        let y = f32::from_le_bytes(path.positions.get(o + 4..o + 8)?.try_into().ok()?);
        Some((x, y))
    };
    let index = |s: usize, which: usize| -> Option<usize> {
        let o = s * 8 + which * 4;
        Some(u32::from_le_bytes(path.indices.get(o..o + 4)?.try_into().ok()?) as usize)
    };
    let mut pts: Vec<crate::BedPoint> = Vec::new();
    for s in start..end {
        let (Some(a), Some(b)) = (index(s, 0).and_then(corner), index(s, 1).and_then(corner)) else {
            continue;
        };
        let last = pts.last().map(|p| (p.x, p.y));
        if last != Some(a) {
            pts.push(crate::BedPoint { x: a.0, y: a.1 });
        }
        pts.push(crate::BedPoint { x: b.0, y: b.1 });
    }
    crate::simplify_path(pts, max_points)
}
