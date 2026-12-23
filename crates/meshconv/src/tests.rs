use super::*;

fn none(_: &str) -> Option<Vec<u8>> {
    None
}

/// Parse binary STL back into triangles, for checking output.
fn stl_triangles(stl: &[u8]) -> Vec<[[f32; 3]; 3]> {
    let n = u32::from_le_bytes(stl[80..84].try_into().unwrap()) as usize;
    assert_eq!(stl.len(), 84 + n * 50);
    (0..n)
        .map(|t| {
            let f = |k: usize| {
                let o = 84 + t * 50 + 12 + k * 4;
                f32::from_le_bytes(stl[o..o + 4].try_into().unwrap())
            };
            [[f(0), f(1), f(2)], [f(3), f(4), f(5)], [f(6), f(7), f(8)]]
        })
        .collect()
}

const CUBE_PLY_ASCII: &str = "ply
format ascii 1.0
comment a 20 mm cube
element vertex 8
property float x
property float y
property float z
property uchar red
element face 6
property list uchar int vertex_indices
end_header
0 0 0 255
20 0 0 255
20 20 0 255
0 20 0 255
0 0 20 255
20 0 20 255
20 20 20 255
0 20 20 255
4 0 3 2 1
4 4 5 6 7
4 0 1 5 4
4 1 2 6 5
4 2 3 7 6
4 3 0 4 7
";

#[test]
fn ply_ascii_quads_become_triangles() {
    let c = convert("cube.ply", CUBE_PLY_ASCII.as_bytes(), &none).unwrap();
    assert_eq!(c.from, Format::Ply);
    assert_eq!(c.triangles, 12);
    assert_eq!(c.size_mm, [20.0, 20.0, 20.0]);
    assert!(
        c.notes.is_empty() && c.warnings.is_empty(),
        "{:?} {:?}",
        c.notes,
        c.warnings
    );
    assert_eq!(stl_triangles(&c.stl).len(), 12);
}

fn binary_ply(little: bool) -> Vec<u8> {
    let order = if little {
        "binary_little_endian"
    } else {
        "binary_big_endian"
    };
    let mut out = format!(
        "ply\nformat {order} 1.0\nelement vertex 3\nproperty double x\nproperty double y\nproperty double z\nproperty float nx\n\
         element face 1\nproperty uchar flags\nproperty list uchar uint vertex_indices\n\
         element extra 2\nproperty list ushort short junk\nend_header\n"
    )
    .into_bytes();
    let f64b = |v: f64| if little { v.to_le_bytes() } else { v.to_be_bytes() };
    let f32b = |v: f32| if little { v.to_le_bytes() } else { v.to_be_bytes() };
    let u32b = |v: u32| if little { v.to_le_bytes() } else { v.to_be_bytes() };
    for v in [[0.0, 0.0, 0.0], [10.0, 0.0, 0.0], [0.0, 10.0, 0.0]] {
        for c in v {
            out.extend_from_slice(&f64b(c));
        }
        out.extend_from_slice(&f32b(1.0));
    }
    out.push(7); // flags
    out.push(3);
    for i in [0, 1, 2] {
        out.extend_from_slice(&u32b(i));
    }
    // The extra element: two rows, each a list of one short.
    for _ in 0..2 {
        out.extend_from_slice(&if little { 1u16.to_le_bytes() } else { 1u16.to_be_bytes() });
        out.extend_from_slice(&[0, 0]);
    }
    out
}

#[test]
fn ply_binary_both_byte_orders() {
    for little in [true, false] {
        let c = convert("tri.ply", &binary_ply(little), &none).unwrap();
        assert_eq!(c.triangles, 1);
        let t = stl_triangles(&c.stl)[0];
        assert_eq!(t, [[0.0, 0.0, 0.0], [10.0, 0.0, 0.0], [0.0, 10.0, 0.0]]);
    }
}

#[test]
fn ply_with_a_forged_count_is_refused_not_allocated() {
    let mut data = b"ply\nformat binary_little_endian 1.0\nelement vertex 4000000000\nproperty float x\nproperty float y\nproperty float z\nend_header\n".to_vec();
    data.extend_from_slice(&[0; 12]);
    assert!(matches!(convert("x.ply", &data, &none), Err(Error::TooBig(_))));
}

#[test]
fn ply_truncated_is_an_error() {
    let cut = &CUBE_PLY_ASCII.as_bytes()[..CUBE_PLY_ASCII.len() - 30];
    assert!(convert("cube.ply", cut, &none).is_err());
}

#[test]
fn off_with_comments_colours_and_counts_on_the_header() {
    let off = "COFF 4 2 0\n# a square\n0 0 0 1 1 1 1\n30 0 0 1 1 1 1\n30 30 0 1 1 1 1\n0 30 0 1 1 1 1\n3 0 1 2 255 0 0\n3 0 2 3 255 0 0\n";
    let c = convert("sq.off", off.as_bytes(), &none).unwrap();
    assert_eq!(c.from, Format::Off);
    assert_eq!(c.triangles, 2);
    assert_eq!(c.size_mm, [30.0, 30.0, 0.0]);
}

#[test]
fn off_face_out_of_range_is_an_error() {
    let off = "OFF\n3 1 0\n0 0 0\n1 0 0\n0 1 0\n3 0 1 9\n";
    let err = convert("bad.off", off.as_bytes(), &none).unwrap_err();
    assert!(err.to_string().contains("vertex 9"), "{err}");
}

const AMF: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<amf unit="inch" version="1.1">
  <object id="0"><mesh>
    <vertices>
      <vertex><coordinates><x>0</x><y>0</y><z>0</z></coordinates></vertex>
      <vertex><coordinates><x>1</x><y>0</y><z>0</z></coordinates></vertex>
      <vertex><coordinates><x>0</x><y>1</y><z>0</z></coordinates></vertex>
    </vertices>
    <volume><triangle><v1>0</v1><v2>1</v2><v3>2</v3></triangle></volume>
  </mesh></object>
  <object id="1"><mesh>
    <vertices>
      <vertex><coordinates><x>2</x><y>0</y><z>1</z></coordinates></vertex>
      <vertex><coordinates><x>3</x><y>0</y><z>1</z></coordinates></vertex>
      <vertex><coordinates><x>2</x><y>1</y><z>1</z></coordinates></vertex>
    </vertices>
    <volume><triangle><v1>0</v1><v2>1</v2><v3>2</v3></triangle></volume>
  </mesh></object>
</amf>"#;

#[test]
fn amf_objects_merge_and_inches_become_millimetres() {
    let c = convert("part.amf", AMF.as_bytes(), &none).unwrap();
    assert_eq!(c.triangles, 2);
    let tris = stl_triangles(&c.stl);
    // The second object's indices start at its own 0 but land on its own vertices.
    assert_eq!(tris[1][0], [50.8, 0.0, 25.4]);
    assert!((c.size_mm[0] - 76.2).abs() < 1e-3);
    assert!(c.notes.iter().any(|n| n.contains("inches")), "{:?}", c.notes);
}

#[test]
fn zipped_amf_is_read() {
    use std::io::Write;
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut z = zip::ZipWriter::new(&mut buf);
        z.start_file("part.amf", zip::write::SimpleFileOptions::default())
            .unwrap();
        z.write_all(AMF.as_bytes()).unwrap();
        z.finish().unwrap();
    }
    let c = convert("part.amf", buf.get_ref(), &none).unwrap();
    assert_eq!(c.triangles, 2);
}

fn le_f32s(v: &[f32]) -> Vec<u8> {
    v.iter().flat_map(|x| x.to_le_bytes()).collect()
}

/// One triangle with 0.01 m sides, moved 0.02 m up (glTF Y) by its node.
fn gltf_json(uri: Option<&str>, byte_len: usize) -> String {
    let uri = uri.map(|u| format!(r#""uri":"{u}","#)).unwrap_or_default();
    format!(
        r#"{{"asset":{{"version":"2.0"}},"scene":0,"scenes":[{{"nodes":[0]}}],
        "nodes":[{{"mesh":0,"translation":[0,0.02,0]}}],
        "meshes":[{{"primitives":[{{"attributes":{{"POSITION":0}},"indices":1}}]}}],
        "buffers":[{{{uri}"byteLength":{byte_len}}}],
        "bufferViews":[{{"buffer":0,"byteOffset":0,"byteLength":36}},{{"buffer":0,"byteOffset":36,"byteLength":6}}],
        "accessors":[{{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"}},
                     {{"bufferView":1,"componentType":5123,"count":3,"type":"SCALAR"}}]}}"#
    )
}

fn gltf_bin() -> Vec<u8> {
    let mut b = le_f32s(&[0.0, 0.0, 0.0, 0.01, 0.0, 0.0, 0.0, 0.0, 0.01]);
    for i in [0u16, 1, 2] {
        b.extend_from_slice(&i.to_le_bytes());
    }
    b
}

fn b64(data: &[u8]) -> String {
    const T: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut s = String::new();
    for chunk in data.chunks(3) {
        let n = chunk
            .iter()
            .enumerate()
            .fold(0u32, |a, (i, &b)| a | (b as u32) << (16 - 8 * i));
        for k in 0..4 {
            if k <= chunk.len() {
                s.push(T[(n >> (18 - 6 * k) & 63) as usize] as char);
            } else {
                s.push('=');
            }
        }
    }
    s
}

fn check_gltf_triangle(c: &Converted) {
    assert_eq!(c.triangles, 1);
    let t = stl_triangles(&c.stl)[0];
    // Y-up metres → Z-up millimetres: glTF (0, 0.02, 0) is 20 mm up.
    assert_eq!(t[0], [0.0, 0.0, 20.0]);
    assert_eq!(t[1], [10.0, 0.0, 20.0]);
    // glTF +Z (towards the viewer) becomes -Y.
    assert_eq!(t[2], [0.0, -10.0, 20.0]);
}

#[test]
fn gltf_with_an_embedded_buffer() {
    let bin = gltf_bin();
    let uri = format!("data:application/octet-stream;base64,{}", b64(&bin));
    let json = gltf_json(Some(&uri), bin.len());
    let c = convert("tri.gltf", json.as_bytes(), &none).unwrap();
    check_gltf_triangle(&c);
}

#[test]
fn gltf_with_a_separate_bin_file() {
    let bin = gltf_bin();
    let json = gltf_json(Some("tri%20data.bin"), bin.len());
    let resolve = |p: &str| (p == "tri data.bin").then(gltf_bin);
    check_gltf_triangle(&convert("tri.gltf", json.as_bytes(), &resolve).unwrap());
    let err = convert("tri.gltf", json.as_bytes(), &none).unwrap_err();
    assert!(err.to_string().contains("separate file"), "{err}");
}

#[test]
fn glb_is_read() {
    let mut bin = gltf_bin();
    while !bin.len().is_multiple_of(4) {
        bin.push(0);
    }
    let mut json = gltf_json(None, bin.len()).into_bytes();
    while !json.len().is_multiple_of(4) {
        json.push(b' ');
    }
    let mut glb = b"glTF".to_vec();
    glb.extend_from_slice(&2u32.to_le_bytes());
    glb.extend_from_slice(&((12 + 8 + json.len() + 8 + bin.len()) as u32).to_le_bytes());
    glb.extend_from_slice(&(json.len() as u32).to_le_bytes());
    glb.extend_from_slice(&0x4E4F_534Au32.to_le_bytes());
    glb.extend_from_slice(&json);
    glb.extend_from_slice(&(bin.len() as u32).to_le_bytes());
    glb.extend_from_slice(&0x004E_4942u32.to_le_bytes());
    glb.extend_from_slice(&bin);
    assert_eq!(Format::sniff(&glb), Some(Format::Glb));
    check_gltf_triangle(&convert("download", &glb, &none).unwrap());
}

#[test]
fn draco_gltf_says_what_to_do() {
    let json = r#"{"asset":{"version":"2.0"},"extensionsRequired":["KHR_draco_mesh_compression"]}"#;
    let err = convert("x.gltf", json.as_bytes(), &none).unwrap_err();
    assert!(
        err.to_string().contains("Draco") || err.to_string().contains("draco"),
        "{err}"
    );
}

#[test]
fn ascii_stl_becomes_binary_and_binary_stays() {
    let ascii = b"solid t\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 5 0 0\nvertex 0 5 0\nendloop\nendfacet\nendsolid t\n";
    assert!(needs_conversion(Format::Stl, ascii));
    let c = convert("t.stl", ascii, &none).unwrap();
    assert!(!needs_conversion(Format::Stl, &c.stl));
    let t = stl_triangles(&c.stl);
    assert_eq!(t.len(), 1);
    // Normal is written for the slicer: +Z for a counter-clockwise triangle.
    let n = f32::from_le_bytes(c.stl[84 + 8..84 + 12].try_into().unwrap());
    assert_eq!(n, 1.0);
}

#[test]
fn size_notes_for_tiny_and_huge_models() {
    let tiny = "OFF\n3 1 0\n0 0 0\n0.05 0 0\n0 0.05 0\n3 0 1 2\n";
    let c = convert("t.off", tiny.as_bytes(), &none).unwrap();
    assert!(
        c.warnings.iter().any(|n| n.contains("meters or inches")),
        "{:?}",
        c.warnings
    );
    let huge = "OFF\n3 1 0\n0 0 0\n400 0 0\n0 10 0\n3 0 1 2\n";
    let c = convert("h.off", huge.as_bytes(), &none).unwrap();
    assert!(c.warnings.iter().any(|n| n.contains("256 mm")), "{:?}", c.warnings);
}

#[test]
fn detection_by_name_and_content() {
    assert_eq!(Format::from_name("Scan.PLY"), Some(Format::Ply));
    assert_eq!(Format::from_name("a.glb"), Some(Format::Glb));
    assert_eq!(Format::from_name("a.obj"), Some(Format::Obj));
    assert_eq!(Format::from_name("a.step"), None);
    assert_eq!(Format::sniff(CUBE_PLY_ASCII.as_bytes()), Some(Format::Ply));
    assert_eq!(Format::sniff(AMF.as_bytes()), Some(Format::Amf));
    assert_eq!(Format::sniff(b"OFF\n3 1 0\n"), Some(Format::Off));
    assert_eq!(Format::sniff(br#"{"asset":{"version":"2.0"}}"#), Some(Format::Gltf));
    assert_eq!(Format::sniff(b"<html>"), None);
}

#[test]
fn empty_and_garbage_inputs_are_errors_not_panics() {
    for (name, data) in [
        ("e.ply", &b"ply\nformat ascii 1.0\nend_header\n"[..]),
        ("e.off", b"OFF\n0 0 0\n"),
        ("g.glb", b"glTF\x02\x00\x00\x00"),
        ("g.gltf", b"{not json"),
        ("g.amf", b"<amf><object><mesh>"),
        ("g.stl", b"solid\nfacet\nvertex x y z"),
    ] {
        assert!(convert(name, data, &none).is_err(), "{name} should fail");
    }
}

// ---------------------------------------------------------------- OBJ and previews

const OBJ_CUBE: &[u8] = b"# cube\nv 0 0 0\nv 20 0 0\nv 20 20 0\nv 0 20 0\nv 0 0 20\nv 20 0 20\nv 20 20 20\nv 0 20 20\n\
f 1/1/1 4 3 2\nf 5 6 7 8\nf 1 2 6 5\nf 2 3 7 6\nf 3 4 8 7\nf -4 -8 -5 -1\n";

#[test]
fn obj_reads_polygons_and_negative_indices() {
    let c = convert("cube.obj", OBJ_CUBE, &|_| None).unwrap();
    assert_eq!(c.triangles, 12);
    assert_eq!(c.size_mm, [20.0, 20.0, 20.0]);
    assert!(!needs_conversion(Format::Obj, OBJ_CUBE));
    assert!(convert("bad.obj", b"v 0 0 0\nf 1 2 3\n", &|_| None).is_err());
}

#[test]
fn preview_is_a_png_with_the_model_in_the_middle() {
    let png = preview_png("cube.obj", OBJ_CUBE, &|_| None, 64).unwrap();
    assert!(png.starts_with(b"\x89PNG\r\n\x1a\n"));
    assert_eq!(&png[12..16], b"IHDR");
    assert_eq!(u32::from_be_bytes(png[16..20].try_into().unwrap()), 64);
    assert!(png.ends_with(&[0xae, 0x42, 0x60, 0x82]), "IEND CRC");
    assert_eq!(crate::render::crc_for_test(b"IEND"), 0xae42_6082);

    let mesh = crate::obj::read(OBJ_CUBE).unwrap();
    let px = crate::render::draw_for_test(&mesh, 64).unwrap();
    let at = |x: usize, y: usize| &px[(y * 64 + x) * 4..(y * 64 + x) * 4 + 4];
    assert_eq!(at(32, 32)[3], 255, "centre covered");
    assert_eq!(at(0, 0)[3], 0, "corner transparent");
    // Three faces show, lit differently: the top and the two sides.
    let mut greys: Vec<u8> = (0..64)
        .flat_map(|y| (0..64).map(move |x| (x, y)))
        .filter_map(|(x, y)| {
            let p = at(x, y);
            (p[3] == 255).then_some(p[0])
        })
        .collect();
    greys.sort_unstable();
    greys.dedup();
    assert!(greys.len() >= 3, "{greys:?}");
    assert!(preview_png("x.ply", b"ply\n", &|_| None, 64).is_none());
}

#[test]
#[ignore = "writes /tmp/meshconv-preview.png to look at"]
fn write_a_preview_to_look_at() {
    // A stepped bracket, more shape than a cube.
    let obj = b"v 0 0 0\nv 40 0 0\nv 40 20 0\nv 0 20 0\nv 0 0 8\nv 40 0 8\nv 40 20 8\nv 0 20 8\n\
v 0 0 30\nv 10 0 30\nv 10 20 30\nv 0 20 30\nv 10 0 8\nv 10 20 8\n\
f 1 4 3 2\nf 1 2 6 5\nf 2 3 7 6\nf 3 4 8 7\nf 4 1 5 8\nf 13 6 7 14\n\
f 5 13 10 9\nf 13 14 11 10\nf 14 8 12 11\nf 8 5 9 12\nf 9 10 11 12\n";
    let png = preview_png("bracket.obj", obj, &|_| None, 480).unwrap();
    std::fs::write("/tmp/meshconv-preview.png", png).unwrap();
}

#[test]
#[ignore = "timing: cargo test --release -p meshconv -- --ignored preview_speed --nocapture"]
fn preview_speed() {
    // A UV sphere of about a million triangles.
    let (rings, segs) = (500u32, 1000u32);
    let mut m = Mesh::default();
    for r in 0..=rings {
        let t = std::f32::consts::PI * r as f32 / rings as f32;
        for s in 0..segs {
            let p = 2.0 * std::f32::consts::PI * s as f32 / segs as f32;
            m.vertices
                .push([40.0 * t.sin() * p.cos(), 40.0 * t.sin() * p.sin(), 40.0 * t.cos()]);
        }
    }
    for r in 0..rings {
        for s in 0..segs {
            let (a, b) = (r * segs + s, r * segs + (s + 1) % segs);
            let (c, d) = (a + segs, b + segs);
            m.triangles.push([a, b, d]);
            m.triangles.push([a, d, c]);
        }
    }
    let start = std::time::Instant::now();
    let png = crate::render::png(&m, 512).unwrap();
    eprintln!(
        "{} triangles, {} ms, {} KB",
        m.triangles.len(),
        start.elapsed().as_millis(),
        png.len() / 1024
    );
}

#[test]
fn gltf_written_in_millimetres_is_not_scaled_a_thousand_times() {
    // A 30-unit triangle: 30 m as glTF says, but surely 30 mm.
    let mut bin = Vec::new();
    for v in [0f32, 0., 0., 30., 0., 0., 0., 30., 0.] {
        bin.extend_from_slice(&v.to_le_bytes());
    }
    let uri = format!("data:application/octet-stream;base64,{}", b64(&bin));
    let json = format!(
        r#"{{"asset":{{"version":"2.0"}},"buffers":[{{"byteLength":36,"uri":"{uri}"}}],
        "bufferViews":[{{"buffer":0,"byteLength":36}}],
        "accessors":[{{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"}}],
        "meshes":[{{"primitives":[{{"attributes":{{"POSITION":0}}}}]}}]}}"#
    );
    let c = convert("print.gltf", json.as_bytes(), &|_| None).unwrap();
    let largest = c.size_mm.iter().cloned().fold(0.0f32, f32::max);
    assert!((largest - 30.0).abs() < 0.01, "{:?}", c.size_mm);
    assert!(c.notes[0].contains("look like millimeters"), "{:?}", c.notes);
    assert!(c.warnings.is_empty(), "{:?}", c.warnings);
}

// ---------------------------------------------------------------- 3D preview

fn zip_of(entries: &[(&str, &[u8])]) -> Vec<u8> {
    use std::io::Write;
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut z = zip::ZipWriter::new(&mut buf);
        for (name, data) in entries {
            z.start_file(*name, zip::write::SimpleFileOptions::default()).unwrap();
            z.write_all(data).unwrap();
        }
        z.finish().unwrap();
    }
    buf.into_inner()
}

/// A `<object>` holding an axis-aligned cube from 0 to `size`.
fn cube_object(id: u32, size: f32) -> String {
    let mut s = format!("<object id=\"{id}\" type=\"model\"><mesh><vertices>");
    for i in 0..8 {
        let c = |bit: u32| if i & bit != 0 { size } else { 0.0 };
        s += &format!("<vertex x=\"{}\" y=\"{}\" z=\"{}\"/>", c(1), c(2), c(4));
    }
    s += "</vertices><triangles>";
    for [a, b, c] in [
        [0, 2, 1],
        [1, 2, 3],
        [4, 5, 6],
        [5, 7, 6],
        [0, 1, 4],
        [1, 5, 4],
        [2, 6, 3],
        [3, 6, 7],
        [0, 4, 2],
        [2, 4, 6],
        [1, 3, 5],
        [3, 7, 5],
    ] {
        s += &format!("<triangle v1=\"{a}\" v2=\"{b}\" v3=\"{c}\"/>");
    }
    s + "</triangles></mesh></object>"
}

/// A Bambu Studio style project: plate 1 has object 2 (a 20 mm cube from an
/// object file, plus a modifier that isn't printed), plate 2 has object 4
/// (a 10 mm cube in the root model).
fn bambu_project() -> Vec<u8> {
    let rels = r#"<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
<Relationship Target="/3D/3dmodel.model" Id="rel-1" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>"#;
    let root = format!(
        r#"<?xml version="1.0"?><model unit="millimeter" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02" xmlns:p="http://schemas.microsoft.com/3dmanufacturing/production/2015/06">
<resources>
<object id="2" type="model"><components>
<component p:path="/3D/Objects/object_1.model" objectid="1" transform="1 0 0 0 1 0 0 0 1 0 0 0"/>
<component p:path="/3D/Objects/object_1.model" objectid="3" transform="1 0 0 0 1 0 0 0 1 5 5 5"/>
</components></object>
{}
</resources>
<build>
<item objectid="2" transform="1 0 0 0 1 0 0 0 1 100 100 0" printable="1"/>
<item objectid="4" transform="1 0 0 0 1 0 0 0 1 40 60 0"/>
</build></model>"#,
        cube_object(4, 10.0)
    );
    let objects = format!(
        r#"<?xml version="1.0"?><model unit="millimeter" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02"><resources>{}{}</resources><build/></model>"#,
        cube_object(1, 20.0),
        cube_object(3, 50.0)
    );
    let settings = r#"<?xml version="1.0"?><config>
<object id="2"><metadata key="name" value="Cube"/>
<part id="1" subtype="normal_part"><metadata key="name" value="Cube"/></part>
<part id="3" subtype="modifier_part"><metadata key="name" value="Modifier"/></part>
</object>
<object id="4"><part id="4" subtype="normal_part"/></object>
<plate><metadata key="plater_id" value="1"/>
<model_instance><metadata key="object_id" value="2"/><metadata key="instance_id" value="0"/></model_instance></plate>
<plate><metadata key="plater_id" value="2"/>
<model_instance><metadata key="object_id" value="4"/><metadata key="instance_id" value="0"/></model_instance></plate>
</config>"#;
    zip_of(&[
        ("[Content_Types].xml", b"<Types/>"),
        ("_rels/.rels", rels.as_bytes()),
        ("3D/3dmodel.model", root.as_bytes()),
        ("3D/Objects/object_1.model", objects.as_bytes()),
        ("Metadata/model_settings.config", settings.as_bytes()),
        ("Metadata/plate_1.gcode", b"G28\n"),
    ])
}

#[test]
fn shape_of_a_bambu_project_plate_skips_modifiers_and_keeps_placement() {
    let bytes = bambu_project();
    let s = shape("Cube.gcode.3mf", &bytes, 1, &none, PREVIEW_TRIANGLES).unwrap();
    assert_eq!(s.triangles.len(), 12, "the 50 mm modifier isn't printed");
    assert_eq!(s.positions.len(), 8);
    assert_eq!(s.size_mm, [20.0, 20.0, 20.0]);
    assert_eq!(s.offset_mm, [110.0, 110.0, 0.0]);
    // Centred on the footprint, sitting on z = 0.
    for v in &s.positions {
        assert!(v[0].abs() <= 10.0 && v[1].abs() <= 10.0 && (0.0..=20.0).contains(&v[2]));
    }
    assert!(!s.simplified());

    let s2 = shape("Cube.gcode.3mf", &bytes, 2, &none, PREVIEW_TRIANGLES).unwrap();
    assert_eq!(s2.size_mm, [10.0, 10.0, 10.0]);
    assert_eq!(s2.offset_mm, [45.0, 65.0, 0.0]);

    // A plate the file doesn't list shows everything.
    let all = shape("Cube.gcode.3mf", &bytes, 9, &none, PREVIEW_TRIANGLES).unwrap();
    assert_eq!(all.triangles.len(), 24);
}

#[test]
fn shape_of_a_3mf_with_only_gcode_is_empty() {
    let bytes = zip_of(&[
        ("3D/3dmodel.model", b"<model><resources/><build/></model>"),
        ("Metadata/plate_1.gcode", b"G28\n"),
    ]);
    assert!(matches!(
        shape("a.gcode.3mf", &bytes, 1, &none, 1000),
        Err(Error::Empty(_))
    ));
}

#[test]
fn shape_welds_stl_corners() {
    let ascii = "solid c\n".to_string()
        + &[[0, 2, 1], [1, 2, 3]]
            .iter()
            .map(|t| {
                let p = |i: u32| format!("vertex {} {} 0\n", (i & 1) * 10, (i >> 1) * 10);
                format!(
                    "facet normal 0 0 1\nouter loop\n{}{}{}endloop\nendfacet\n",
                    p(t[0]),
                    p(t[1]),
                    p(t[2])
                )
            })
            .collect::<String>()
        + "endsolid c\n";
    let s = shape("flat.stl", ascii.as_bytes(), 1, &none, 1000).unwrap();
    assert_eq!(s.triangles.len(), 2);
    assert_eq!(s.positions.len(), 4, "6 corners, 4 places");
    assert_eq!(s.position_bytes().len(), 4 * 12);
    assert_eq!(s.index_bytes().len(), 2 * 12);
}

/// A bumpy closed box surface with `n` x `n` quads on top and bottom.
fn dense_mesh(n: u32) -> Mesh {
    let mut m = Mesh::default();
    for layer in 0..2 {
        let z0 = layer as f32 * 30.0;
        for j in 0..=n {
            for i in 0..=n {
                let (x, y) = (i as f32 * 100.0 / n as f32, j as f32 * 100.0 / n as f32);
                m.vertices.push([x, y, z0 + (x * 0.3).sin() * (y * 0.2).cos()]);
            }
        }
    }
    let row = n + 1;
    for layer in 0..2u32 {
        let base = layer * row * row;
        for j in 0..n {
            for i in 0..n {
                let a = base + j * row + i;
                m.triangles.push([a, a + 1, a + row]);
                m.triangles.push([a + 1, a + row + 1, a + row]);
            }
        }
    }
    m
}

#[test]
fn shape_simplifies_big_meshes_to_the_budget_and_keeps_their_size() {
    let mesh = dense_mesh(200); // 160,000 triangles
    let s = shape::prepare(&mesh, 10_000).unwrap();
    assert!(s.triangles.len() <= 10_000, "{} triangles", s.triangles.len());
    assert!(s.triangles.len() > 2_000, "too coarse: {} triangles", s.triangles.len());
    assert!(s.simplified());
    assert_eq!(s.source_triangles, 160_000);
    let size = s.size_mm;
    assert!((size[0] - 100.0).abs() < 0.01 && (size[1] - 100.0).abs() < 0.01);
    for t in &s.triangles {
        assert!(t[0] != t[1] && t[1] != t[2] && t[0] != t[2]);
        assert!(t.iter().all(|&i| (i as usize) < s.positions.len()));
    }
}

/// `cargo test --release -p meshconv shape_speed -- --ignored --nocapture`
#[test]
#[ignore]
fn shape_speed() {
    let mesh = dense_mesh(1000); // 4,000,000 triangles
    let t = std::time::Instant::now();
    let s = shape::prepare(&mesh, PREVIEW_TRIANGLES).unwrap();
    println!(
        "{} -> {} triangles in {:?}",
        mesh.triangles.len(),
        s.triangles.len(),
        t.elapsed()
    );

    // Reading a 3MF is mostly XML: time a 1,000,000 triangle one.
    let mesh = dense_mesh(500);
    let mut xml = String::from("<model><resources><object id=\"1\"><mesh><vertices>");
    for v in &mesh.vertices {
        xml += &format!("<vertex x=\"{}\" y=\"{}\" z=\"{}\"/>", v[0], v[1], v[2]);
    }
    xml += "</vertices><triangles>";
    for t in &mesh.triangles {
        xml += &format!("<triangle v1=\"{}\" v2=\"{}\" v3=\"{}\"/>", t[0], t[1], t[2]);
    }
    xml += "</triangles></mesh></object></resources><build><item objectid=\"1\"/></build></model>";
    let bytes = zip_of(&[("3D/3dmodel.model", xml.as_bytes())]);
    let t = std::time::Instant::now();
    let s = shape("big.3mf", &bytes, 1, &none, PREVIEW_TRIANGLES).unwrap();
    println!(
        "3MF of {} MB, {} triangles -> {} in {:?}",
        xml.len() / 1_000_000,
        mesh.triangles.len(),
        s.triangles.len(),
        t.elapsed()
    );
}

#[test]
fn shape_of_a_3mf_applies_component_then_item_transforms() {
    // A 20 x 10 x 5 box, turned 90 degrees and moved 5 mm by its component,
    // then turned 90 degrees again and moved to (100, 100) by the build item.
    let mut root = String::from(
        r#"<model xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02"><resources><object id="1"><mesh><vertices>"#,
    );
    for i in 0..8 {
        let c = |bit: u32, size: f32| if i & bit != 0 { size } else { 0.0 };
        root += &format!(r#"<vertex x="{}" y="{}" z="{}"/>"#, c(1, 20.0), c(2, 10.0), c(4, 5.0));
    }
    root += r#"</vertices><triangles><triangle v1="0" v2="1" v3="2"/><triangle v1="5" v2="6" v3="7"/><triangle v1="3" v2="4" v3="0"/></triangles></mesh></object>
<object id="2"><components><component objectid="1" transform="0 1 0 -1 0 0 0 0 1 5 0 0"/></components></object>
</resources><build><item objectid="2" transform="0 1 0 -1 0 0 0 0 1 100 100 0"/></build></model>"#;
    let bytes = zip_of(&[("3D/3dmodel.model", root.as_bytes())]);
    let s = shape("turned.3mf", &bytes, 1, &none, 1000).unwrap();
    let close = |a: [f32; 3], b: [f32; 3]| a.iter().zip(b).all(|(x, y)| (x - y).abs() < 1e-3);
    assert!(close(s.size_mm, [20.0, 10.0, 5.0]), "{:?}", s.size_mm);
    assert!(close(s.offset_mm, [90.0, 100.0, 0.0]), "{:?}", s.offset_mm);
}

// Bug sweep, round 13: forged files must fail fast, not allocate or spin.

#[test]
fn gltf_with_a_huge_count_and_no_buffer_view_is_refused() {
    // No buffer view means zeros; the count used to size that allocation.
    let json = r#"{"asset":{"version":"2.0"},"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],
        "accessors":[{"componentType":5126,"count":1000000000000000,"type":"VEC3"}]}"#;
    assert!(convert("a.gltf", json.as_bytes(), &none).is_err());
}

#[test]
fn gltf_with_an_overflowing_stride_is_refused() {
    let bin = gltf_bin();
    let mut json = gltf_json(
        Some(&format!("data:application/octet-stream;base64,{}", b64(&bin))),
        bin.len(),
    );
    json = json.replace(
        r#""byteOffset":0,"byteLength":36}"#,
        r#""byteOffset":0,"byteLength":36,"byteStride":18446744073709551615}"#,
    );
    assert!(convert("a.gltf", json.as_bytes(), &none).is_err());
    // A stride shorter than one element is broken too.
    let json = gltf_json(
        Some(&format!("data:application/octet-stream;base64,{}", b64(&bin))),
        bin.len(),
    )
    .replace(
        r#""byteOffset":0,"byteLength":36}"#,
        r#""byteOffset":0,"byteLength":36,"byteStride":0}"#,
    );
    assert!(convert("a.gltf", json.as_bytes(), &none).is_err());
}

#[test]
fn gltf_node_tree_that_doubles_at_every_level_is_refused_quickly() {
    // 60 levels, each node listing the next one twice: 2^60 visits uncapped.
    let mut nodes = Vec::new();
    for i in 0..60 {
        nodes.push(format!(r#"{{"children":[{},{}]}}"#, i + 1, i + 1));
    }
    nodes.push("{}".into());
    let json = format!(
        r#"{{"asset":{{"version":"2.0"}},"scenes":[{{"nodes":[0]}}],"nodes":[{}]}}"#,
        nodes.join(",")
    );
    let start = std::time::Instant::now();
    assert!(convert("a.gltf", json.as_bytes(), &none).is_err());
    assert!(start.elapsed().as_secs() < 10);
}

#[test]
fn amf_triangle_missing_a_corner_is_an_error() {
    let amf = AMF.replacen("<v3>2</v3>", "", 1);
    let err = convert("part.amf", amf.as_bytes(), &none).unwrap_err();
    assert!(err.to_string().contains("missing a corner"), "{err}");
}

#[test]
fn threemf_components_that_multiply_are_refused_quickly() {
    // Object k lists object k+1 ten times; 16 levels is 10^16 placements.
    let rels = r#"<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
<Relationship Target="/3D/3dmodel.model" Id="rel-1" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>"#;
    let mut model = String::from(
        r#"<?xml version="1.0"?><model unit="millimeter" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02"><resources>"#,
    );
    for k in 1..16 {
        model += &format!(r#"<object id="{k}" type="model"><components>"#);
        for _ in 0..10 {
            model += &format!(r#"<component objectid="{}"/>"#, k + 1);
        }
        model += "</components></object>";
    }
    // An empty leaf, so the triangle limit never stops the walk.
    model += r#"<object id="16" type="model"><mesh><vertices/><triangles/></mesh></object>"#;
    model += r#"</resources><build><item objectid="1"/></build></model>"#;
    let zip = zip_of(&[("_rels/.rels", rels.as_bytes()), ("3D/3dmodel.model", model.as_bytes())]);
    let start = std::time::Instant::now();
    assert!(shape("a.3mf", &zip, 1, &none, PREVIEW_TRIANGLES).is_err());
    assert!(start.elapsed().as_secs() < 10);
}

fn binary_stl_with(header: &[u8], count: u32, tris: &[[f32; 9]], trailing: usize) -> Vec<u8> {
    let mut v = vec![b' '; 80];
    v[..header.len()].copy_from_slice(header);
    v.extend_from_slice(&count.to_le_bytes());
    for t in tris {
        v.extend_from_slice(&[0u8; 12]);
        for x in t {
            v.extend_from_slice(&x.to_le_bytes());
        }
        v.extend_from_slice(&[0, 0]);
    }
    v.extend(std::iter::repeat_n(0u8, trailing));
    v
}

const TRI: [f32; 9] = [0.0, 0.0, 0.0, 10.0, 0.0, 0.0, 0.0, 10.0, 0.0];

#[test]
fn binary_stl_with_a_header_that_starts_with_solid() {
    // SolidWorks and others write "solid" at the start of binary headers.
    let bytes = binary_stl_with(b"solid part exported", 1, &[TRI], 0);
    let c = convert("p.stl", &bytes, &none).unwrap();
    assert_eq!(c.triangles, 1);
}

#[test]
fn binary_stl_with_bytes_after_the_last_triangle() {
    // Some exporters pad the file; the triangles are all there.
    let bytes = binary_stl_with(b"exporter", 2, &[TRI, TRI], 7);
    let c = convert("p.stl", &bytes, &none).expect("padded binary STL reads");
    assert_eq!(c.triangles, 2);
}

#[test]
fn binary_stl_with_a_zero_triangle_count_in_the_header() {
    // A few exporters never fill the count in.
    let bytes = binary_stl_with(b"exporter", 0, &[TRI, TRI, TRI], 0);
    let c = convert("p.stl", &bytes, &none).expect("count taken from the length");
    assert_eq!(c.triangles, 3);
}

#[test]
fn a_cut_off_binary_stl_is_refused_not_half_printed() {
    // The header says 4 triangles; the download stopped after 2.
    let mut bytes = binary_stl_with(b"exporter", 4, &[TRI, TRI], 0);
    bytes.truncate(bytes.len() - 20);
    let e = convert("p.stl", &bytes, &none).unwrap_err();
    assert!(e.to_string().contains("cut off"), "{e}");
}

#[test]
fn a_vertex_that_isnt_a_number_never_reaches_the_slicer() {
    let obj = b"v 0 0 0\nv 10 0 0\nv 0 10 0\nv nan 0 0\nf 1 2 3\nf 1 2 4\n";
    let c = convert("bad.obj", obj, &none).expect("the good triangle still converts");
    for t in stl_triangles(&c.stl) {
        for v in t {
            assert!(v.iter().all(|x| x.is_finite()), "NaN written into the STL: {v:?}");
        }
    }
    assert_eq!(c.triangles, 1, "the broken triangle was left out");
    assert!(
        c.notes.iter().any(|n| n.contains("broken triangle")),
        "and the person is told"
    );
    // Nothing but broken triangles is an error, not an empty STL.
    assert!(convert("bad.obj", b"v nan 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n", &none).is_err());
}
