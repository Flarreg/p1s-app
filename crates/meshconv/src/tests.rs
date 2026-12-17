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
        c.warnings.iter().any(|n| n.contains("metres or inches")),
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
    assert!(c.notes[0].contains("look like millimetres"), "{:?}", c.notes);
    assert!(c.warnings.is_empty(), "{:?}", c.warnings);
}
