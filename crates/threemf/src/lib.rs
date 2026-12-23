//! Reading Bambu Studio / OrcaSlicer 3MF files.
//!
//! A *sliced* 3MF ("plate sliced file") carries `Metadata/plate_N.gcode` for
//! each sliced plate and `Metadata/slice_info.config` describing print time,
//! weight and the filaments each plate uses. That is what the printer can
//! start directly. An unsliced project has neither and must be sliced first.

use std::io::{Read, Seek};

use quick_xml::events::{BytesStart, Event};
use quick_xml::{Reader, XmlVersion};

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("not a 3MF (zip) file: {0}")]
    Zip(#[from] zip::result::ZipError),
    #[error("couldn't read the file: {0}")]
    Io(#[from] std::io::Error),
    #[error("slice_info.config is malformed: {0}")]
    Xml(String),
}

#[derive(Debug, Clone, PartialEq, Default)]
pub struct Filament {
    /// 1-based filament slot in the project.
    pub id: u32,
    pub material: String,
    /// `#RRGGBB` as written by the slicer.
    pub color: String,
    pub used_grams: Option<f32>,
    pub used_meters: Option<f32>,
    /// Bambu filament preset id, e.g. `GFA00` for PLA Basic.
    pub preset_id: Option<String>,
}

impl Filament {
    /// Colour as RGB bytes, if it parses.
    pub fn rgb(&self) -> Option<[u8; 3]> {
        parse_rgb(&self.color)
    }
}

/// One part on a plate, as Bambu Studio and OrcaSlicer label it in
/// `slice_info.config` (`identify_id`) and `Metadata/plate_N.json`.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct Part {
    /// The id the printer's `skip_objects` command takes.
    pub id: u64,
    pub name: String,
    /// Already skipped when the file was sliced.
    pub skipped: bool,
    /// Footprint on the bed in millimetres, `[x0, y0, x1, y1]`, from
    /// `plate_N.json`, when the slicer wrote one.
    pub bbox: Option<[f32; 4]>,
}

#[derive(Debug, Clone, PartialEq, Default)]
pub struct Plate {
    /// 1-based plate number, as used in `Metadata/plate_N.gcode`.
    pub index: u32,
    /// Whether the 3MF contains G-code for this plate.
    pub sliced: bool,
    pub print_seconds: Option<u32>,
    pub weight_grams: Option<f32>,
    pub filaments: Vec<Filament>,
    pub objects: Vec<String>,
    /// The plate's parts with the ids the printer knows them by, for
    /// skipping parts during a print. Empty when the slicer wrote no ids.
    pub parts: Vec<Part>,
    pub printer_model_id: Option<String>,
    pub nozzle_diameter: Option<String>,
    /// PNG preview (`Metadata/plate_N.png`), when present.
    pub thumbnail_png: Option<Vec<u8>>,
}

impl Plate {
    /// `Metadata/plate_N.gcode`, the `param` of the print command.
    pub fn gcode_path(&self) -> String {
        format!("Metadata/plate_{}.gcode", self.index)
    }
}

#[derive(Debug, Clone, PartialEq, Default)]
pub struct Project {
    pub plates: Vec<Plate>,
    /// Slicer that wrote the file, from the slice_info header.
    pub slicer: Option<String>,
}

impl Project {
    /// Plates the printer can start right away.
    pub fn sliced_plates(&self) -> impl Iterator<Item = &Plate> {
        self.plates.iter().filter(|p| p.sliced)
    }

    pub fn is_sliced(&self) -> bool {
        self.plates.iter().any(|p| p.sliced)
    }

    pub fn plate(&self, index: u32) -> Option<&Plate> {
        self.plates.iter().find(|p| p.index == index)
    }

    /// Read a 3MF from any seekable reader.
    pub fn read<R: Read + Seek>(reader: R) -> Result<Self, Error> {
        let mut zip = zip::ZipArchive::new(reader)?;
        let names: Vec<String> = zip
            .file_names()
            .filter_map(Result::ok)
            .map(|n| n.into_owned())
            .collect();

        let mut project = match read_entry(&mut zip, "Metadata/slice_info.config")? {
            Some(xml) => parse_slice_info(&String::from_utf8_lossy(&xml))?,
            None => Project::default(),
        };

        // Plates with G-code but no slice_info entry, and unsliced plates the
        // project still defines through thumbnails.
        for name in &names {
            if let Some(n) = plate_number(name, ".gcode") {
                if project.plate(n).is_none() {
                    project.plates.push(Plate {
                        index: n,
                        ..Default::default()
                    });
                }
            }
        }
        for plate in &mut project.plates {
            plate.sliced = names.iter().any(|n| *n == plate.gcode_path());
            plate.thumbnail_png = read_entry(&mut zip, &format!("Metadata/plate_{}.png", plate.index))?;
            if !plate.parts.is_empty() {
                if let Some(json) = read_entry(&mut zip, &format!("Metadata/plate_{}.json", plate.index))? {
                    apply_part_boxes(&mut plate.parts, &json);
                }
            }
        }
        if project.plates.is_empty() {
            // An unsliced project: list its plates from the preview images.
            let mut nums: Vec<u32> = names.iter().filter_map(|n| plate_number(n, ".png")).collect();
            nums.sort_unstable();
            nums.dedup();
            for n in nums {
                let thumbnail_png = read_entry(&mut zip, &format!("Metadata/plate_{n}.png"))?;
                project.plates.push(Plate {
                    index: n,
                    thumbnail_png,
                    ..Default::default()
                });
            }
        }
        project.plates.sort_by_key(|p| p.index);
        Ok(project)
    }

    pub fn from_bytes(bytes: &[u8]) -> Result<Self, Error> {
        Self::read(std::io::Cursor::new(bytes))
    }
}

/// A copy of a sliced 3MF with `png` as the picture of every sliced plate
/// (`Metadata/plate_N.png`, and the `_small` one when there is one). Used
/// when a slicer ran without a screen and wrote blank pictures. Every other
/// entry, the G-code and its checksum included, is copied byte for byte
/// without being unpacked.
pub fn with_plate_pictures(bytes: &[u8], png: &[u8]) -> Result<Vec<u8>, Error> {
    let project = Project::from_bytes(bytes)?;
    let plates: Vec<u32> = project.sliced_plates().map(|p| p.index).collect();
    let mut zip = zip::ZipArchive::new(std::io::Cursor::new(bytes))?;
    let mut out = zip::ZipWriter::new(std::io::Cursor::new(Vec::with_capacity(bytes.len() + png.len() * 2)));
    let mut smalls = Vec::new();
    for i in 0..zip.len() {
        let f = zip.by_index_raw(i)?;
        let name = f.name().unwrap_or_default().to_string();
        let picture = plate_number(&name, ".png")
            .map(|n| (n, false))
            .or_else(|| plate_number(&name, "_small.png").map(|n| (n, true)));
        match picture {
            Some((n, small)) if plates.contains(&n) => {
                if small {
                    smalls.push(n);
                }
            }
            _ => out.raw_copy_file(f)?,
        }
    }
    let stored = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
    for n in plates {
        out.start_file(format!("Metadata/plate_{n}.png"), stored)?;
        std::io::Write::write_all(&mut out, png)?;
        if smalls.contains(&n) {
            out.start_file(format!("Metadata/plate_{n}_small.png"), stored)?;
            std::io::Write::write_all(&mut out, png)?;
        }
    }
    Ok(out.finish()?.into_inner())
}

/// Most parts read from one plate. Real plates hold a few hundred at most.
pub const MAX_PARTS: usize = 4096;

/// Footprints from `plate_N.json`: `{"bbox_objects": [{"id": 101,
/// "name": "Cube", "bbox": [x0, y0, x1, y1]}, ...]}`. A damaged or
/// missing file leaves the parts without boxes.
fn apply_part_boxes(parts: &mut [Part], json: &[u8]) {
    let Ok(v) = serde_json::from_slice::<serde_json::Value>(json) else {
        return;
    };
    let Some(list) = v.get("bbox_objects").and_then(|b| b.as_array()) else {
        return;
    };
    for o in list {
        let Some(id) = o
            .get("id")
            .and_then(|i| i.as_u64().or_else(|| i.as_str().and_then(|s| s.parse().ok())))
        else {
            continue;
        };
        let Some(b) = o.get("bbox").and_then(|b| b.as_array()).filter(|b| b.len() == 4) else {
            continue;
        };
        let mut bbox = [0f32; 4];
        let mut ok = true;
        for (k, x) in b.iter().enumerate() {
            match x.as_f64() {
                Some(f) if f.is_finite() && f.abs() < 10_000.0 => bbox[k] = f as f32,
                _ => ok = false,
            }
        }
        if !ok || bbox[2] < bbox[0] || bbox[3] < bbox[1] {
            continue;
        }
        if let Some(p) = parts.iter_mut().find(|p| p.id == id) {
            p.bbox = Some(bbox);
        }
    }
}

/// `Metadata/plate_12.gcode` → 12 (for the given suffix).
fn plate_number(name: &str, suffix: &str) -> Option<u32> {
    name.strip_prefix("Metadata/plate_")?.strip_suffix(suffix)?.parse().ok()
}

/// Largest metadata entry or plate picture read into memory. Real ones are
/// a few hundred kilobytes; the cap stops a zip bomb.
pub const MAX_ENTRY: u64 = 64 * 1024 * 1024;

/// Highest filament slot honoured. Bambu Studio and OrcaSlicer allow far
/// fewer; a larger id in a damaged file would otherwise size a huge array.
pub const MAX_FILAMENT_SLOT: u32 = 64;

fn read_entry<R: Read + Seek>(zip: &mut zip::ZipArchive<R>, name: &str) -> Result<Option<Vec<u8>>, Error> {
    match zip.by_name(name) {
        Ok(f) => {
            let mut buf = Vec::with_capacity(f.size().min(16 * 1024 * 1024) as usize);
            let mut limited = f.take(MAX_ENTRY + 1);
            limited.read_to_end(&mut buf)?;
            if buf.len() as u64 > MAX_ENTRY {
                return Err(Error::Io(std::io::Error::new(
                    std::io::ErrorKind::InvalidData,
                    format!("{name} is larger than {} MB", MAX_ENTRY / (1024 * 1024)),
                )));
            }
            Ok(Some(buf))
        }
        Err(zip::result::ZipError::FileNotFound) => Ok(None),
        Err(e) => Err(e.into()),
    }
}

fn attr(e: &BytesStart, key: &str) -> Option<String> {
    e.attributes()
        .flatten()
        .find(|a| a.key.as_ref() == key)
        .and_then(|a| a.normalized_value(XmlVersion::Implicit1_0).ok().map(|v| v.into_owned()))
}

/// Read `Metadata/slice_info.config` on its own. Plates come without
/// thumbnails, and `sliced` is left false.
pub fn parse_slice_info(xml: &str) -> Result<Project, Error> {
    let mut reader = Reader::from_str(xml);
    let mut project = Project::default();
    let mut current: Option<Plate> = None;
    loop {
        match reader.read_event().map_err(|e| Error::Xml(e.to_string()))? {
            Event::Start(e) if e.name().as_ref() == "plate" => current = Some(Plate::default()),
            Event::End(e) if e.name().as_ref() == "plate" => {
                if let Some(p) = current.take() {
                    if p.index > 0 {
                        project.plates.push(p);
                    }
                }
            }
            Event::Start(e) | Event::Empty(e) => {
                let name = e.name();
                match (name.as_ref(), current.as_mut()) {
                    ("metadata", Some(p)) => {
                        let (Some(k), Some(v)) = (attr(&e, "key"), attr(&e, "value")) else {
                            continue;
                        };
                        match k.as_str() {
                            "index" => p.index = v.parse().unwrap_or(0),
                            "prediction" => p.print_seconds = v.parse().ok(),
                            "weight" => p.weight_grams = v.parse().ok(),
                            "printer_model_id" => p.printer_model_id = Some(v),
                            "nozzle_diameters" => p.nozzle_diameter = Some(v),
                            _ => {}
                        }
                    }
                    ("object", Some(p)) => {
                        let name = attr(&e, "name");
                        if let Some(id) = attr(&e, "identify_id").and_then(|v| v.trim().parse::<u64>().ok()) {
                            if p.parts.len() < MAX_PARTS && !p.parts.iter().any(|q| q.id == id) {
                                p.parts.push(Part {
                                    id,
                                    name: name.clone().unwrap_or_default(),
                                    skipped: attr(&e, "skipped").as_deref() == Some("true"),
                                    bbox: None,
                                });
                            }
                        }
                        if let Some(n) = name {
                            p.objects.push(n);
                        }
                    }
                    ("filament", Some(p)) => p.filaments.push(Filament {
                        id: attr(&e, "id").and_then(|v| v.parse().ok()).unwrap_or(0),
                        material: attr(&e, "type").unwrap_or_default(),
                        color: attr(&e, "color").unwrap_or_default(),
                        used_grams: attr(&e, "used_g").and_then(|v| v.parse().ok()),
                        used_meters: attr(&e, "used_m").and_then(|v| v.parse().ok()),
                        preset_id: attr(&e, "tray_info_idx").filter(|s| !s.is_empty()),
                    }),
                    ("header_item", None) if attr(&e, "key").as_deref() == Some("X-BBL-Client-Type") => {
                        project.slicer = attr(&e, "value");
                    }
                    _ => {}
                }
            }
            Event::Eof => break,
            _ => {}
        }
    }
    Ok(project)
}

/// A filament the printer has loaded, for matching against a plate.
#[derive(Debug, Clone, PartialEq)]
pub struct LoadedTray {
    /// Global tray index: AMS unit × 4 + slot, or 254 for the external spool.
    pub index: i32,
    pub material: String,
    /// `RRGGBB` or `RRGGBBAA` hex, with or without `#`.
    pub color: String,
}

/// The result of matching a plate's filaments to loaded trays.
#[derive(Debug, Clone, PartialEq)]
pub struct AmsMapping {
    /// Value for the print command's `ams_mapping`: one entry per project
    /// filament slot (1-based slot n at position n−1), −1 where unused.
    pub mapping: Vec<i32>,
    /// Filaments with no loaded tray of the same material.
    pub unmatched: Vec<Filament>,
}

impl AmsMapping {
    pub fn is_complete(&self) -> bool {
        self.unmatched.is_empty()
    }
}

/// Match each filament to a loaded tray of the same material, preferring the
/// closest colour and avoiding reusing a tray when another fits.
pub fn auto_ams_mapping(filaments: &[Filament], trays: &[LoadedTray]) -> AmsMapping {
    let slots = filaments
        .iter()
        .map(|f| f.id)
        .filter(|id| *id <= MAX_FILAMENT_SLOT)
        .max()
        .unwrap_or(0) as usize;
    let mut mapping = vec![-1; slots];
    let mut unmatched = Vec::new();
    let usable: Vec<&Filament> = filaments
        .iter()
        .filter(|f| (1..=MAX_FILAMENT_SLOT).contains(&f.id))
        .collect();
    unmatched.extend(
        filaments
            .iter()
            .filter(|f| !(1..=MAX_FILAMENT_SLOT).contains(&f.id))
            .cloned(),
    );

    // Each material is matched on its own: a PLA slot never takes PETG.
    let mut materials: Vec<String> = usable.iter().map(|f| f.material.to_ascii_lowercase()).collect();
    materials.sort();
    materials.dedup();
    for material in materials {
        let fs: Vec<&Filament> = usable
            .iter()
            .copied()
            .filter(|f| f.material.eq_ignore_ascii_case(&material))
            .collect();
        let ts: Vec<&LoadedTray> = trays
            .iter()
            .filter(|t| t.material.eq_ignore_ascii_case(&material))
            .collect();
        let cost = |f: &Filament, t: &LoadedTray| -> u64 {
            match (f.rgb(), parse_rgb(&t.color)) {
                (Some(a), Some(b)) => u64::from(color_distance(a, b)),
                _ => u64::from(u32::MAX / 2),
            }
        };
        // One tray per slot, chosen together so the total colour difference
        // is smallest; slots past the number of trays stay open for now.
        let chosen = assign(&fs, &ts, &cost);
        let mut used: Vec<usize> = chosen.iter().flatten().copied().collect();
        for (f, pick) in fs.iter().zip(&chosen) {
            let pick = pick.or_else(|| {
                // More slots than trays: a slot may share a tray already in
                // use, but only one of the same colour. Two different
                // colours from one tray would print as one colour.
                let best = used
                    .iter()
                    .copied()
                    .min_by_key(|&i| cost(f, ts[i]))
                    .filter(|&i| shares_colour(f, ts[i]));
                if let Some(i) = best {
                    used.push(i);
                }
                best
            });
            match pick {
                Some(i) => mapping[(f.id - 1) as usize] = ts[i].index,
                None => unmatched.push((*f).clone()),
            }
        }
    }
    unmatched.sort_by_key(|f| f.id);
    AmsMapping { mapping, unmatched }
}

/// Colours close enough to print from one tray (or not known, so they
/// can't be told apart).
fn shares_colour(f: &Filament, t: &LoadedTray) -> bool {
    /// About 16 steps in each of red, green and blue.
    const SAME: u32 = 3000;
    match (f.rgb(), parse_rgb(&t.color)) {
        (Some(a), Some(b)) => color_distance(a, b) <= SAME,
        _ => true,
    }
}

/// The tray for each filament (indexes into `ts`), at most one filament a
/// tray, matching as many as possible with the smallest total cost. Exact
/// for up to 17 trays (an AMS-full printer plus the external spool); above
/// that, closest first.
fn assign(fs: &[&Filament], ts: &[&LoadedTray], cost: &dyn Fn(&Filament, &LoadedTray) -> u64) -> Vec<Option<usize>> {
    let (n, t) = (fs.len(), ts.len());
    if n == 0 || t == 0 {
        return vec![None; n];
    }
    if t > 17 || n > 64 {
        let mut used = vec![false; t];
        return fs
            .iter()
            .map(|f| {
                let best = (0..t).filter(|&j| !used[j]).min_by_key(|&j| cost(f, ts[j]));
                if let Some(j) = best {
                    used[j] = true;
                }
                best
            })
            .collect();
    }
    // Leaving a filament without a tray costs more than any colour match,
    // so the most filaments get a tray first, then the closest colours.
    const LEAVE: u64 = 1 << 40;
    let states = 1usize << t;
    let mut best = vec![u64::MAX; states];
    best[0] = 0;
    // choice[i][mask]: tray taken by filament i on the way to mask, or t.
    let mut choice = vec![vec![t as u8; states]; n];
    for (i, f) in fs.iter().enumerate() {
        let mut next = vec![u64::MAX; states];
        for mask in 0..states {
            let here = best[mask];
            if here == u64::MAX {
                continue;
            }
            let left = here + LEAVE;
            if left < next[mask] {
                next[mask] = left;
                choice[i][mask] = t as u8;
            }
            for (j, tray) in ts.iter().enumerate() {
                if mask & (1 << j) == 0 {
                    let m = mask | (1 << j);
                    let c = here + cost(f, tray);
                    if c < next[m] {
                        next[m] = c;
                        choice[i][m] = j as u8;
                    }
                }
            }
        }
        best = next;
    }
    let (mut mask, _) = best.iter().enumerate().min_by_key(|(_, c)| **c).expect("states");
    let mut out = vec![None; n];
    for i in (0..n).rev() {
        let j = choice[i][mask] as usize;
        if j < t {
            out[i] = Some(j);
            mask &= !(1 << j);
        }
    }
    out
}

fn parse_rgb(s: &str) -> Option<[u8; 3]> {
    let h = s.trim().trim_start_matches('#');
    // Checking the bytes, not just the length, also keeps the slices below
    // on character boundaries for non-ASCII input.
    if h.len() < 6 || !h.as_bytes()[..6].iter().all(u8::is_ascii_hexdigit) {
        return None;
    }
    let b = |i: usize| u8::from_str_radix(&h[i..i + 2], 16).ok();
    Some([b(0)?, b(2)?, b(4)?])
}

/// Weighted RGB distance ("redmean"), cheap and close enough to perception.
fn color_distance(a: [u8; 3], b: [u8; 3]) -> u32 {
    let rmean = (u32::from(a[0]) + u32::from(b[0])) / 2;
    let dr = i32::from(a[0]) - i32::from(b[0]);
    let dg = i32::from(a[1]) - i32::from(b[1]);
    let db = i32::from(a[2]) - i32::from(b[2]);
    (((512 + rmean) * (dr * dr) as u32) >> 8) + 4 * (dg * dg) as u32 + (((767 - rmean) * (db * db) as u32) >> 8)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    const SLICE_INFO: &str = r##"<?xml version="1.0" encoding="UTF-8"?>
<config>
  <header>
    <header_item key="X-BBL-Client-Type" value="slicer"/>
    <header_item key="X-BBL-Client-Version" value="02.00.00.00"/>
  </header>
  <plate>
    <metadata key="index" value="1"/>
    <metadata key="printer_model_id" value="C12"/>
    <metadata key="nozzle_diameters" value="0.4"/>
    <metadata key="prediction" value="2380"/>
    <metadata key="weight" value="12.34"/>
    <object identify_id="101" name="Cube" skipped="false"/>
    <object identify_id="102" name="Benchy &amp; friend" skipped="false"/>
    <filament id="1" tray_info_idx="GFA00" type="PLA" color="#FFFFFF" used_m="3.21" used_g="9.58"/>
    <filament id="3" tray_info_idx="GFG99" type="PETG" color="#F95D73" used_m="1.0" used_g="2.76"/>
  </plate>
  <plate>
    <metadata key="index" value="2"/>
    <metadata key="prediction" value="600"/>
  </plate>
</config>"##;

    fn make_3mf(entries: &[(&str, &[u8])]) -> Vec<u8> {
        let mut buf = std::io::Cursor::new(Vec::new());
        {
            let mut z = zip::ZipWriter::new(&mut buf);
            let opts = zip::write::SimpleFileOptions::default();
            for (name, data) in entries {
                z.start_file(*name, opts).unwrap();
                z.write_all(data).unwrap();
            }
            z.finish().unwrap();
        }
        buf.into_inner()
    }

    #[test]
    fn reads_sliced_project() {
        let bytes = make_3mf(&[
            ("3D/3dmodel.model", b"<model/>"),
            ("Metadata/slice_info.config", SLICE_INFO.as_bytes()),
            ("Metadata/plate_1.gcode", b"G28\n"),
            ("Metadata/plate_1.png", b"\x89PNG fake"),
            (
                "Metadata/plate_1.json",
                br#"{"bbox_objects":[{"id":101,"name":"Cube","bbox":[10,20,30.5,40]},{"id":102,"bbox":[5,5,1,1]},{"id":999,"bbox":[0,0,1,1]}]}"#,
            ),
        ]);
        let p = Project::from_bytes(&bytes).unwrap();
        assert_eq!(p.slicer.as_deref(), Some("slicer"));
        assert_eq!(p.plates.len(), 2);
        let p1 = &p.plates[0];
        assert!(p1.sliced);
        assert_eq!(p1.print_seconds, Some(2380));
        assert_eq!(p1.weight_grams, Some(12.34));
        assert_eq!(p1.objects, vec!["Cube".to_string(), "Benchy & friend".to_string()]);
        assert_eq!(p1.parts.len(), 2);
        assert_eq!(p1.parts[0].id, 101);
        assert_eq!(p1.parts[1].name, "Benchy & friend");
        assert_eq!(p1.parts[0].bbox, Some([10.0, 20.0, 30.5, 40.0]));
        assert_eq!(p1.parts[1].bbox, None);
        assert_eq!(p1.filaments.len(), 2);
        assert_eq!(p1.filaments[1].material, "PETG");
        assert_eq!(p1.thumbnail_png.as_deref(), Some(&b"\x89PNG fake"[..]));
        assert_eq!(p1.gcode_path(), "Metadata/plate_1.gcode");
        assert!(!p.plates[1].sliced);
        assert_eq!(p.sliced_plates().count(), 1);
    }

    #[test]
    fn colours_with_non_ascii_bytes_dont_panic() {
        assert_eq!(parse_rgb("a€bcdef"), None);
        assert_eq!(parse_rgb("#é12345"), None);
        assert_eq!(parse_rgb("#00ae42"), Some([0, 0xAE, 0x42]));
    }

    #[test]
    fn huge_filament_ids_dont_allocate() {
        let f = Filament {
            id: u32::MAX,
            material: "PLA".into(),
            ..Default::default()
        };
        let t = LoadedTray {
            index: 0,
            material: "PLA".into(),
            color: String::new(),
        };
        let m = auto_ams_mapping(&[f], &[t]);
        assert!(m.mapping.is_empty());
        assert_eq!(m.unmatched.len(), 1);
    }

    #[test]
    fn oversized_entries_are_refused() {
        // A highly compressible picture that unpacks past the cap.
        let big = vec![0u8; (MAX_ENTRY + 10) as usize];
        let mut buf = std::io::Cursor::new(Vec::new());
        {
            let mut z = zip::ZipWriter::new(&mut buf);
            let o = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
            z.start_file("Metadata/plate_1.gcode", o).unwrap();
            z.write_all(b"G28").unwrap();
            z.start_file("Metadata/plate_1.png", o).unwrap();
            z.write_all(&big).unwrap();
            z.finish().unwrap();
        }
        assert!(Project::from_bytes(&buf.into_inner()).is_err());
    }

    #[test]
    fn unsliced_project_lists_plates_from_previews() {
        let bytes = make_3mf(&[
            ("3D/3dmodel.model", b"<model/>"),
            ("Metadata/plate_1.png", b"x"),
            ("Metadata/plate_2.png", b"y"),
        ]);
        let p = Project::from_bytes(&bytes).unwrap();
        assert!(!p.is_sliced());
        assert_eq!(p.plates.iter().map(|p| p.index).collect::<Vec<_>>(), vec![1, 2]);
    }

    #[test]
    fn gcode_without_slice_info() {
        let bytes = make_3mf(&[("Metadata/plate_3.gcode", b"G28")]);
        let p = Project::from_bytes(&bytes).unwrap();
        assert_eq!(p.plates.len(), 1);
        assert_eq!(p.plates[0].index, 3);
        assert!(p.plates[0].sliced);
    }

    #[test]
    fn not_a_zip() {
        assert!(Project::from_bytes(b"solid cube").is_err());
    }

    #[test]
    fn mapping_prefers_material_then_colour() {
        let filaments = vec![
            Filament {
                id: 1,
                material: "PLA".into(),
                color: "#FFFFFF".into(),
                ..Default::default()
            },
            Filament {
                id: 3,
                material: "PETG".into(),
                color: "#F95D73".into(),
                ..Default::default()
            },
        ];
        let trays = vec![
            LoadedTray {
                index: 0,
                material: "PLA".into(),
                color: "000000FF".into(),
            },
            LoadedTray {
                index: 1,
                material: "PLA".into(),
                color: "FAFAFAFF".into(),
            },
            LoadedTray {
                index: 2,
                material: "PETG".into(),
                color: "F95D73FF".into(),
            },
        ];
        let m = auto_ams_mapping(&filaments, &trays);
        assert_eq!(m.mapping, vec![1, -1, 2]);
        assert!(m.is_complete());

        let m = auto_ams_mapping(&filaments, &trays[..2]);
        assert_eq!(m.mapping, vec![1, -1, -1]);
        assert_eq!(m.unmatched.len(), 1);
    }

    #[test]
    fn mapping_avoids_reusing_a_tray() {
        let filaments = vec![
            Filament {
                id: 1,
                material: "PLA".into(),
                color: "#FFFFFF".into(),
                ..Default::default()
            },
            Filament {
                id: 2,
                material: "PLA".into(),
                color: "#FEFEFE".into(),
                ..Default::default()
            },
        ];
        let trays = vec![
            LoadedTray {
                index: 0,
                material: "PLA".into(),
                color: "FFFFFF".into(),
            },
            LoadedTray {
                index: 1,
                material: "PLA".into(),
                color: "FF0000".into(),
            },
        ];
        assert_eq!(auto_ams_mapping(&filaments, &trays).mapping, vec![0, 1]);
    }

    fn fil(id: u32, color: &str) -> Filament {
        Filament {
            id,
            material: "PLA".into(),
            color: color.into(),
            ..Default::default()
        }
    }

    fn tray(index: i32, color: &str) -> LoadedTray {
        LoadedTray {
            index,
            material: "PLA".into(),
            color: color.into(),
        }
    }

    #[test]
    fn mapping_finds_the_best_match_for_every_colour_together() {
        // Taking the closest tray for slot 1 first would give its white to
        // the off-white and leave pure white the grey.
        let filaments = [fil(1, "#F0F0F0"), fil(2, "#FFFFFF")];
        let trays = [tray(0, "FFFFFF"), tray(1, "E0E0E0")];
        assert_eq!(auto_ams_mapping(&filaments, &trays).mapping, vec![1, 0]);
    }

    #[test]
    fn two_different_colours_and_one_tray_is_not_silently_one_colour() {
        let filaments = [fil(1, "#FFFFFF"), fil(2, "#000000")];
        let m = auto_ams_mapping(&filaments, &[tray(0, "FFFFFF")]);
        assert_eq!(m.mapping[0], 0);
        assert_eq!(m.mapping[1], -1, "black isn't printed in white");
        assert_eq!(m.unmatched.len(), 1);
        assert!(!m.is_complete());
    }

    #[test]
    fn two_slots_of_the_same_colour_can_share_a_tray() {
        let filaments = [fil(1, "#FFFFFF"), fil(2, "#FEFEFE")];
        let m = auto_ams_mapping(&filaments, &[tray(0, "FFFFFF")]);
        assert_eq!(m.mapping, vec![0, 0]);
        assert!(m.is_complete());
    }

    #[test]
    fn a_one_colour_model_prints_in_whatever_matching_material_is_loaded() {
        let m = auto_ams_mapping(&[fil(1, "#FFFFFF")], &[tray(3, "FF0000")]);
        assert_eq!(m.mapping, vec![3]);
    }

    #[test]
    fn sixteen_colours_on_sixteen_trays_map_one_to_one() {
        let colours: Vec<String> = (0..16)
            .map(|i| format!("#{:02X}{:02X}{:02X}", i * 16, 255 - i * 16, i * 8))
            .collect();
        let filaments: Vec<Filament> = colours.iter().enumerate().map(|(i, c)| fil(i as u32 + 1, c)).collect();
        // Loaded in reverse order.
        let trays: Vec<LoadedTray> = colours
            .iter()
            .rev()
            .enumerate()
            .map(|(i, c)| tray(i as i32, &c[1..]))
            .collect();
        let m = auto_ams_mapping(&filaments, &trays);
        assert!(m.is_complete());
        let expected: Vec<i32> = (0..16).rev().collect();
        assert_eq!(m.mapping, expected);
    }

    #[test]
    fn plate_pictures_are_replaced_and_the_rest_copied() {
        let bytes = make_3mf(&[
            ("Metadata/plate_1.gcode", b"G28\n"),
            ("Metadata/plate_1.gcode.md5", b"abc"),
            ("Metadata/plate_1.png", b"blank"),
            ("Metadata/plate_1_small.png", b"blank"),
            ("Metadata/pick_1.png", b"pick"),
        ]);
        let out = with_plate_pictures(&bytes, b"\x89PNG new").unwrap();
        let p = Project::from_bytes(&out).unwrap();
        assert_eq!(p.plates[0].thumbnail_png.as_deref(), Some(&b"\x89PNG new"[..]));
        let mut z = zip::ZipArchive::new(std::io::Cursor::new(out)).unwrap();
        let mut read = |n: &str| {
            let mut s = Vec::new();
            z.by_name(n).unwrap().read_to_end(&mut s).unwrap();
            s
        };
        assert_eq!(read("Metadata/plate_1.gcode"), b"G28\n");
        assert_eq!(read("Metadata/plate_1_small.png"), b"\x89PNG new");
        assert_eq!(read("Metadata/pick_1.png"), b"pick");
    }
}
