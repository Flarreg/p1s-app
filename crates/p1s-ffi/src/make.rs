//! Prints made on the iPad: lithophanes, quick image prints and drawings.
//! The app decodes the picture to grey pixels; everything else is here.

use p1s_make::{Gray, Heightfield, SliceSettings};

use crate::{BedPoint, P1sError};

/// A ready-to-print file and what it will take.
#[derive(Debug, Clone, uniffi::Record)]
pub struct MadePrint {
    pub file_name: String,
    pub bytes: Vec<u8>,
    pub grams: f64,
    pub minutes: u32,
    pub layers: u32,
    pub width_mm: f64,
    pub depth_mm: f64,
    pub height_mm: f64,
}

/// Material for a made print.
#[derive(Debug, Clone, uniffi::Record)]
pub struct MakeMaterial {
    /// `PLA`, `PETG`, …
    pub material: String,
    pub color_hex: String,
    pub nozzle_c: u32,
    pub bed_c: u32,
}

fn settings(m: &MakeMaterial) -> SliceSettings {
    let mut s = SliceSettings::pla();
    s.material = m.material.clone();
    s.color_hex = m.color_hex.clone();
    s.nozzle_c = m.nozzle_c.clamp(170, 300);
    s.bed_c = m.bed_c.min(100);
    if m.material.to_uppercase().starts_with("PETG") {
        s.grams_per_m = 3.0;
        s.speed = 100.0;
    }
    s
}

fn finish(title: &str, file: &str, hf: Option<Heightfield>, m: &MakeMaterial) -> Result<MadePrint, P1sError> {
    let hf = hf.ok_or_else(|| P1sError::Invalid {
        message: "there's nothing to print in this".into(),
    })?;
    if hf.max_height() <= 0.0 {
        return Err(P1sError::Invalid {
            message: "there's nothing to print in this".into(),
        });
    }
    let s = settings(m);
    let sliced = p1s_make::slice(&hf, &s);
    let bytes = p1s_make::package(title, &sliced, &hf, &s);
    Ok(MadePrint {
        file_name: file.into(),
        bytes,
        grams: sliced.grams(&s),
        minutes: (sliced.seconds / 60.0).ceil() as u32,
        layers: sliced.layers,
        width_mm: hf.width_mm(),
        depth_mm: hf.depth_mm(),
        height_mm: f64::from(hf.max_height()),
    })
}

/// A lithophane from grey pixels (row 0 at the top), `width_mm` wide,
/// `thin_mm` where the picture is white and `thick_mm` where it's black.
#[uniffi::export]
pub fn make_lithophane(
    pixels: Vec<u8>,
    width: u32,
    height: u32,
    width_mm: f64,
    thin_mm: f32,
    thick_mm: f32,
    material: MakeMaterial,
) -> Result<MadePrint, P1sError> {
    let img = Gray {
        width: width as usize,
        height: height as usize,
        pixels: &pixels,
    };
    finish(
        "Lithophane",
        "lithophane.gcode.3mf",
        p1s_make::lithophane(&img, width_mm, thin_mm, thick_mm),
        &material,
    )
}

/// A quick print of any picture: white is left out, darker parts stand
/// taller in `levels` steps. `detail` 0 is fastest, 1 sharpest.
#[uniffi::export]
pub fn make_image_print(
    pixels: Vec<u8>,
    width: u32,
    height: u32,
    width_mm: f64,
    levels: u8,
    detail: f32,
    material: MakeMaterial,
) -> Result<MadePrint, P1sError> {
    let img = Gray {
        width: width as usize,
        height: height as usize,
        pixels: &pixels,
    };
    finish(
        "Image print",
        "image-print.gcode.3mf",
        p1s_make::image_print(&img, width_mm, levels, detail),
        &material,
    )
}

/// A drawing made into a print: strokes in bed millimetres become ridges
/// `line_mm` wide and `height_mm` tall.
#[uniffi::export]
pub fn make_drawing_print(
    strokes: Vec<Vec<BedPoint>>,
    line_mm: f64,
    height_mm: f32,
    material: MakeMaterial,
) -> Result<MadePrint, P1sError> {
    let s: Vec<Vec<(f64, f64)>> = strokes
        .iter()
        .map(|st| st.iter().map(|p| (f64::from(p.x), f64::from(p.y))).collect())
        .collect();
    finish(
        "Drawing",
        "drawing.gcode.3mf",
        p1s_make::drawing(&s, line_mm, height_mm),
        &material,
    )
}
