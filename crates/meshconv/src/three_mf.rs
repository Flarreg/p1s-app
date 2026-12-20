//! The shape inside a 3MF, for the 3D preview.
//!
//! Reads the 3MF core mesh (`<vertex>`, `<triangle>`), components that point
//! into other model files (the production extension Bambu Studio and
//! OrcaSlicer use, with one `3D/Objects/*.model` per object), and build item
//! transforms, so every object sits where it will print.
//!
//! Bambu projects list each plate's objects in `Metadata/model_settings.config`,
//! and mark modifiers, negative parts and support blockers there; only the
//! chosen plate's objects and their real parts are read. A sliced file with
//! only G-code in it has no shape, and gives `Error::Empty`.

use std::collections::{HashMap, HashSet};
use std::io::{Cursor, Read};

use quick_xml::events::{BytesStart, Event};
use quick_xml::{Reader, XmlVersion};

use crate::{bad, Error, Mesh, Result, MAX_TRIANGLES};

/// Biggest uncompressed model file we read.
const MAX_PART: u64 = 512 * 1024 * 1024;
/// Components nest; deeper than this is a loop or a broken file.
const MAX_DEPTH: usize = 16;
/// Most objects placed in all. An object can list the same component many
/// times at every level, which multiplies within the depth limit; a forged
/// file could otherwise keep the preview busy for ever.
const MAX_PLACEMENTS: usize = 1_000_000;

/// A 3x4 affine transform as 3MF writes it: `m00 m01 m02 m10 m11 m12 m20 m21
/// m22 m30 m31 m32`, applied to row vectors (`p' = [x y z 1] * M`).
type Transform = [f32; 12];

const IDENTITY: Transform = [1., 0., 0., 0., 1., 0., 0., 0., 1., 0., 0., 0.];

fn parse_transform(text: &str) -> Option<Transform> {
    let mut m = [0f32; 12];
    let mut it = text.split_ascii_whitespace();
    for slot in &mut m {
        *slot = it.next()?.parse().ok()?;
    }
    m.iter().all(|v| v.is_finite()).then_some(m)
}

fn apply(m: &Transform, v: [f32; 3]) -> [f32; 3] {
    [
        v[0] * m[0] + v[1] * m[3] + v[2] * m[6] + m[9],
        v[0] * m[1] + v[1] * m[4] + v[2] * m[7] + m[10],
        v[0] * m[2] + v[1] * m[5] + v[2] * m[8] + m[11],
    ]
}

/// `a` then `b`.
fn then(a: &Transform, b: &Transform) -> Transform {
    let row = |r: [f32; 3], w: f32| -> [f32; 3] {
        [
            r[0] * b[0] + r[1] * b[3] + r[2] * b[6] + w * b[9],
            r[0] * b[1] + r[1] * b[4] + r[2] * b[7] + w * b[10],
            r[0] * b[2] + r[1] * b[5] + r[2] * b[8] + w * b[11],
        ]
    };
    let r0 = row([a[0], a[1], a[2]], 0.0);
    let r1 = row([a[3], a[4], a[5]], 0.0);
    let r2 = row([a[6], a[7], a[8]], 0.0);
    let r3 = row([a[9], a[10], a[11]], 1.0);
    [
        r0[0], r0[1], r0[2], r1[0], r1[1], r1[2], r2[0], r2[1], r2[2], r3[0], r3[1], r3[2],
    ]
}

struct Component {
    path: Option<String>,
    object: u32,
    transform: Transform,
}

#[derive(Default)]
struct Object {
    mesh: Mesh,
    components: Vec<Component>,
}

struct Item {
    object: u32,
    path: Option<String>,
    transform: Transform,
}

#[derive(Default)]
struct ModelFile {
    objects: HashMap<u32, Object>,
    items: Vec<Item>,
}

fn attr(e: &BytesStart<'_>, name: &str) -> Option<String> {
    e.attributes()
        .flatten()
        .find(|a| a.key.local_name().as_ref() == name)
        .and_then(|a| a.normalized_value(XmlVersion::Implicit1_0).ok().map(|v| v.into_owned()))
}

/// A number attribute, parsed from the raw bytes without copying: a big
/// model has millions of these.
fn num<T: std::str::FromStr>(e: &BytesStart<'_>, name: &str) -> Option<T> {
    let a = e.attributes().flatten().find(|a| a.key.local_name().as_ref() == name)?;
    a.value.trim().parse().ok()
}

/// Three number attributes read in one pass over the element's attributes
/// (vertices and triangles are most of a 3MF, millions of elements, and
/// looking each name up separately walks the list three times).
fn three<T>(e: &BytesStart<'_>, names: [&str; 3], parse: impl Fn(&str) -> Option<T>) -> Option<[T; 3]> {
    let mut out: [Option<T>; 3] = [None, None, None];
    for a in e.attributes().flatten() {
        let key = a.key.local_name();
        let Some(k) = names.iter().position(|n| *n == key.as_ref()) else {
            continue;
        };
        if out[k].is_none() {
            out[k] = parse(a.value.trim());
        }
    }
    let [Some(a), Some(b), Some(c)] = out else { return None };
    Some([a, b, c])
}

/// The quick path for `<vertex>` and `<triangle>`, which are nearly all of
/// a big 3MF: the three values straight from the tag's attribute text,
/// without the general attribute reader's copies and duplicate checks.
/// `None` (an entity, odd quoting, a missing name) sends the element to the
/// general reader, so the result never differs from it.
fn raw_three<'a>(raw: &'a [u8], names: [&[u8]; 3]) -> Option<[&'a [u8]; 3]> {
    let mut out: [Option<&[u8]>; 3] = [None, None, None];
    let n = raw.len();
    let mut i = 0;
    loop {
        while i < n && raw[i].is_ascii_whitespace() {
            i += 1;
        }
        if i >= n || raw[i] == b'/' {
            break;
        }
        let start = i;
        while i < n && raw[i] != b'=' && !raw[i].is_ascii_whitespace() {
            i += 1;
        }
        let key = &raw[start..i];
        while i < n && raw[i].is_ascii_whitespace() {
            i += 1;
        }
        if i >= n || raw[i] != b'=' {
            return None;
        }
        i += 1;
        while i < n && raw[i].is_ascii_whitespace() {
            i += 1;
        }
        let quote = *raw.get(i)?;
        if quote != b'"' && quote != b'\'' {
            return None;
        }
        i += 1;
        let value_start = i;
        while i < n && raw[i] != quote {
            i += 1;
        }
        if i >= n {
            return None;
        }
        let value = &raw[value_start..i];
        i += 1;
        if value.contains(&b'&') {
            return None;
        }
        let local = key.rsplit(|&c| c == b':').next().unwrap_or(key);
        if let Some(k) = names.iter().position(|name| *name == local) {
            if out[k].is_none() {
                out[k] = Some(value);
            }
        }
    }
    let [Some(a), Some(b), Some(c)] = out else { return None };
    Some([a, b, c])
}

fn fast_vertex(e: &BytesStart<'_>) -> Option<[f32; 3]> {
    let [x, y, z] = raw_three(e.attributes_raw().as_bytes(), [b"x", b"y", b"z"])?;
    Some([
        crate::num::f32_bytes(x)?,
        crate::num::f32_bytes(y)?,
        crate::num::f32_bytes(z)?,
    ])
}

fn fast_triangle(e: &BytesStart<'_>) -> Option<[u32; 3]> {
    let [a, b, c] = raw_three(e.attributes_raw().as_bytes(), [b"v1", b"v2", b"v3"])?;
    Some([
        crate::num::u32_bytes(a)?,
        crate::num::u32_bytes(b)?,
        crate::num::u32_bytes(c)?,
    ])
}

/// Zip entry names have no leading slash; 3MF paths do.
fn entry(path: &str) -> String {
    path.trim_start_matches('/').to_string()
}

fn parse_model(xml: &[u8]) -> Result<ModelFile> {
    let mut reader = Reader::from_reader(xml);
    let mut buf = Vec::new();
    let mut file = ModelFile::default();
    let mut current: Option<(u32, Object)> = None;
    let mut triangles = 0usize;
    loop {
        let event = reader
            .read_event_into(&mut buf)
            .map_err(|e| bad(format!("the 3MF model is damaged: {e}")))?;
        match event {
            Event::Start(e) | Event::Empty(e) => match e.local_name().as_ref() {
                "object" => {
                    let id = num(&e, "id").ok_or_else(|| bad("a 3MF object has no id"))?;
                    current = Some((id, Object::default()));
                }
                "vertex" => {
                    if let Some((_, o)) = &mut current {
                        let v = fast_vertex(&e)
                            .or_else(|| three(&e, ["x", "y", "z"], crate::num::f32))
                            .ok_or_else(|| bad("a 3MF vertex isn't three numbers"))?;
                        o.mesh.vertices.push(v);
                    }
                }
                "triangle" => {
                    if let Some((_, o)) = &mut current {
                        let [a, b, c] = fast_triangle(&e)
                            .or_else(|| three(&e, ["v1", "v2", "v3"], |s| s.parse::<u32>().ok()))
                            .ok_or_else(|| bad("a 3MF triangle isn't three vertex numbers"))?;
                        triangles += 1;
                        if triangles > MAX_TRIANGLES {
                            return Err(Error::TooBig("the 3MF model".into()));
                        }
                        o.mesh.add_polygon(&[a, b, c])?;
                    }
                }
                "component" => {
                    if let (Some((_, o)), Some(object)) = (&mut current, num(&e, "objectid")) {
                        o.components.push(Component {
                            path: attr(&e, "path").map(|p| entry(&p)),
                            object,
                            transform: attr(&e, "transform")
                                .and_then(|t| parse_transform(&t))
                                .unwrap_or(IDENTITY),
                        });
                    }
                }
                "item" => {
                    let printable = attr(&e, "printable").is_none_or(|p| p.trim() != "0");
                    if let (true, Some(object)) = (printable, num(&e, "objectid")) {
                        file.items.push(Item {
                            object,
                            path: attr(&e, "path").map(|p| entry(&p)),
                            transform: attr(&e, "transform")
                                .and_then(|t| parse_transform(&t))
                                .unwrap_or(IDENTITY),
                        });
                    }
                }
                _ => {}
            },
            Event::End(e) if e.local_name().as_ref() == "object" => {
                if let Some((id, o)) = current.take() {
                    file.objects.insert(id, o);
                }
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }
    Ok(file)
}

/// What `Metadata/model_settings.config` says about plates and parts.
#[derive(Default)]
struct Settings {
    /// Plate number to the build objects on it.
    plates: HashMap<u32, HashSet<u32>>,
    /// (build object, component object) pairs that aren't printed solid:
    /// modifiers, negative volumes, support blockers and enforcers.
    not_printed: HashSet<(u32, u32)>,
}

fn parse_settings(xml: &[u8]) -> Settings {
    let mut reader = Reader::from_reader(xml);
    let mut buf = Vec::new();
    let mut s = Settings::default();
    let mut object: Option<u32> = None;
    let mut plate: Option<u32> = None;
    let mut plate_objects = HashSet::new();
    let mut in_instance = false;
    while let Ok(event) = reader.read_event_into(&mut buf) {
        match event {
            Event::Start(e) | Event::Empty(e) => match e.local_name().as_ref() {
                "object" => object = num(&e, "id"),
                "part" => {
                    let subtype = attr(&e, "subtype").unwrap_or_default();
                    if let (Some(o), Some(p)) = (object, num(&e, "id")) {
                        if !subtype.is_empty() && subtype != "normal_part" {
                            s.not_printed.insert((o, p));
                        }
                    }
                }
                "plate" => {
                    plate = None;
                    plate_objects.clear();
                }
                "model_instance" => in_instance = true,
                "metadata" => {
                    let key = attr(&e, "key").unwrap_or_default();
                    let value = attr(&e, "value").and_then(|v| v.trim().parse::<u32>().ok());
                    match (key.as_str(), value) {
                        ("plater_id", Some(v)) if !in_instance => plate = Some(v),
                        ("object_id", Some(v)) if in_instance => {
                            plate_objects.insert(v);
                        }
                        _ => {}
                    }
                }
                _ => {}
            },
            Event::End(e) => match e.local_name().as_ref() {
                "object" => object = None,
                "model_instance" => in_instance = false,
                "plate" => {
                    if let Some(p) = plate.take() {
                        s.plates.insert(p, std::mem::take(&mut plate_objects));
                    }
                }
                _ => {}
            },
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }
    s
}

struct Package {
    zip: zip::ZipArchive<Cursor<Vec<u8>>>,
    files: HashMap<String, ModelFile>,
    placements: usize,
}

impl Package {
    fn read_entry(&mut self, name: &str) -> Option<Vec<u8>> {
        let mut f = self.zip.by_name(name).ok()?;
        let mut buf = Vec::new();
        (&mut f).take(MAX_PART + 1).read_to_end(&mut buf).ok()?;
        (buf.len() as u64 <= MAX_PART).then_some(buf)
    }

    fn load(&mut self, path: &str) -> Result<()> {
        if self.files.contains_key(path) {
            return Ok(());
        }
        let xml = self
            .read_entry(path)
            .ok_or_else(|| bad(format!("the 3MF is missing {path}")))?;
        let file = parse_model(&xml)?;
        self.files.insert(path.to_string(), file);
        Ok(())
    }

    /// Add object `id` from model file `path`, moved by `transform`.
    /// `root` is the build object it belongs to, for skipping modifiers.
    #[allow(clippy::too_many_arguments)]
    fn add(
        &mut self,
        out: &mut Mesh,
        path: &str,
        id: u32,
        transform: &Transform,
        root: u32,
        skip: &HashSet<(u32, u32)>,
        depth: usize,
    ) -> Result<()> {
        if depth > MAX_DEPTH {
            return Err(bad("the 3MF's objects refer to each other in a loop"));
        }
        self.placements += 1;
        if self.placements > MAX_PLACEMENTS {
            return Err(Error::TooBig("the 3MF model".into()));
        }
        self.load(path)?;
        let file = &self.files[path];
        let Some(object) = file.objects.get(&id) else {
            return Err(bad(format!("the 3MF refers to object {id}, which isn't there")));
        };
        if !object.mesh.triangles.is_empty() {
            if out.triangles.len() + object.mesh.triangles.len() > MAX_TRIANGLES {
                return Err(Error::TooBig("the 3MF model".into()));
            }
            let base = out.vertices.len() as u32;
            out.vertices
                .extend(object.mesh.vertices.iter().map(|&v| apply(transform, v)));
            out.triangles.extend(
                object
                    .mesh
                    .triangles
                    .iter()
                    .map(|t| [t[0] + base, t[1] + base, t[2] + base]),
            );
        }
        let components: Vec<(String, u32, Transform)> = object
            .components
            .iter()
            .filter(|c| depth > 0 || !skip.contains(&(root, c.object)))
            .map(|c| {
                (
                    c.path.clone().unwrap_or_else(|| path.to_string()),
                    c.object,
                    then(&c.transform, transform),
                )
            })
            .collect();
        for (p, o, t) in components {
            self.add(out, &p, o, &t, root, skip, depth + 1)?;
        }
        Ok(())
    }
}

/// The root model file named in `_rels/.rels`.
fn root_path(rels: Option<&[u8]>) -> String {
    let fallback = "3D/3dmodel.model".to_string();
    let Some(xml) = rels else { return fallback };
    let mut reader = Reader::from_reader(xml);
    let mut buf = Vec::new();
    while let Ok(event) = reader.read_event_into(&mut buf) {
        match event {
            Event::Start(e) | Event::Empty(e) if e.local_name().as_ref() == "Relationship" => {
                let kind = attr(&e, "Type").unwrap_or_default();
                if kind.ends_with("/3dmodel") {
                    if let Some(t) = attr(&e, "Target") {
                        return entry(&t);
                    }
                }
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }
    fallback
}

/// The printed shape of plate `plate` (from 1), in millimetres and build
/// plate coordinates. A file without plates, or a plate it doesn't list,
/// gives every printable object.
pub fn read(bytes: &[u8], plate: u32) -> Result<Mesh> {
    let zip = zip::ZipArchive::new(Cursor::new(bytes.to_vec())).map_err(|e| bad(format!("damaged 3MF: {e}")))?;
    let mut pkg = Package {
        zip,
        files: HashMap::new(),
        placements: 0,
    };
    let rels = pkg.read_entry("_rels/.rels");
    let root = root_path(rels.as_deref());
    if pkg.zip.by_name(&root).is_err() {
        // Sliced with "only G-code": nothing to show.
        return Err(Error::Empty("the 3MF".into()));
    }
    pkg.load(&root)?;
    let settings = pkg
        .read_entry("Metadata/model_settings.config")
        .map(|x| parse_settings(&x))
        .unwrap_or_default();
    let on_plate = settings.plates.get(&plate).filter(|s| !s.is_empty());
    let items: Vec<(String, u32, Transform)> = pkg.files[&root]
        .items
        .iter()
        .filter(|i| on_plate.is_none_or(|s| s.contains(&i.object)))
        .map(|i| (i.path.clone().unwrap_or_else(|| root.clone()), i.object, i.transform))
        .collect();
    let mut mesh = Mesh::default();
    for (path, object, transform) in items {
        pkg.add(&mut mesh, &path, object, &transform, object, &settings.not_printed, 0)?;
    }
    if mesh.triangles.is_empty() {
        return Err(Error::Empty("the 3MF".into()));
    }
    Ok(mesh)
}

#[cfg(test)]
mod fast_path_tests {
    use super::*;

    #[test]
    fn raw_three_reads_what_the_general_reader_reads() {
        assert_eq!(
            raw_three(br#" x="1" y = '2.5' z="-3e1" "#, [b"x", b"y", b"z"]),
            Some([&b"1"[..], &b"2.5"[..], &b"-3e1"[..]])
        );
        // Prefixed names, extra attributes and the empty-tag slash.
        assert_eq!(
            raw_three(br#"p:v1="4" v2="5" pid="1" v3="6" /"#, [b"v1", b"v2", b"v3"]),
            Some([&b"4"[..], &b"5"[..], &b"6"[..]])
        );
        // Anything unusual goes to the general reader.
        assert_eq!(raw_three(br#"x="1&#48;" y="2" z="3""#, [b"x", b"y", b"z"]), None);
        assert_eq!(raw_three(br#"x="1" y="2""#, [b"x", b"y", b"z"]), None);
        assert_eq!(raw_three(br#"x=1 y="2" z="3""#, [b"x", b"y", b"z"]), None);
    }

    #[test]
    fn fast_and_general_paths_agree_on_a_model() {
        let xml = br#"<model><resources><object id="1"><mesh><vertices>
            <vertex x="0" y="0" z="0"/><vertex x="1.5" y="0" z="0"/><vertex x="0" y='2' z="0"/>
            </vertices><triangles><triangle v1="0" v2="1" v3="2"/></triangles></mesh></object>
            </resources><build><item objectid="1"/></build></model>"#;
        let file = parse_model(xml).unwrap();
        let mesh = &file.objects[&1].mesh;
        assert_eq!(mesh.vertices, vec![[0.0, 0.0, 0.0], [1.5, 0.0, 0.0], [0.0, 2.0, 0.0]]);
        assert_eq!(mesh.triangles.len(), 1);
        // Entities were never read as numbers; the fallback keeps that.
        let odd = br#"<model><resources><object id="1"><mesh><vertices><vertex x="&#50;" y="0" z="0"/></vertices></mesh></object></resources></model>"#;
        assert!(parse_model(odd).is_err());
    }
}
