//! The slice server with awkward input: huge files, broken meshes,
//! multi-colour jobs and many copies on one plate. A fake slicer script
//! stands in for OrcaSlicer, so these run on any Unix machine.
#![cfg(unix)]

use std::io::Write;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::time::{Duration, Instant};

use p1s_slicer::{Config, Profiles, Server};
use tokio::io::{AsyncReadExt, AsyncWriteExt};

const TOKEN: &str = "s3cret-token-123456";

fn sliced_3mf() -> Vec<u8> {
    let info = r##"<config><plate><metadata key="index" value="1"/><metadata key="printer_model_id" value="C12"/>
        <metadata key="prediction" value="60"/></plate></config>"##;
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut z = zip::ZipWriter::new(&mut buf);
        let o = zip::write::SimpleFileOptions::default();
        z.start_file("Metadata/slice_info.config", o).unwrap();
        z.write_all(info.as_bytes()).unwrap();
        z.start_file("Metadata/plate_1.gcode", o).unwrap();
        z.write_all(b"G28\n").unwrap();
        z.finish().unwrap();
    }
    buf.into_inner()
}

/// Records its arguments and copies the process preset it was given, then
/// writes the fixture as the sliced file.
fn fake_slicer(dir: &Path, fixture: &Path) -> std::path::PathBuf {
    let script = dir.join("orca-slicer");
    std::fs::write(
        &script,
        format!(
            r#"#!/bin/sh
printf '%s\n' "$@" > '{dir}/args.log'
out=""; prev=""
for a in "$@"; do
  if [ "$prev" = "--export-3mf" ]; then out="$a"; fi
  if [ "$prev" = "--load-settings" ]; then cp "${{a#*;}}" '{dir}/process-used.json'; fi
  prev="$a"
done
for last in "$@"; do :; done
cp "$last" '{dir}/input-used.bin'
cp '{fixture}' "$out"
"#,
            dir = dir.display(),
            fixture = fixture.display()
        ),
    )
    .unwrap();
    std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o755)).unwrap();
    script
}

/// A server with `filaments` filament presets (colours `RRGGBB`).
async fn start(dir: &Path, max_body: usize, filaments: &[&str]) -> std::net::SocketAddr {
    let fixture = dir.join("fixture.bin");
    std::fs::write(&fixture, sliced_3mf()).unwrap();
    let p = dir.join("profiles");
    std::fs::create_dir_all(&p).unwrap();
    std::fs::write(p.join("machine.json"), "{}").unwrap();
    std::fs::write(p.join("process.json"), r#"{"layer_height": "0.2"}"#).unwrap();
    for (i, c) in filaments.iter().enumerate() {
        std::fs::write(
            p.join(format!("filament_{i}.json")),
            format!(r##"{{"default_filament_colour": ["#{c}"]}}"##),
        )
        .unwrap();
    }
    let config = Config {
        work_dir: None,
        slicer: Some(fake_slicer(dir, &fixture)),
        profiles: Profiles::from_dir(&p),
        force_profiles: false,
        token: Some(TOKEN.into()),
        data_dir: None,
        name: "test-pc".into(),
        max_body,
        slice_timeout: Duration::from_secs(20),
    };
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(Server::new(config).serve(listener));
    addr
}

async fn slice(addr: std::net::SocketAddr, query: &str, body: &[u8]) -> (u16, String) {
    let mut s = tokio::net::TcpStream::connect(addr).await.unwrap();
    let head = format!(
        "POST /v1/slice?{query} HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer {TOKEN}\r\nContent-Length: {}\r\n\r\n",
        body.len()
    );
    s.write_all(head.as_bytes()).await.unwrap();
    s.write_all(body).await.unwrap();
    let mut out = Vec::new();
    s.read_to_end(&mut out).await.unwrap();
    let status = std::str::from_utf8(&out[9..12]).unwrap().parse().unwrap();
    let end = out.windows(4).position(|w| w == b"\r\n\r\n").unwrap();
    (status, String::from_utf8_lossy(&out[end + 4..]).into_owned())
}

fn binary_stl(triangles: usize) -> Vec<u8> {
    let mut v = vec![b' '; 80];
    v.extend_from_slice(&(triangles as u32).to_le_bytes());
    let mut rec = [0u8; 50];
    for (k, x) in [0.0f32, 0.0, 0.0, 20.0, 0.0, 0.0, 0.0, 20.0, 0.0].iter().enumerate() {
        rec[12 + k * 4..16 + k * 4].copy_from_slice(&x.to_le_bytes());
    }
    for _ in 0..triangles {
        v.extend_from_slice(&rec);
    }
    v
}

fn ran(dir: &Path) -> bool {
    dir.join("args.log").exists()
}

// ---------------------------------------------------------------- huge files

#[tokio::test]
async fn a_file_over_the_limit_is_refused_before_it_uploads() {
    let dir = tempfile::tempdir().unwrap();
    let addr = start(dir.path(), 1024 * 1024, &["FFFFFF"]).await;
    let mut s = tokio::net::TcpStream::connect(addr).await.unwrap();
    // Says 500 MB and sends none of it: the answer comes at once.
    let head = format!(
        "POST /v1/slice?name=huge.stl HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer {TOKEN}\r\nContent-Length: {}\r\n\r\n",
        500 * 1024 * 1024
    );
    s.write_all(head.as_bytes()).await.unwrap();
    let started = Instant::now();
    let mut out = Vec::new();
    tokio::time::timeout(Duration::from_secs(5), s.read_to_end(&mut out))
        .await
        .expect("answered without waiting for the body")
        .unwrap();
    assert!(started.elapsed() < Duration::from_secs(2));
    let text = String::from_utf8_lossy(&out);
    assert!(text.starts_with("HTTP/1.1 413"), "{text}");
    assert!(text.contains("bigger than 1 MB"), "{text}");
    assert!(!ran(dir.path()));
}

#[tokio::test]
async fn a_large_mesh_under_the_limit_slices() {
    // 400,000 triangles, a 20 MB binary STL: a big download from a model site.
    let dir = tempfile::tempdir().unwrap();
    let addr = start(dir.path(), 64 * 1024 * 1024, &["FFFFFF"]).await;
    let stl = binary_stl(400_000);
    let started = Instant::now();
    let (status, body) = slice(addr, "name=big.stl", &stl).await;
    assert_eq!(status, 200, "{body}");
    assert!(
        started.elapsed() < Duration::from_secs(15),
        "took {:?}",
        started.elapsed()
    );
    let sent = std::fs::read(dir.path().join("input-used.bin")).unwrap();
    assert_eq!(sent.len(), stl.len(), "the slicer got the whole mesh");
}

#[tokio::test]
async fn a_cut_off_upload_is_refused() {
    let dir = tempfile::tempdir().unwrap();
    let addr = start(dir.path(), 1024 * 1024, &["FFFFFF"]).await;
    let mut s = tokio::net::TcpStream::connect(addr).await.unwrap();
    let head = format!(
        "POST /v1/slice?name=part.stl HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer {TOKEN}\r\nContent-Length: 100000\r\n\r\n"
    );
    s.write_all(head.as_bytes()).await.unwrap();
    s.write_all(&binary_stl(100)[..3000]).await.unwrap();
    s.shutdown().await.unwrap();
    let mut out = Vec::new();
    s.read_to_end(&mut out).await.unwrap();
    let text = String::from_utf8_lossy(&out);
    assert!(text.starts_with("HTTP/1.1 400"), "{text}");
    assert!(!ran(dir.path()));
}

// -------------------------------------------------------------- broken meshes

#[tokio::test]
async fn broken_meshes_get_a_clear_answer_and_never_reach_the_slicer() {
    let dir = tempfile::tempdir().unwrap();
    let addr = start(dir.path(), 1024 * 1024, &["FFFFFF"]).await;
    let mut cut = binary_stl(200);
    cut.truncate(84 + 50 * 120 + 7);
    let cases: Vec<(&str, Vec<u8>, &str)> = vec![
        ("cut.stl", cut, "cut off"),
        (
            "faces.obj",
            b"v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 9\n".to_vec(),
            "out of range",
        ),
        ("nothing.stl", b"solid x\nendsolid x\n".to_vec(), "no triangles"),
        (
            "nan.obj",
            b"v nan 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n".to_vec(),
            "aren't numbers",
        ),
        (
            "junk.ply",
            b"ply\nformat ascii 1.0\nelement vertex 9\nend_header\n1 2\n".to_vec(),
            "",
        ),
    ];
    for (name, bytes, says) in cases {
        let (status, body) = slice(addr, &format!("name={name}"), &bytes).await;
        assert_eq!(status, 422, "{name}: {body}");
        assert!(body.contains(name), "{name}: names the file: {body}");
        assert!(body.contains(says), "{name}: says why: {body}");
        assert!(!ran(dir.path()), "{name} reached the slicer");
    }
}

#[tokio::test]
async fn a_mesh_with_some_broken_triangles_slices_without_them() {
    let dir = tempfile::tempdir().unwrap();
    let addr = start(dir.path(), 1024 * 1024, &["FFFFFF"]).await;
    let stl = "solid x\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 20 0 0\nvertex 0 20 0\nendloop\nendfacet\n\
               facet normal 0 0 1\nouter loop\nvertex nan 0 0\nvertex 20 0 0\nvertex 0 20 0\nendloop\nendfacet\nendsolid x\n";
    let (status, body) = slice(addr, "name=mostly.stl", stl.as_bytes()).await;
    assert_eq!(status, 200, "{body}");
    let sent = std::fs::read(dir.path().join("input-used.bin")).unwrap();
    assert_eq!(sent.len(), 84 + 50, "the slicer got one clean triangle as binary STL");
}

// ----------------------------------------------------------------- multi-colour

#[tokio::test]
async fn four_colours_load_four_filaments_and_plan_every_purge() {
    let dir = tempfile::tempdir().unwrap();
    let colours = ["FFFFFF", "000000", "FF0000", "0000FF"];
    let addr = start(dir.path(), 1024 * 1024, &colours).await;
    let (status, body) = slice(addr, "name=sign.stl&purge=0.5&into=infill", &binary_stl(10)).await;
    assert_eq!(status, 200, "{body}");
    let args = std::fs::read_to_string(dir.path().join("args.log")).unwrap();
    let lines: Vec<&str> = args.lines().collect();
    let at = lines
        .iter()
        .position(|l| *l == "--load-filaments")
        .expect("filaments loaded");
    let loaded: Vec<&str> = lines[at + 1].split(';').collect();
    assert_eq!(loaded.len(), 4);
    for (i, f) in loaded.iter().enumerate() {
        assert!(f.ends_with(&format!("filament_{i}.json")), "in order: {f}");
    }
    let process: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(dir.path().join("process-used.json")).unwrap()).unwrap();
    let matrix = process["flush_volumes_matrix"].as_array().expect("a purge matrix");
    assert_eq!(matrix.len(), 16, "4 × 4");
    let v: Vec<f64> = matrix.iter().map(|x| x.as_str().unwrap().parse().unwrap()).collect();
    for i in 0..4 {
        assert_eq!(v[i * 4 + i], 0.0, "no purge from a colour to itself");
    }
    // White after black needs far more purging than black after white.
    assert!(v[4] > v[1], "black to white ({}) > white to black ({})", v[4], v[1]);
    assert_eq!(process["flush_into_infill"], "1");
    assert_eq!(process["layer_height"], "0.2", "the rest of the preset is kept");
}

#[tokio::test]
async fn an_obj_keeps_its_colours_on_the_way_to_the_slicer() {
    let dir = tempfile::tempdir().unwrap();
    let addr = start(dir.path(), 1024 * 1024, &["FFFFFF", "FF0000"]).await;
    let obj = b"mtllib m.mtl\nv 0 0 0\nv 20 0 0\nv 0 20 0\nv 20 20 0\nusemtl red\nf 1 2 3\nusemtl white\nf 2 4 3\n";
    let (status, body) = slice(addr, "name=two.obj", obj).await;
    assert_eq!(status, 200, "{body}");
    assert_eq!(
        std::fs::read(dir.path().join("input-used.bin")).unwrap(),
        obj,
        "sent as it came"
    );
}

// --------------------------------------------------------- many copies on a plate

/// An unsliced project with `copies` instances of one object on plate 1.
fn project_with_copies(copies: usize) -> Vec<u8> {
    let mut items = String::new();
    for i in 0..copies {
        let (x, y) = (10 + (i % 10) * 24, 10 + (i / 10) * 24);
        items.push_str(&format!(
            r#"<item objectid="1" transform="1 0 0 0 1 0 0 0 1 {x} {y} 0"/>"#
        ));
    }
    let model = format!(
        r#"<?xml version="1.0"?><model unit="millimeter" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">
        <resources><object id="1" type="model"><mesh><vertices>
        <vertex x="0" y="0" z="0"/><vertex x="20" y="0" z="0"/><vertex x="0" y="20" z="0"/><vertex x="0" y="0" z="20"/>
        </vertices><triangles><triangle v1="0" v2="2" v3="1"/><triangle v1="0" v2="1" v3="3"/>
        <triangle v1="1" v2="2" v3="3"/><triangle v1="0" v2="3" v3="2"/></triangles></mesh></object></resources>
        <build>{items}</build></model>"#
    );
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut z = zip::ZipWriter::new(&mut buf);
        let o = zip::write::SimpleFileOptions::default();
        z.start_file("[Content_Types].xml", o).unwrap();
        z.write_all(br#"<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/></Types>"#).unwrap();
        z.start_file("_rels/.rels", o).unwrap();
        z.write_all(br#"<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Target="/3D/3dmodel.model" Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>"#).unwrap();
        z.start_file("3D/3dmodel.model", o).unwrap();
        z.write_all(model.as_bytes()).unwrap();
        z.finish().unwrap();
    }
    buf.into_inner()
}

#[tokio::test]
async fn a_plate_of_100_copies_goes_to_the_slicer_as_one_project() {
    let dir = tempfile::tempdir().unwrap();
    let addr = start(dir.path(), 4 * 1024 * 1024, &["FFFFFF"]).await;
    let project = project_with_copies(100);
    let (status, body) = slice(addr, "name=tray.3mf", &project).await;
    assert_eq!(status, 200, "{body}");
    let args = std::fs::read_to_string(dir.path().join("args.log")).unwrap();
    assert!(!args.contains("--arrange"), "a project keeps its own layout: {args}");
    assert_eq!(std::fs::read(dir.path().join("input-used.bin")).unwrap(), project);
}

#[test]
fn every_copy_shows_in_the_preview_at_its_own_place() {
    let project = project_with_copies(100);
    let shape = meshconv::shape("tray.3mf", &project, 1, &|_| None, 1_000_000).unwrap();
    assert_eq!(shape.source_triangles, 400, "4 triangles × 100 copies");
    let [w, d, _] = shape.size_mm;
    // 10 copies across at 24 mm spacing: 9 × 24 + 20.
    assert!((w - 236.0).abs() < 0.5 && (d - 236.0).abs() < 0.5, "{w} × {d}");
}
