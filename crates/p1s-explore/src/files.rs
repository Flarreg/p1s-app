//! What a downloaded file is, and which one to print.

use std::io::{Cursor, Read};

/// What the app takes, for messages.
pub const SUPPORTED: &str =
    "3MF, STL, OBJ, STEP, PLY, OFF, AMF, glTF and GLB, or a ZIP, TAR or GZ with one of them inside";

/// Meshes the slicer reads as they are.
const NATIVE_MESHES: [&str; 4] = [".stl", ".obj", ".step", ".stp"];
/// Meshes the app converts to STL first (see the `meshconv` crate).
const CONVERTED_MESHES: [&str; 5] = [".ply", ".off", ".amf", ".gltf", ".glb"];
const ARCHIVES: [&str; 5] = [".zip", ".tar", ".tgz", ".tar.gz", ".gz"];

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum FileKind {
    /// `.gcode.3mf`, or a `.3mf` that turns out to hold G-code: ready to print.
    SlicedProject,
    /// `.3mf` without G-code: has to be sliced.
    Project,
    /// STL, OBJ, STEP, or PLY, OFF, AMF, glTF, GLB (converted to STL first):
    /// has to be sliced.
    Mesh,
    /// ZIP, TAR or GZ: look inside.
    Archive,
    /// Plain `.gcode` / `.bgcode`. A P1S prints G-code from a 3MF only, and
    /// G-code sliced for another printer can damage it, so these are refused.
    Gcode,
    Other,
}

impl FileKind {
    /// Kind from the file name alone. A `.3mf` may still turn out sliced.
    pub fn from_name(name: &str) -> Self {
        let n = name.trim().to_ascii_lowercase();
        let ends = |list: &[&str]| list.iter().any(|e| n.ends_with(e));
        if n.ends_with(".gcode.3mf") {
            Self::SlicedProject
        } else if n.ends_with(".3mf") {
            Self::Project
        } else if ends(&NATIVE_MESHES) || ends(&CONVERTED_MESHES) {
            Self::Mesh
        } else if n.ends_with(".gcode") || n.ends_with(".bgcode") || n.ends_with(".gco") || n.ends_with(".gcode.gz") {
            Self::Gcode
        } else if ends(&ARCHIVES) {
            Self::Archive
        } else {
            Self::Other
        }
    }

    /// Kind from the bytes as well, for a 3MF (a ZIP inside), an archive, or
    /// a download whose name says nothing.
    pub fn sniff(name: &str, bytes: &[u8]) -> Self {
        let by_name = Self::from_name(name);
        let is_zip = bytes.starts_with(b"PK\x03\x04");
        match by_name {
            Self::Project | Self::SlicedProject if is_zip => match threemf::Project::from_bytes(bytes) {
                Ok(p) if p.is_sliced() => Self::SlicedProject,
                Ok(_) => Self::Project,
                Err(_) => Self::Other,
            },
            Self::Project | Self::SlicedProject => Self::Other,
            Self::Other if is_zip || is_gzip(bytes) || is_tar(bytes) => Self::Archive,
            Self::Other if meshconv::Format::sniff(bytes).is_some() => Self::Mesh,
            k => k,
        }
    }

    /// Whether this kind can end up printed (directly or after slicing).
    pub fn printable(self) -> bool {
        matches!(self, Self::SlicedProject | Self::Project | Self::Mesh | Self::Archive)
    }

    /// Lower is better: what to print first when a model offers several files.
    fn rank(self) -> u8 {
        match self {
            Self::SlicedProject => 0,
            Self::Project => 1,
            Self::Mesh => 2,
            Self::Archive => 3,
            Self::Gcode => 8,
            Self::Other => 9,
        }
    }
}

/// A mesh the app has to convert before slicing (PLY, OFF, AMF, glTF, GLB).
pub fn is_converted_mesh(name: &str) -> bool {
    let n = name.trim().to_ascii_lowercase();
    CONVERTED_MESHES.iter().any(|e| n.ends_with(e))
}

fn is_gzip(bytes: &[u8]) -> bool {
    bytes.starts_with(&[0x1f, 0x8b])
}

fn is_tar(bytes: &[u8]) -> bool {
    bytes.len() >= 512 && &bytes[257..262] == b"ustar"
}

/// Why a file can't be opened at all, when there's something more useful to
/// say than "not a 3D model": archives the iPad can't open, and model
/// formats that need exporting first.
pub fn refusal(name: &str, bytes: &[u8]) -> Option<String> {
    let n = name.trim().to_ascii_lowercase();
    let ext = n.rsplit('.').next().unwrap_or("");
    if bytes.starts_with(&[0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]) || ext == "7z" {
        return Some(format!(
            "{name} is a 7-Zip archive, which the iPad can't open. Download the ZIP version, or unpack it on a computer and send the STL or 3MF"
        ));
    }
    if bytes.starts_with(b"Rar!\x1a\x07") || ext == "rar" {
        return Some(format!(
            "{name} is a RAR archive, which the iPad can't open. Download the ZIP version, or unpack it on a computer and send the STL or 3MF"
        ));
    }
    let app = match ext {
        "fbx" => "FBX",
        "usdz" | "usd" | "usda" | "usdc" => "USD",
        "blend" => "Blender",
        "dae" => "Collada",
        "3ds" | "max" => "3ds Max",
        "c4d" => "Cinema 4D",
        "skp" => "SketchUp",
        "f3d" | "f3z" => "Fusion",
        "sldprt" | "sldasm" => "SolidWorks",
        "ipt" | "iam" => "Inventor",
        "x_t" | "x_b" => "Parasolid",
        "iges" | "igs" => "IGES",
        "x3d" | "wrl" | "vrml" => "X3D/VRML",
        "scad" => "OpenSCAD",
        "ma" | "mb" => "Maya",
        _ => return None,
    };
    Some(format!(
        "{name} is a {app} file. Export it as STL, 3MF or STEP from the app that made it, then send that"
    ))
}

/// Which printer a file's name says it was made for, as far as the name
/// tells. Whole words only: "x10_scale" isn't an X1.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum NamedFor {
    /// Names the P1S.
    P1s,
    /// Another Bambu printer with the same motion system and bed (P1P, X1),
    /// or just "bambu".
    Sibling,
    /// No printer named.
    Unnamed,
    /// A printer whose files can hurt a P1S: an A1 (a bed slinger), an H2,
    /// or another brand.
    Other,
}

fn named_for(name: &str) -> NamedFor {
    let lower = name.to_ascii_lowercase();
    let words: Vec<&str> = lower
        .split(|c: char| !c.is_ascii_alphanumeric())
        .filter(|w| !w.is_empty())
        .collect();
    let has = |w: &str| words.contains(&w);
    // "A1 mini" splits in two; "a1mini" and "a1m" don't.
    let pair = |a: &str, b: &str| words.windows(2).any(|p| p[0] == a && p[1] == b);
    if has("p1s") {
        return NamedFor::P1s;
    }
    const OTHER: &[&str] = &[
        "a1",
        "a1m",
        "a1mini",
        "h2d",
        "h2s",
        "h2c",
        "ender",
        "ender3",
        "prusa",
        "mk3",
        "mk3s",
        "mk4",
        "mk4s",
        "voron",
        "creality",
        "elegoo",
        "anycubic",
        "kobra",
        "neptune",
        "sovol",
        "qidi",
        "flashforge",
        "ultimaker",
    ];
    let other = OTHER.iter().any(|w| has(w)) || pair("a1", "mini");
    let sibling = ["p1p", "p1", "x1", "x1c", "x1e", "bambu", "bambulab"]
        .iter()
        .any(|w| has(w));
    match (sibling, other) {
        (true, false) => NamedFor::Sibling,
        (false, true) => NamedFor::Other,
        // Both or neither: the name doesn't settle it.
        _ => NamedFor::Unnamed,
    }
}

/// Pick the file to print from a list of names: sliced 3MF, then 3MF, then a
/// mesh the slicer reads directly, then one that needs converting, then an
/// archive. A sliced 3MF whose name says it's for another kind of printer
/// (an A1, an H2D, another brand) comes after the files the slicer can
/// make into one for a P1S. Among equals, prefer names with "p1s", then a
/// Bambu printer with the same motion system, then no printer named, then
/// another printer, then the first.
pub fn pick_best<T>(files: &[T], name: impl Fn(&T) -> &str) -> Option<&T> {
    files
        .iter()
        .enumerate()
        .filter(|(_, f)| FileKind::from_name(name(f)).printable())
        .min_by_key(|(i, f)| {
            let n = name(f);
            let kind = FileKind::from_name(n);
            let made_for = named_for(n);
            let rank = match (kind, made_for) {
                // After a plain mesh, before an archive.
                (FileKind::SlicedProject, NamedFor::Other) => FileKind::Mesh.rank() * 2 + 1,
                _ => kind.rank() * 2,
            };
            let converted = u8::from(is_converted_mesh(n));
            (rank, converted, made_for, *i)
        })
        .map(|(_, f)| f)
}

/// One file taken out of a download.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub name: String,
    pub bytes: Vec<u8>,
}

/// Biggest single file we take out of an archive, and the most we read in
/// total, nested archives included.
const MAX_ENTRY: u64 = 512 * 1024 * 1024;
const MAX_TOTAL: u64 = 1024 * 1024 * 1024;
/// An archive inside an archive is opened; one inside that is not.
const MAX_DEPTH: u8 = 2;

/// Take the printable files out of a ZIP, TAR, TAR.GZ or GZ, opening
/// archives found inside once more. Keeps 3MF and mesh files, plus `.bin`
/// files that a glTF may point to. Folders, hidden files and macOS resource
/// forks are skipped.
pub fn unpack(name: &str, bytes: &[u8]) -> Result<Vec<Entry>, String> {
    let mut u = Unpacker::default();
    u.archive(name, bytes, 1)?;
    Ok(u.out)
}

#[derive(Default)]
struct Unpacker {
    out: Vec<Entry>,
    total: u64,
}

impl Unpacker {
    fn archive(&mut self, name: &str, bytes: &[u8], depth: u8) -> Result<(), String> {
        if bytes.starts_with(b"PK\x03\x04") || bytes.starts_with(b"PK\x05\x06") {
            self.zip(bytes, depth)
        } else if is_gzip(bytes) {
            let data = self.read_limited(name, flate2::read::GzDecoder::new(bytes))?;
            if is_tar(&data) {
                self.tar(&data, depth)
            } else {
                // A single gzipped file: "part.stl.gz" holds "part.stl".
                let lower = name.to_ascii_lowercase();
                let inner = if lower.ends_with(".tgz") {
                    format!("{}.tar", &name[..name.len() - 4])
                } else if lower.ends_with(".gz") {
                    name[..name.len() - 3].to_string()
                } else {
                    name.to_string()
                };
                self.file(&inner, data, depth)
            }
        } else if is_tar(bytes) {
            self.tar(bytes, depth)
        } else if let Some(why) = refusal(name, bytes) {
            Err(why)
        } else {
            Err(format!("{name} isn't a ZIP, TAR or GZ file the app can open"))
        }
    }

    /// One file found in an archive: keep it, open it, or skip it.
    fn file(&mut self, path: &str, bytes: Vec<u8>, depth: u8) -> Result<(), String> {
        let path = path.replace('\\', "/");
        let base = path.rsplit('/').next().unwrap_or(&path).to_string();
        if path.starts_with("__MACOSX/") || path.contains("/__MACOSX/") || base.starts_with('.') || base.is_empty() {
            return Ok(());
        }
        match FileKind::from_name(&base) {
            FileKind::SlicedProject | FileKind::Project | FileKind::Mesh => {}
            FileKind::Archive if depth < MAX_DEPTH => {
                // A broken archive inside is skipped, not fatal: the outer
                // one may still hold a good file.
                let _ = self.archive(&base, &bytes, depth + 1);
                return Ok(());
            }
            _ if base.to_ascii_lowercase().ends_with(".bin") => {}
            _ => return Ok(()),
        }
        self.out.push(Entry { name: base, bytes });
        Ok(())
    }

    fn wanted(name: &str) -> bool {
        let base = name.rsplit(['/', '\\']).next().unwrap_or(name);
        !base.starts_with('.')
            && (FileKind::from_name(base) != FileKind::Other || base.to_ascii_lowercase().ends_with(".bin"))
            && FileKind::from_name(base) != FileKind::Gcode
    }

    /// Read at most `MAX_ENTRY` bytes, counting them against `MAX_TOTAL`.
    fn read_limited(&mut self, name: &str, r: impl Read) -> Result<Vec<u8>, String> {
        let mut buf = Vec::new();
        // `take` guards against sizes that lie and decompression bombs.
        r.take(MAX_ENTRY + 1)
            .read_to_end(&mut buf)
            .map_err(|e| format!("damaged archive entry {name}: {e}"))?;
        if buf.len() as u64 > MAX_ENTRY || self.total + buf.len() as u64 > MAX_TOTAL {
            return Err(format!("{name} is too big to unpack on the iPad"));
        }
        self.total += buf.len() as u64;
        Ok(buf)
    }

    fn zip(&mut self, bytes: &[u8], depth: u8) -> Result<(), String> {
        let mut zip = zip::ZipArchive::new(Cursor::new(bytes)).map_err(|e| format!("not a ZIP file: {e}"))?;
        for i in 0..zip.len() {
            let f = zip.by_index(i).map_err(|e| format!("damaged ZIP: {e}"))?;
            if f.is_dir() {
                continue;
            }
            let path = f.name().map_err(|e| format!("damaged ZIP: {e}"))?.to_string();
            if !Self::wanted(&path) {
                continue;
            }
            if f.size() > MAX_ENTRY || self.total + f.size() > MAX_TOTAL {
                return Err(format!("{path} is too big to unpack on the iPad"));
            }
            let data = self.read_limited(&path, f)?;
            self.file(&path, data, depth)?;
        }
        Ok(())
    }

    /// POSIX ustar, with GNU long names and pax `path` records.
    fn tar(&mut self, bytes: &[u8], depth: u8) -> Result<(), String> {
        let mut at = 0usize;
        let mut long_name: Option<String> = None;
        while at + 512 <= bytes.len() {
            let h = &bytes[at..at + 512];
            if h.iter().all(|&b| b == 0) {
                break;
            }
            let size = tar_size(&h[124..136]).ok_or("damaged TAR file: bad size field")?;
            if size > MAX_ENTRY {
                return Err("a file in the TAR is too big to unpack on the iPad".into());
            }
            let start = at + 512;
            let end = start
                .checked_add(size as usize)
                .filter(|&e| e <= bytes.len())
                .ok_or("damaged TAR file: it ends early")?;
            let data = &bytes[start..end];
            let mut name = tar_str(&h[0..100]);
            if &h[257..262] == b"ustar" {
                let prefix = tar_str(&h[345..500]);
                if !prefix.is_empty() {
                    name = format!("{prefix}/{name}");
                }
            }
            match h[156] {
                b'L' => long_name = Some(tar_str(data)),
                b'x' => long_name = pax_path(data).or(long_name),
                b'0' | 0 => {
                    let name = long_name.take().unwrap_or(name);
                    if Self::wanted(&name) {
                        if self.total + size > MAX_TOTAL {
                            return Err(format!("{name} is too big to unpack on the iPad"));
                        }
                        self.total += size;
                        self.file(&name, data.to_vec(), depth)?;
                    }
                }
                _ => long_name = None,
            }
            at = start + (size as usize).div_ceil(512) * 512;
        }
        Ok(())
    }
}

fn tar_str(field: &[u8]) -> String {
    let end = field.iter().position(|&b| b == 0).unwrap_or(field.len());
    String::from_utf8_lossy(&field[..end]).trim().to_string()
}

fn tar_size(field: &[u8]) -> Option<u64> {
    if field[0] & 0x80 != 0 {
        // Base-256 size: only used for files over 8 GB, far past our limit.
        return Some(u64::MAX);
    }
    let s = tar_str(field);
    if s.is_empty() {
        return Some(0);
    }
    u64::from_str_radix(s.trim(), 8).ok()
}

/// The `path` from a pax extended header ("27 path=some/long/name.stl\n").
fn pax_path(data: &[u8]) -> Option<String> {
    String::from_utf8_lossy(data).lines().find_map(|l| {
        l.split_once(' ')
            .and_then(|(_, kv)| kv.strip_prefix("path="))
            .map(str::to_string)
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn kinds_from_names() {
        assert_eq!(FileKind::from_name("Benchy.gcode.3mf"), FileKind::SlicedProject);
        assert_eq!(FileKind::from_name("benchy.3MF"), FileKind::Project);
        assert_eq!(FileKind::from_name("part.STL"), FileKind::Mesh);
        assert_eq!(FileKind::from_name("part.step"), FileKind::Mesh);
        assert_eq!(FileKind::from_name("all.zip"), FileKind::Archive);
        assert_eq!(FileKind::from_name("mk4.bgcode"), FileKind::Gcode);
        assert_eq!(FileKind::from_name("readme.pdf"), FileKind::Other);
        assert!(!FileKind::Gcode.printable());
    }

    #[test]
    fn picks_sliced_then_project_then_mesh() {
        let names = [
            "readme.txt",
            "part.stl",
            "part.3mf",
            "part_P1S.gcode.3mf",
            "part_mk4.gcode",
        ];
        assert_eq!(pick_best(&names, |n| n), Some(&"part_P1S.gcode.3mf"));
        let names = ["a.stl", "b_bambu.stl", "c.zip"];
        assert_eq!(pick_best(&names, |n| n), Some(&"b_bambu.stl"));
        let names = ["mk4.gcode", "notes.pdf"];
        assert_eq!(pick_best(&names, |n| n), None);
    }

    #[test]
    fn sniffs_stl_without_extension() {
        let mut binary = vec![0u8; 80];
        binary.extend_from_slice(&1u32.to_le_bytes());
        binary.extend_from_slice(&[0u8; 50]);
        assert_eq!(FileKind::sniff("download", &binary), FileKind::Mesh);
        assert_eq!(
            FileKind::sniff("download", b"solid x\n facet normal 0 0 1\n"),
            FileKind::Mesh
        );
        assert_eq!(FileKind::sniff("download", b"<html>"), FileKind::Other);
        assert_eq!(FileKind::sniff("download", b"ply\nformat ascii 1.0\n"), FileKind::Mesh);
        assert_eq!(FileKind::sniff("download", &[0x1f, 0x8b, 8, 0]), FileKind::Archive);
        // A ".3mf" that isn't a ZIP is not a project.
        assert_eq!(FileKind::sniff("x.3mf", b"<html>"), FileKind::Other);
    }
}

#[cfg(test)]
mod pick_tests {
    use super::*;

    /// File lists like the ones model sites offer, and the file that should
    /// be printed. The old picker got 6 of these 11 right.
    const CASES: &[(&[&str], &str)] = &[
        (&["Benchy_A1mini.gcode.3mf", "Benchy.3mf", "Benchy.stl"], "Benchy.3mf"),
        (
            &["clip_X1C_0.4.gcode.3mf", "clip_P1S_0.4.gcode.3mf"],
            "clip_P1S_0.4.gcode.3mf",
        ),
        (&["vase_a1.gcode.3mf", "vase.stl"], "vase.stl"),
        (&["Box.stl", "Box_P1S_PLA.gcode.3mf"], "Box_P1S_PLA.gcode.3mf"),
        (&["holder_bambu_x1.3mf", "holder.stl"], "holder_bambu_x1.3mf"),
        (&["stand_prusa_mk4.3mf", "stand.3mf"], "stand.3mf"),
        (&["part_ender3.stl", "part.stl"], "part.stl"),
        (
            &["fan_duct_h2d.gcode.3mf", "fan_duct_p1p.gcode.3mf"],
            "fan_duct_p1p.gcode.3mf",
        ),
        (&["hook_x10_scale.stl", "hook_bambu.stl"], "hook_bambu.stl"),
        (&["toy.gcode", "toy.3mf"], "toy.3mf"),
        (&["Lamp_A1.gcode.3mf"], "Lamp_A1.gcode.3mf"),
        (&["mini_vase.gcode.3mf", "mini_vase.stl"], "mini_vase.gcode.3mf"),
    ];

    #[test]
    fn picks_the_file_made_for_this_printer() {
        for (files, want) in CASES {
            assert_eq!(pick_best(files, |n| n).copied(), Some(*want), "{files:?}");
        }
    }

    #[test]
    fn printer_names_are_whole_words() {
        assert_eq!(named_for("Benchy_A1_mini.3mf"), NamedFor::Other);
        assert_eq!(named_for("Benchy A1mini.3mf"), NamedFor::Other);
        assert_eq!(named_for("hook_x10_scale.stl"), NamedFor::Unnamed);
        assert_eq!(named_for("cap_X1C.gcode.3mf"), NamedFor::Sibling);
        assert_eq!(named_for("cap-p1s-petg.gcode.3mf"), NamedFor::P1s);
        assert_eq!(named_for("Bambu vs Prusa test.stl"), NamedFor::Unnamed);
    }
}
