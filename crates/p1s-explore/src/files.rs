//! What a downloaded file is, and which one to print.

use std::io::{Cursor, Read};

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum FileKind {
    /// `.gcode.3mf`, or a `.3mf` that turns out to hold G-code: ready to print.
    SlicedProject,
    /// `.3mf` without G-code: has to be sliced.
    Project,
    /// STL, OBJ, STEP: has to be sliced.
    Mesh,
    /// ZIP: look inside.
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
        if n.ends_with(".gcode.3mf") {
            Self::SlicedProject
        } else if n.ends_with(".3mf") {
            Self::Project
        } else if [".stl", ".obj", ".step", ".stp"].iter().any(|e| n.ends_with(e)) {
            Self::Mesh
        } else if n.ends_with(".zip") {
            Self::Archive
        } else if n.ends_with(".gcode") || n.ends_with(".bgcode") || n.ends_with(".gco") {
            Self::Gcode
        } else {
            Self::Other
        }
    }

    /// Kind from the bytes, for a 3MF or ZIP (both are ZIP files).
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
            Self::Other if is_zip => Self::Archive,
            Self::Other if looks_like_stl(bytes) => Self::Mesh,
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

fn looks_like_stl(bytes: &[u8]) -> bool {
    if bytes.len() >= 84 && !bytes.starts_with(b"solid") {
        let n = u32::from_le_bytes([bytes[80], bytes[81], bytes[82], bytes[83]]) as usize;
        return n > 0 && bytes.len() == 84 + n * 50;
    }
    let head = &bytes[..bytes.len().min(512)];
    head.starts_with(b"solid") && head.windows(5).any(|w| w == b"facet")
}

/// Pick the file to print from a list of names: sliced 3MF, then 3MF, then a
/// mesh, then an archive. Among equals, prefer names with "p1s", then
/// "bambu", then the first.
pub fn pick_best<T>(files: &[T], name: impl Fn(&T) -> &str) -> Option<&T> {
    files
        .iter()
        .enumerate()
        .filter(|(_, f)| FileKind::from_name(name(f)).printable())
        .min_by_key(|(i, f)| {
            let n = name(f).to_ascii_lowercase();
            let hint = if n.contains("p1s") {
                0
            } else if n.contains("bambu") || n.contains("p1p") || n.contains("x1") {
                1
            } else {
                2
            };
            (FileKind::from_name(name(f)).rank(), hint, *i)
        })
        .map(|(_, f)| f)
}

/// One file taken out of a download.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub name: String,
    pub bytes: Vec<u8>,
}

/// Biggest single file we take out of a ZIP, and the most we read in total.
const MAX_ENTRY: u64 = 512 * 1024 * 1024;
const MAX_TOTAL: u64 = 1024 * 1024 * 1024;

/// Take the printable files out of a ZIP (one level, no nested ZIPs).
/// Folders, hidden files and macOS resource forks are skipped.
pub fn unpack(bytes: &[u8]) -> Result<Vec<Entry>, String> {
    let mut zip = zip::ZipArchive::new(Cursor::new(bytes)).map_err(|e| format!("not a ZIP file: {e}"))?;
    let mut out = Vec::new();
    let mut total = 0u64;
    for i in 0..zip.len() {
        let mut f = zip.by_index(i).map_err(|e| format!("damaged ZIP: {e}"))?;
        if f.is_dir() {
            continue;
        }
        let path = f.name().map_err(|e| format!("damaged ZIP: {e}"))?.replace('\\', "/");
        let base = path.rsplit('/').next().unwrap_or(&path).to_string();
        if path.starts_with("__MACOSX/") || base.starts_with('.') || base.is_empty() {
            continue;
        }
        let kind = FileKind::from_name(&base);
        if !matches!(kind, FileKind::SlicedProject | FileKind::Project | FileKind::Mesh) {
            continue;
        }
        if f.size() > MAX_ENTRY || total + f.size() > MAX_TOTAL {
            return Err(format!("{base} is too big to unpack on the iPad"));
        }
        let mut buf = Vec::with_capacity(f.size() as usize);
        // `take` guards against a size field that lies.
        (&mut f)
            .take(MAX_ENTRY + 1)
            .read_to_end(&mut buf)
            .map_err(|e| format!("damaged ZIP entry {base}: {e}"))?;
        if buf.len() as u64 > MAX_ENTRY {
            return Err(format!("{base} is too big to unpack on the iPad"));
        }
        total += buf.len() as u64;
        out.push(Entry { name: base, bytes: buf });
    }
    Ok(out)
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
        // A ".3mf" that isn't a ZIP is not a project.
        assert_eq!(FileKind::sniff("x.3mf", b"<html>"), FileKind::Other);
    }
}
