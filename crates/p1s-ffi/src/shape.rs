//! The model's shape for the 3D preview.

use crate::P1sError;

/// The P1S build volume, in millimetres, each way.
const BUILD_MM: f32 = 256.0;

/// What the 3D preview draws. The buffers go to the GPU as they are.
#[derive(Debug, Clone, uniffi::Record)]
pub struct ModelShape {
    /// Corner positions, little-endian `f32` x, y, z in millimetres, with
    /// the footprint centred on 0 and the lowest point at z = 0 (Z up).
    pub positions: Vec<u8>,
    /// Triangles, three little-endian `u32` corner numbers each.
    pub indices: Vec<u8>,
    pub vertex_count: u32,
    pub triangle_count: u32,
    /// Triangles in the file; more than `triangle_count` when it was
    /// simplified for drawing.
    pub source_triangles: u64,
    pub width_mm: f32,
    pub depth_mm: f32,
    pub height_mm: f32,
    /// Where the footprint's centre is in the file. On a P1S plate it's
    /// between 0 and 256; other files may use any origin.
    pub center_x_mm: f32,
    pub center_y_mm: f32,
    /// Whether it fits the 256 x 256 x 256 mm build volume.
    pub fits_build_volume: bool,
    /// `RRGGBB` of the plate's first filament, when a 3MF says it, to draw
    /// the model in the colour it will print in.
    pub color_hex: Option<String>,
}

pub(crate) fn from_meshconv(s: meshconv::Shape) -> ModelShape {
    let [w, d, h] = s.size_mm;
    ModelShape {
        positions: s.position_bytes(),
        indices: s.index_bytes(),
        vertex_count: s.positions.len() as u32,
        triangle_count: s.triangles.len() as u32,
        source_triangles: s.source_triangles as u64,
        width_mm: w,
        depth_mm: d,
        height_mm: h,
        center_x_mm: s.offset_mm[0],
        center_y_mm: s.offset_mm[1],
        fits_build_volume: w <= BUILD_MM && d <= BUILD_MM && h <= BUILD_MM,
        color_hex: None,
    }
}

fn first_colour(bytes: &[u8], plate: u32) -> Option<String> {
    if !bytes.starts_with(b"PK\x03\x04") {
        return None;
    }
    let project = threemf::Project::from_bytes(bytes).ok()?;
    let [r, g, b] = project.plate(plate)?.filaments.first()?.rgb()?;
    Some(format!("{r:02X}{g:02X}{b:02X}"))
}

/// Read the shape out of model file bytes. `Ok(None)` when the file has no
/// shape to show, like a 3MF holding only G-code.
pub(crate) fn read(file_name: &str, bytes: &[u8], plate: u32) -> Result<Option<ModelShape>, P1sError> {
    match meshconv::shape(file_name, bytes, plate.max(1), &|_| None, meshconv::PREVIEW_TRIANGLES) {
        Ok(s) => {
            let mut shape = from_meshconv(s);
            shape.color_hex = first_colour(bytes, plate.max(1));
            Ok(Some(shape))
        }
        Err(meshconv::Error::Empty(_)) => Ok(None),
        Err(e) => Err(P1sError::Invalid { message: e.to_string() }),
    }
}

/// The shape of a model file (3MF, sliced or not, STL, OBJ, PLY, OFF, AMF,
/// glTF, GLB), simplified for drawing. `plate` (from 1) picks a project's
/// plate. Slow for big files (about half a second per million triangles on
/// a desktop), so call it off the main thread.
#[uniffi::export]
pub fn model_shape(file_name: String, bytes: Vec<u8>, plate: u32) -> Result<Option<ModelShape>, P1sError> {
    read(&file_name, &bytes, plate)
}
