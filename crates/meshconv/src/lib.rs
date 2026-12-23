//! Converts 3D model files that slicers don't read reliably into binary STL.
//!
//! OrcaSlicer and Bambu Studio read STL, OBJ, STEP and 3MF. Models on the
//! sites the app browses also come as PLY (scans), OFF (research datasets),
//! AMF (older PrusaSlicer and Cura exports), and glTF or GLB (Sketchfab and
//! most game and AR tools). This crate reads those, plus ASCII STL, into one
//! triangle mesh and writes it as binary STL, which every slicer takes.
//!
//! Units: STL has none, and slicers read it as millimetres. glTF is metres
//! by its specification and Y-up, so it is scaled by 1000 and turned Z-up.
//! AMF says its unit and is scaled to millimetres. PLY and OFF have no unit;
//! they are left as they are and a note is added when the size looks wrong.

mod amf;
mod gltf;
mod num;
mod obj;
mod off;
mod ply;
mod render;
mod shape;
mod stl;
mod three_mf;

pub use shape::{Shape, PREVIEW_TRIANGLES};

use std::fmt;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("{0}")]
    Parse(String),
    #[error("{0} has no triangles to print")]
    Empty(String),
    #[error("{0} is too big to convert on the iPad")]
    TooBig(String),
}

pub type Result<T> = std::result::Result<T, Error>;

pub(crate) fn bad(msg: impl Into<String>) -> Error {
    Error::Parse(msg.into())
}

/// Formats this crate reads.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Format {
    Stl,
    Ply,
    Off,
    Amf,
    Gltf,
    Glb,
    /// Read for previews; the slicer takes OBJ as it is.
    Obj,
}

impl fmt::Display for Format {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Format::Stl => "STL",
            Format::Ply => "PLY",
            Format::Off => "OFF",
            Format::Amf => "AMF",
            Format::Gltf => "glTF",
            Format::Glb => "GLB",
            Format::Obj => "OBJ",
        })
    }
}

impl Format {
    /// Format from the file name alone.
    pub fn from_name(name: &str) -> Option<Self> {
        let n = name.trim().to_ascii_lowercase();
        let ext = n.rsplit('.').next().unwrap_or("");
        Some(match ext {
            "stl" => Format::Stl,
            "ply" => Format::Ply,
            "off" => Format::Off,
            "amf" => Format::Amf,
            "gltf" => Format::Gltf,
            "glb" => Format::Glb,
            "obj" => Format::Obj,
            _ => return None,
        })
    }

    /// Format from the first bytes, for downloads without a useful name.
    pub fn sniff(bytes: &[u8]) -> Option<Self> {
        let head = &bytes[..bytes.len().min(1024)];
        let text = String::from_utf8_lossy(head);
        let trimmed = text.trim_start_matches('\u{feff}').trim_start();
        if bytes.starts_with(b"glTF") {
            Some(Format::Glb)
        } else if trimmed.starts_with("ply") {
            Some(Format::Ply)
        } else if trimmed.lines().next().is_some_and(|l| l.trim().ends_with("OFF")) {
            Some(Format::Off)
        } else if trimmed.starts_with('<') && text.contains("<amf") {
            Some(Format::Amf)
        } else if trimmed.starts_with('{') && text.contains("\"asset\"") {
            Some(Format::Gltf)
        } else if stl::looks_like(bytes) {
            Some(Format::Stl)
        } else {
            None
        }
    }

    /// The name first, then the bytes.
    pub fn detect(name: &str, bytes: &[u8]) -> Option<Self> {
        Self::from_name(name).or_else(|| Self::sniff(bytes))
    }
}

/// Most triangles we build. A 20 million triangle mesh is 1 GB of binary
/// STL, past what an iPad can hold alongside everything else.
pub const MAX_TRIANGLES: usize = 20_000_000;

/// An indexed triangle mesh in millimetres.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Mesh {
    pub vertices: Vec<[f32; 3]>,
    pub triangles: Vec<[u32; 3]>,
}

impl Mesh {
    /// Add a polygon as a triangle fan. Indices are into `vertices`.
    /// Degenerate polygons (fewer than 3 corners) are skipped.
    pub(crate) fn add_polygon(&mut self, idx: &[u32]) -> Result<()> {
        if idx.len() < 3 {
            return Ok(());
        }
        let n = self.vertices.len() as u32;
        if let Some(bad_index) = idx.iter().find(|&&i| i >= n) {
            return Err(bad(format!("a face uses vertex {bad_index}, but there are only {n}")));
        }
        for k in 1..idx.len() - 1 {
            if self.triangles.len() >= MAX_TRIANGLES {
                return Err(Error::TooBig("the model".into()));
            }
            self.triangles.push([idx[0], idx[k], idx[k + 1]]);
        }
        Ok(())
    }

    /// Append another mesh.
    pub(crate) fn extend(&mut self, other: Mesh) -> Result<()> {
        if self.triangles.len() + other.triangles.len() > MAX_TRIANGLES {
            return Err(Error::TooBig("the model".into()));
        }
        let base = self.vertices.len() as u32;
        self.vertices.extend(other.vertices);
        self.triangles.extend(
            other
                .triangles
                .into_iter()
                .map(|t| [t[0] + base, t[1] + base, t[2] + base]),
        );
        Ok(())
    }

    /// Remove triangles with a corner that isn't a finite number (NaN or
    /// infinity), which would otherwise be written into the STL and stop
    /// the slicer. Returns how many were removed.
    pub(crate) fn drop_non_finite(&mut self) -> usize {
        let before = self.triangles.len();
        let verts = &self.vertices;
        self.triangles
            .retain(|t| t.iter().all(|&i| verts[i as usize].iter().all(|c| c.is_finite())));
        before - self.triangles.len()
    }

    pub(crate) fn scale(&mut self, factor: f32) {
        for v in &mut self.vertices {
            for c in v.iter_mut() {
                *c *= factor;
            }
        }
    }

    /// Width, depth and height of the bounding box, in the mesh's units.
    pub fn size(&self) -> [f32; 3] {
        let mut lo = [f32::INFINITY; 3];
        let mut hi = [f32::NEG_INFINITY; 3];
        for t in &self.triangles {
            for &i in t {
                let v = self.vertices[i as usize];
                for k in 0..3 {
                    lo[k] = lo[k].min(v[k]);
                    hi[k] = hi[k].max(v[k]);
                }
            }
        }
        if self.triangles.is_empty() {
            return [0.0; 3];
        }
        [hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2]]
    }

    /// Binary STL: an 80-byte header, a triangle count and 50 bytes a
    /// triangle (normal, three corners, a spare u16).
    pub fn to_binary_stl(&self) -> Vec<u8> {
        let mut out = Vec::with_capacity(84 + self.triangles.len() * 50);
        let mut header = [b' '; 80];
        let label = b"binary STL written by meshconv (P1S app)";
        header[..label.len()].copy_from_slice(label);
        out.extend_from_slice(&header);
        out.extend_from_slice(&(self.triangles.len() as u32).to_le_bytes());
        for t in &self.triangles {
            let [a, b, c] = t.map(|i| self.vertices[i as usize]);
            let n = normal(a, b, c);
            for v in [n, a, b, c] {
                for x in v {
                    out.extend_from_slice(&x.to_le_bytes());
                }
            }
            out.extend_from_slice(&[0, 0]);
        }
        out
    }
}

fn normal(a: [f32; 3], b: [f32; 3], c: [f32; 3]) -> [f32; 3] {
    let u = [b[0] - a[0], b[1] - a[1], b[2] - a[2]];
    let v = [c[0] - a[0], c[1] - a[1], c[2] - a[2]];
    let n = [
        u[1] * v[2] - u[2] * v[1],
        u[2] * v[0] - u[0] * v[2],
        u[0] * v[1] - u[1] * v[0],
    ];
    let len = (n[0] * n[0] + n[1] * n[1] + n[2] * n[2]).sqrt();
    if len > 0.0 && len.is_finite() {
        [n[0] / len, n[1] / len, n[2] / len]
    } else {
        [0.0; 3]
    }
}

/// A glTF that comes out bigger than this when read as metres (2 m) was
/// almost certainly written in millimetres.
const GLTF_MM_GUESS_ABOVE_MM: f32 = 2000.0;

/// The P1S build volume, in millimetres.
pub const BUILD_VOLUME_MM: f32 = 256.0;

/// The result of a conversion.
#[derive(Debug, Clone, PartialEq)]
pub struct Converted {
    pub from: Format,
    pub stl: Vec<u8>,
    pub triangles: usize,
    /// Bounding box in millimetres, as the slicer will read it.
    pub size_mm: [f32; 3],
    /// What the conversion did, such as a unit change. For information.
    pub notes: Vec<String>,
    /// Reasons to look before printing: a size that looks like the wrong
    /// unit, or bigger than the build plate.
    pub warnings: Vec<String>,
}

/// Whether a file of this format should be converted before slicing. Binary
/// STL already is what we would write, so it goes to the slicer as it is.
pub fn needs_conversion(format: Format, bytes: &[u8]) -> bool {
    match format {
        Format::Stl => !stl::is_binary(bytes),
        Format::Obj => false,
        _ => true,
    }
}

/// Read `bytes` (named `name`) and write it as binary STL. `resolve` returns
/// a file next to it by relative path, for glTF files whose buffers are
/// separate `.bin` files in the same ZIP.
pub fn convert(name: &str, bytes: &[u8], resolve: &dyn Fn(&str) -> Option<Vec<u8>>) -> Result<Converted> {
    let format =
        Format::detect(name, bytes).ok_or_else(|| bad(format!("{name} isn't a model format this app can convert")))?;
    let (mut mesh, mut notes) = read(format, bytes, resolve)?;
    let dropped = mesh.drop_non_finite();
    if mesh.triangles.is_empty() {
        if dropped > 0 {
            return Err(bad(format!("{name} has coordinates that aren't numbers")));
        }
        return Err(Error::Empty(name.into()));
    }
    if dropped > 0 {
        notes.push(format!(
            "Left out {dropped} broken {} whose corners weren't numbers.",
            if dropped == 1 { "triangle" } else { "triangles" }
        ));
    }
    let size = mesh.size();
    let largest = size.iter().cloned().fold(0.0f32, f32::max);
    if !largest.is_finite() {
        return Err(bad(format!("{name} has coordinates that aren't numbers")));
    }
    let mut warnings = Vec::new();
    if largest < 2.0 {
        warnings.push(format!(
            "The model is only {} across. Its file may be in meters or inches; scale it up in the slicer if so.",
            mm(largest)
        ));
    } else if largest > BUILD_VOLUME_MM {
        warnings.push(format!(
            "The model is {} across, bigger than the 256 mm build plate. Scale it down or split it.",
            mm(largest)
        ));
    }
    Ok(Converted {
        from: format,
        stl: mesh.to_binary_stl(),
        triangles: mesh.triangles.len(),
        size_mm: size,
        notes,
        warnings,
    })
}

/// Read any supported format into one mesh in millimetres, with notes on
/// what was changed on the way.
fn read(format: Format, bytes: &[u8], resolve: &dyn Fn(&str) -> Option<Vec<u8>>) -> Result<(Mesh, Vec<String>)> {
    let mut notes = Vec::new();
    let mesh = match format {
        Format::Stl => stl::read(bytes)?,
        Format::Obj => obj::read(bytes)?,
        Format::Ply => ply::read(bytes)?,
        Format::Off => off::read(bytes)?,
        Format::Amf => {
            let (mesh, unit) = amf::read(bytes)?;
            if let Some(plural) = amf::unit_plural(&unit) {
                notes.push(format!("Converted from {plural} to millimeters."));
            }
            mesh
        }
        Format::Gltf | Format::Glb => {
            let mut mesh = gltf::read(bytes, format == Format::Glb, resolve)?;
            // glTF is metres by its specification, but many tools write the
            // millimetre numbers of a print straight in. Read as metres,
            // those come out tens of metres across; nothing printable is,
            // so take them as millimetres instead.
            if mesh.size().iter().cloned().fold(0.0f32, f32::max) > GLTF_MM_GUESS_ABOVE_MM {
                mesh.scale(0.001);
                notes.push(
                    "The glTF's numbers look like millimeters, not the meters glTF uses, so it wasn't scaled. It was turned Z up."
                        .into(),
                );
            } else {
                notes.push("glTF is in meters with Y up; scaled to millimeters and turned Z up.".into());
            }
            mesh
        }
    };
    Ok((mesh, notes))
}

/// Meshes bigger than this aren't drawn: a thumbnail isn't worth the time
/// and memory on an iPad.
pub const MAX_PREVIEW_TRIANGLES: usize = 4_000_000;

/// A square PNG picture of the model, for the library, or `None` when the
/// file can't be read or is too big to draw quickly.
pub fn preview_png(name: &str, bytes: &[u8], resolve: &dyn Fn(&str) -> Option<Vec<u8>>, size: u32) -> Option<Vec<u8>> {
    let format = Format::detect(name, bytes)?;
    let (mesh, _) = read(format, bytes, resolve).ok()?;
    if mesh.triangles.len() > MAX_PREVIEW_TRIANGLES {
        return None;
    }
    render::png(&mesh, size)
}

/// Whether to read a file as a 3MF (sliced or not): by name, or a ZIP no
/// other format claims.
fn is_3mf(name: &str, bytes: &[u8]) -> bool {
    name.trim().to_ascii_lowercase().ends_with(".3mf")
        || (bytes.starts_with(b"PK\x03\x04") && Format::from_name(name).is_none())
}

/// The model's shape for the 3D preview, simplified to at most `budget`
/// triangles. Reads every format this crate converts, OBJ, and 3MF, where
/// `plate` (from 1) picks a Bambu project's plate.
pub fn shape(
    name: &str,
    bytes: &[u8],
    plate: u32,
    resolve: &dyn Fn(&str) -> Option<Vec<u8>>,
    budget: usize,
) -> Result<Shape> {
    let mesh = if is_3mf(name, bytes) {
        three_mf::read(bytes, plate)?
    } else {
        let format =
            Format::detect(name, bytes).ok_or_else(|| bad(format!("{name} isn't a model format this app can show")))?;
        read(format, bytes, resolve)?.0
    };
    shape::prepare(&mesh, budget).ok_or_else(|| Error::Empty(name.into()))
}

fn mm(v: f32) -> String {
    if v < 10.0 {
        format!("{v:.2} mm")
    } else {
        format!("{v:.0} mm")
    }
}

#[cfg(test)]
mod tests;
