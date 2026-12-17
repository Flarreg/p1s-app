//! Turn whatever a site gave us into a `.gcode.3mf` a P1S can print.

use crate::files::{self, FileKind};
use crate::slicer::SliceServer;
use crate::{Error, Result};

/// Bambu's id for the P1S in a sliced 3MF (`printer_model_id` in
/// `Metadata/slice_info.config`).
pub const P1S_MODEL_ID: &str = "C12";

/// Plate pictures drawn for sliced meshes: the size Bambu Studio writes.
const PICTURE_SIZE: u32 = 512;

/// Bambu printer ids as Bambu Studio writes them, for messages.
pub fn printer_name(model_id: &str) -> Option<&'static str> {
    Some(match model_id {
        "C11" => "P1P",
        "C12" => "P1S",
        "BL-P001" => "X1 Carbon",
        "BL-P002" => "X1",
        "C13" => "X1E",
        "N1" => "A1 mini",
        "N2S" => "A1",
        _ => return None,
    })
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Warning {
    /// Sliced for another printer. The P1P shares the P1S's motion system and
    /// bed, so its files usually print fine; anything else may not.
    OtherPrinter { model_id: String, name: Option<String> },
    /// The file doesn't say which printer it was sliced for.
    UnknownPrinter,
    /// A converted model whose size looks wrong: too small (probably drawn
    /// in metres or inches) or bigger than the build plate.
    Size(String),
}

impl Warning {
    pub fn message(&self) -> String {
        match self {
            Warning::OtherPrinter { model_id, name } => {
                let who = name
                    .as_deref()
                    .map_or_else(|| format!("printer {model_id}"), |n| format!("a {n}"));
                if model_id == "C11" {
                    format!("This file was sliced for {who}. It usually prints fine on a P1S, but check it.")
                } else {
                    format!(
                        "This file was sliced for {who}, not a P1S. Printing it could crash the nozzle or overheat."
                    )
                }
            }
            Warning::UnknownPrinter => {
                "The file doesn't say which printer it was sliced for. Only print it if you know it was made for a P1S."
                    .into()
            }
            Warning::Size(text) => text.clone(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Stage {
    Downloading,
    Unpacking,
    /// PLY, OFF, AMF, glTF or GLB being turned into an STL on the device.
    Converting,
    Slicing,
    Checking,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Prepared {
    /// Name for the library, without extensions.
    pub name: String,
    /// The `.gcode.3mf`.
    pub bytes: Vec<u8>,
    /// The file inside the download that was used.
    pub picked_file: String,
    /// It went through the slice server.
    pub sliced_by_server: bool,
    /// The format it was converted from ("PLY", "glTF", ...), if it was.
    pub converted_from: Option<String>,
    /// What the conversion did, such as a unit change. For information.
    pub notes: Vec<String>,
    pub warnings: Vec<Warning>,
}

/// Make `bytes` (downloaded as `name`) printable: unpack an archive, pick
/// the best file, convert it to STL if the slicer can't read it, slice it if
/// it isn't sliced yet, and check which printer it's for.
pub fn prepare(
    name: &str,
    bytes: Vec<u8>,
    slicer: Option<&SliceServer>,
    stage: &mut dyn FnMut(Stage),
) -> Result<Prepared> {
    let (mut picked, mut bytes) = (clean_file_name(name), bytes);
    let mut kind = FileKind::sniff(&picked, &bytes);
    // Other files from the same archive, for a glTF that points to a `.bin`.
    let mut siblings: Vec<files::Entry> = Vec::new();
    if kind == FileKind::Archive {
        stage(Stage::Unpacking);
        let entries = files::unpack(&picked, &bytes).map_err(Error::NotPrintable)?;
        let best = files::pick_best(&entries, |e| e.name.as_str())
            .ok_or_else(|| {
                Error::NotPrintable(format!(
                    "{picked} has no 3D model inside (it looks for {})",
                    files::SUPPORTED
                ))
            })?
            .clone();
        picked = best.name;
        bytes = best.bytes;
        kind = FileKind::sniff(&picked, &bytes);
        siblings = entries;
    }

    // PLY, OFF, AMF, glTF and GLB become an STL here, on the device. STL,
    // OBJ and STEP go to the slicer as they are.
    let mut send_as = picked.clone();
    let mut converted_from = None;
    let mut notes = Vec::new();
    let mut warnings = Vec::new();
    if kind == FileKind::Mesh {
        if let Some(format) = meshconv::Format::detect(&picked, &bytes) {
            if format != meshconv::Format::Stl && meshconv::needs_conversion(format, &bytes) {
                stage(Stage::Converting);
                let resolve = |uri: &str| {
                    let want = uri.rsplit('/').next().unwrap_or(uri);
                    siblings
                        .iter()
                        .find(|e| e.name.eq_ignore_ascii_case(want))
                        .map(|e| e.bytes.clone())
                };
                let c = meshconv::convert(&picked, &bytes, &resolve)
                    .map_err(|e| Error::NotPrintable(format!("couldn't convert {picked}: {e}")))?;
                send_as = format!("{}.stl", stem(&picked));
                converted_from = Some(c.from.to_string());
                notes = c.notes;
                warnings.extend(c.warnings.into_iter().map(Warning::Size));
                bytes = c.stl;
            }
        }
    }
    drop(siblings);

    let mut sliced_by_server = false;
    match kind {
        FileKind::SlicedProject => {}
        FileKind::Project | FileKind::Mesh => {
            let Some(server) = slicer else {
                return Err(Error::NeedsSlicer {
                    file: picked.clone(),
                    kind: match (&converted_from, kind) {
                        (Some(from), _) => format!("a {from} model (converted to STL)"),
                        (None, FileKind::Mesh) => "a mesh".into(),
                        _ => "an unsliced 3MF".into(),
                    },
                });
            };
            // A slicer without a screen writes blank plate pictures, so keep
            // one to put back: the project's own, or a drawing of the mesh.
            let picture = match kind {
                FileKind::Mesh => meshconv::preview_png(&send_as, &bytes, &|_| None, PICTURE_SIZE),
                _ => threemf::Project::from_bytes(&bytes)
                    .ok()
                    .and_then(|p| p.plates.into_iter().find_map(|plate| plate.thumbnail_png)),
            };
            stage(Stage::Slicing);
            bytes = server.slice(&send_as, bytes)?;
            if FileKind::sniff("out.gcode.3mf", &bytes) != FileKind::SlicedProject {
                return Err(Error::Slicer("the slice server didn't send back a sliced 3MF".into()));
            }
            if let Some(png) = picture {
                // A picture is nice to have, never a reason to fail.
                if let Ok(with) = threemf::with_plate_pictures(&bytes, &png) {
                    bytes = with;
                }
            }
            sliced_by_server = true;
        }
        FileKind::Gcode => {
            return Err(Error::NotPrintable(format!(
                "{picked} is plain G-code, probably for another printer. A P1S needs a sliced 3MF"
            )))
        }
        FileKind::Archive | FileKind::Other => {
            return Err(Error::NotPrintable(files::refusal(&picked, &bytes).unwrap_or_else(
                || {
                    format!(
                        "{picked} isn't a 3D model this app can print (it takes {})",
                        files::SUPPORTED
                    )
                },
            )))
        }
    }

    stage(Stage::Checking);
    let project = threemf::Project::from_bytes(&bytes)?;
    warnings.extend(printer_warnings(&project));
    Ok(Prepared {
        name: display_name(&picked),
        bytes,
        picked_file: picked,
        sliced_by_server,
        converted_from,
        notes,
        warnings,
    })
}

/// "Part.v2.glb" → "Part.v2".
fn stem(file: &str) -> &str {
    file.rsplit_once('.').map_or(file, |(s, _)| s)
}

/// Warnings for a sliced project that isn't clearly for a P1S.
pub fn printer_warnings(project: &threemf::Project) -> Vec<Warning> {
    let mut ids: Vec<&str> = project
        .sliced_plates()
        .filter_map(|p| p.printer_model_id.as_deref())
        .collect();
    ids.sort_unstable();
    ids.dedup();
    if ids.is_empty() {
        return vec![Warning::UnknownPrinter];
    }
    ids.into_iter()
        .filter(|id| *id != P1S_MODEL_ID)
        .map(|id| Warning::OtherPrinter {
            model_id: id.to_string(),
            name: printer_name(id).map(str::to_string),
        })
        .collect()
}

fn clean_file_name(name: &str) -> String {
    let base = name.rsplit(['/', '\\']).next().unwrap_or(name).trim();
    let base: String = base.chars().filter(|c| !c.is_control()).take(160).collect();
    if base.is_empty() {
        "download".into()
    } else {
        base
    }
}

/// "Cable_clip_v2.gcode.3mf" → "Cable clip v2".
pub fn display_name(file: &str) -> String {
    let mut s = file.to_string();
    for ext in [
        ".gcode.3mf",
        ".3mf",
        ".stl",
        ".obj",
        ".step",
        ".stp",
        ".ply",
        ".off",
        ".amf",
        ".gltf",
        ".glb",
        ".zip",
        ".tar.gz",
        ".tgz",
        ".tar",
        ".gz",
    ] {
        if s.to_ascii_lowercase().ends_with(ext) {
            s.truncate(s.len() - ext.len());
            break;
        }
    }
    let s = s.replace('_', " ");
    let s = s.split_whitespace().collect::<Vec<_>>().join(" ");
    if s.is_empty() {
        "Model".into()
    } else {
        s
    }
}
