//! The whole flow with a fake transport. Nothing here reaches the network.

use std::io::Write;
use std::sync::Mutex;

use super::*;
use crate::http::{Method, Response};

/// Answers by URL prefix and records every request.
#[derive(Default)]
struct Fake {
    routes: Vec<(String, Response)>,
    seen: Mutex<Vec<Request>>,
}

impl Fake {
    fn on(mut self, prefix: &str, status: u16, body: impl Into<Vec<u8>>) -> Self {
        self.routes.push((
            prefix.into(),
            Response {
                status,
                headers: vec![],
                body: body.into(),
            },
        ));
        self
    }

    fn on_file(mut self, prefix: &str, file_name: &str, body: Vec<u8>) -> Self {
        self.routes.push((
            prefix.into(),
            Response {
                status: 200,
                headers: vec![(
                    "content-disposition".into(),
                    format!("attachment; filename=\"{file_name}\""),
                )],
                body,
            },
        ));
        self
    }

    fn seen(&self) -> Vec<Request> {
        self.seen.lock().unwrap().clone()
    }
}

impl Transport for Fake {
    fn send(&self, request: &Request) -> std::result::Result<Response, String> {
        self.seen.lock().unwrap().push(request.clone());
        self.routes
            .iter()
            .find(|(p, _)| request.url.starts_with(p.as_str()))
            .map(|(_, r)| r.clone())
            .ok_or_else(|| format!("no route for {}", request.url))
    }
}

const BASE: &str = "https://tv.test";

fn config(slicer: bool) -> Config {
    Config {
        thingiverse_token: Some("tok123".into()),
        slicer_url: slicer.then(|| "192.168.1.20".into()),
        slicer_token: slicer.then(|| "slice-secret".into()),
        purge_query: None,
    }
}

fn explore<'a>(t: &'a Fake, c: &'a Config) -> Explore<'a> {
    Explore {
        transport: t,
        config: c,
        thingiverse_base: BASE,
    }
}

fn three_mf(sliced: bool, printer: Option<&str>) -> Vec<u8> {
    let model_meta = printer.map_or(String::new(), |p| {
        format!(r#"<metadata key="printer_model_id" value="{p}"/>"#)
    });
    let info = format!(
        r##"<config><plate><metadata key="index" value="1"/>{model_meta}<metadata key="prediction" value="600"/>
        <filament id="1" type="PLA" color="#00AE42" used_g="3"/></plate></config>"##
    );
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut z = zip::ZipWriter::new(&mut buf);
        let o = zip::write::SimpleFileOptions::default();
        z.start_file("3D/3dmodel.model", o).unwrap();
        z.write_all(b"<model/>").unwrap();
        if sliced {
            z.start_file("Metadata/slice_info.config", o).unwrap();
            z.write_all(info.as_bytes()).unwrap();
            z.start_file("Metadata/plate_1.gcode", o).unwrap();
            z.write_all(b"G28\n").unwrap();
        }
        z.finish().unwrap();
    }
    buf.into_inner()
}

fn zip_of(files: &[(&str, &[u8])]) -> Vec<u8> {
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut z = zip::ZipWriter::new(&mut buf);
        let o = zip::write::SimpleFileOptions::default();
        for (name, bytes) in files {
            z.start_file(*name, o).unwrap();
            z.write_all(bytes).unwrap();
        }
        z.finish().unwrap();
    }
    buf.into_inner()
}

const STL: &[u8] = b"solid clip\n facet normal 0 0 1\n outer loop\n endloop\n endfacet\nendsolid\n";

const SEARCH: &str = r#"{"total":2,"hits":[
  {"id":101,"name":"Cable clip","public_url":"https://www.thingiverse.com/thing:101",
   "thumbnail":"https://cdn.test/101_thumb.jpg","preview_image":"https://cdn.test/101.jpg",
   "creator":{"name":"maker1"},"like_count":42},
  {"id":102,"name":null,"thumbnail":"http://insecure.test/x.jpg","unexpected":[1,2,3]}
]}"#;

const FILES: &str = r#"[
  {"id":9001,"name":"README.txt","size":10,"download_url":"https://tv.test/files/9001/download"},
  {"id":9002,"name":"clip.stl","size":300,"download_url":"https://tv.test/files/9002/download"},
  {"id":9003,"name":"no-link.stl"}
]"#;

#[test]
fn searches_thingiverse_with_the_token() {
    let t = Fake::default().on("https://tv.test/search/", 200, SEARCH);
    let c = config(false);
    let models = explore(&t, &c).search("thingiverse", "cable clip", 1).unwrap();
    assert_eq!(models.len(), 2);
    assert_eq!(models[0].name, "Cable clip");
    assert_eq!(models[0].creator.as_deref(), Some("maker1"));
    assert_eq!(models[0].thumbnail_url.as_deref(), Some("https://cdn.test/101.jpg"));
    assert_eq!(models[0].likes, Some(42));
    // Missing fields fall back; insecure image links are dropped.
    assert_eq!(models[1].name, "Thing 102");
    assert_eq!(models[1].thumbnail_url, None);
    assert_eq!(models[1].page_url, "https://www.thingiverse.com/thing:102");

    let req = &t.seen()[0];
    assert_eq!(req.method, Method::Get);
    assert_eq!(
        req.url,
        "https://tv.test/search/cable%20clip/?type=things&sort=relevant&page=1&per_page=30"
    );
    assert!(req
        .headers
        .contains(&("Authorization".to_string(), "Bearer tok123".to_string())));
}

#[test]
fn empty_search_shows_popular() {
    let t = Fake::default().on("https://tv.test/popular", 200, r#"[{"id":7,"name":"Benchy"}]"#);
    let c = config(false);
    let models = explore(&t, &c).search("thingiverse", " ", 2).unwrap();
    assert_eq!(models[0].name, "Benchy");
    assert_eq!(t.seen()[0].url, "https://tv.test/popular?page=2&per_page=30");
}

#[test]
fn key_problems_are_named() {
    let t = Fake::default().on("https://tv.test/", 401, "{}");
    let no_key = Config::default();
    assert!(matches!(
        explore(&t, &no_key).search("thingiverse", "x", 1),
        Err(Error::NeedsKey(_))
    ));
    assert!(t.seen().is_empty(), "no request without a key");
    let c = config(false);
    assert!(matches!(
        explore(&t, &c).search("thingiverse", "x", 1),
        Err(Error::Unauthorized(_))
    ));
    let t = Fake::default().on("https://tv.test/", 429, "{}");
    assert!(matches!(
        explore(&t, &c).search("thingiverse", "x", 1),
        Err(Error::RateLimited(_))
    ));
}

#[test]
fn browser_sites_have_no_api_calls() {
    let t = Fake::default();
    let c = config(true);
    for id in ["makerworld", "printables", "thangs"] {
        assert!(matches!(explore(&t, &c).search(id, "x", 1), Err(Error::BrowserOnly(_))));
    }
    assert!(t.seen().is_empty());
}

fn clip_model() -> RemoteModel {
    RemoteModel {
        source_id: "thingiverse".into(),
        id: "101".into(),
        name: "Cable clip".into(),
        creator: None,
        thumbnail_url: None,
        page_url: "https://www.thingiverse.com/thing:101".into(),
        likes: None,
        license: None,
    }
}

#[test]
fn stl_without_a_slice_server_says_what_to_do() {
    let t = Fake::default().on("https://tv.test/things/101/files", 200, FILES).on(
        "https://tv.test/files/9002/download",
        200,
        STL,
    );
    let c = config(false);
    let mut stages = Vec::new();
    let err = explore(&t, &c)
        .get_printable(&clip_model(), None, &mut |s| stages.push(s))
        .unwrap_err();
    assert!(
        matches!(err, Error::NeedsSlicer { ref file, .. } if file == "clip.stl"),
        "{err}"
    );
    assert_eq!(stages, vec![Stage::Downloading]);
    // The file without a link was ignored, README not downloaded.
    let seen = t.seen();
    assert_eq!(seen.len(), 2);
    // Listing is quick; the download gets minutes.
    assert_eq!(seen[0].timeout_seconds, 30);
    assert_eq!(seen[1].timeout_seconds, crate::thingiverse::DOWNLOAD_TIMEOUT_SECONDS);
}

#[test]
fn stl_is_sliced_on_the_server_and_checked() {
    let sliced = three_mf(true, Some("C12"));
    let t = Fake::default()
        .on("https://tv.test/things/101/files", 200, FILES)
        .on("https://tv.test/files/9002/download", 200, STL)
        .on("http://192.168.1.20:8765/v1/slice", 200, sliced.clone());
    let c = config(true);
    let mut stages = Vec::new();
    let p = explore(&t, &c)
        .get_printable(&clip_model(), None, &mut |s| stages.push(s))
        .unwrap();
    assert_eq!(p.bytes, sliced);
    assert!(p.sliced_by_server);
    assert!(p.warnings.is_empty(), "{:?}", p.warnings);
    assert_eq!(p.name, "clip");
    assert_eq!(p.picked_file, "clip.stl");
    assert_eq!(stages, vec![Stage::Downloading, Stage::Slicing, Stage::Checking]);

    let slice_req = t.seen().into_iter().find(|r| r.url.contains("/v1/slice")).unwrap();
    assert_eq!(slice_req.method, Method::Post);
    assert_eq!(slice_req.url, "http://192.168.1.20:8765/v1/slice?name=clip.stl");
    assert_eq!(slice_req.body, STL);
    assert!(slice_req
        .headers
        .contains(&("Authorization".to_string(), "Bearer slice-secret".to_string())));
    assert_eq!(slice_req.timeout_seconds, slicer::SLICE_TIMEOUT_SECONDS);
    // The Thingiverse token never goes to the slice server.
    assert!(!slice_req.headers.iter().any(|(_, v)| v.contains("tok123")));
}

#[test]
fn zip_with_a_p1s_file_prints_without_slicing() {
    let zip = zip_of(&[
        ("__MACOSX/._clip.gcode.3mf", b"junk"),
        ("clip/README.md", b"hi"),
        ("clip/clip.stl", STL),
        ("clip/clip_P1S.gcode.3mf", &three_mf(true, Some("C12"))),
    ]);
    let t = Fake::default();
    let c = config(true);
    let mut stages = Vec::new();
    let p = explore(&t, &c)
        .prepare_download("clip_files.zip", zip, &mut |s| stages.push(s))
        .unwrap();
    assert_eq!(p.picked_file, "clip_P1S.gcode.3mf");
    assert_eq!(p.name, "clip P1S");
    assert!(!p.sliced_by_server);
    assert!(t.seen().is_empty(), "nothing sent to the slice server");
    assert_eq!(stages, vec![Stage::Unpacking, Stage::Checking]);
}

#[test]
fn a_3mf_named_plainly_is_sniffed_as_sliced() {
    let t = Fake::default();
    let c = config(false);
    let p = explore(&t, &c)
        .prepare_download("Benchy.3mf", three_mf(true, Some("C12")), &mut |_| {})
        .unwrap();
    assert!(p.warnings.is_empty());
}

#[test]
fn files_for_other_printers_carry_warnings() {
    let t = Fake::default();
    let c = config(false);
    let e = explore(&t, &c);
    let p = e
        .prepare_download("x.gcode.3mf", three_mf(true, Some("BL-P001")), &mut |_| {})
        .unwrap();
    assert_eq!(
        p.warnings,
        vec![Warning::OtherPrinter {
            model_id: "BL-P001".into(),
            name: Some("X1 Carbon".into())
        }]
    );
    assert!(p.warnings[0].message().contains("X1 Carbon"));
    let p = e
        .prepare_download("x.gcode.3mf", three_mf(true, None), &mut |_| {})
        .unwrap();
    assert_eq!(p.warnings, vec![Warning::UnknownPrinter]);
    let p = e
        .prepare_download("x.gcode.3mf", three_mf(true, Some("C11")), &mut |_| {})
        .unwrap();
    assert!(p.warnings[0].message().contains("usually prints fine"));
}

#[test]
fn refuses_plain_gcode_and_junk() {
    let t = Fake::default();
    let c = config(true);
    let e = explore(&t, &c);
    assert!(matches!(
        e.prepare_download("benchy_mk4.gcode", b"G28\n".to_vec(), &mut |_| {}),
        Err(Error::NotPrintable(_))
    ));
    assert!(matches!(
        e.prepare_download("page.html", b"<html>".to_vec(), &mut |_| {}),
        Err(Error::NotPrintable(_))
    ));
    assert!(matches!(
        e.prepare_download("docs.zip", zip_of(&[("a.pdf", b"%PDF")]), &mut |_| {}),
        Err(Error::NotPrintable(_))
    ));
    assert!(t.seen().is_empty());
}

#[test]
fn slice_server_errors_come_through() {
    let c = config(true);
    let t = Fake::default().on("http://192.168.1.20:8765/v1/slice", 401, "");
    let err = explore(&t, &c)
        .prepare_download("a.stl", STL.to_vec(), &mut |_| {})
        .unwrap_err();
    assert!(err.to_string().contains("token"), "{err}");

    let t = Fake::default().on(
        "http://192.168.1.20:8765/v1/slice",
        422,
        r#"{"error":"no printer profile for meshes"}"#,
    );
    let err = explore(&t, &c)
        .prepare_download("a.stl", STL.to_vec(), &mut |_| {})
        .unwrap_err();
    assert!(err.to_string().contains("no printer profile"), "{err}");

    // A server that answers with something unsliced is caught.
    let t = Fake::default().on("http://192.168.1.20:8765/v1/slice", 200, three_mf(false, None));
    assert!(matches!(
        explore(&t, &c).prepare_download("a.stl", STL.to_vec(), &mut |_| {}),
        Err(Error::Slicer(_))
    ));
}

#[test]
fn slicer_health() {
    let c = config(true);
    let t = Fake::default().on(
        "http://192.168.1.20:8765/v1/health",
        200,
        r#"{"ok":true,"slicer":"OrcaSlicer","mesh_profiles":true,"version":"0.1.0"}"#,
    );
    let h = explore(&t, &c).slicer_health().unwrap();
    assert!(h.ok && h.mesh_profiles);
    assert_eq!(t.seen()[0].timeout_seconds, 10);
}

#[test]
fn token_stays_on_thingiverse() {
    let t = Fake::default();
    let c = config(false);
    let file = RemoteFile {
        source_id: "thingiverse".into(),
        id: "1".into(),
        name: "x.stl".into(),
        size: None,
        download_url: "https://elsewhere.test/files/1".into(),
        kind: FileKind::Mesh,
    };
    assert!(explore(&t, &c).download(&file).is_err());
    assert!(t.seen().is_empty());
}

#[test]
fn download_uses_the_servers_file_name() {
    let t = Fake::default().on_file(
        "https://tv.test/files/5/download",
        "Clip v2.3mf",
        three_mf(true, Some("C12")),
    );
    let c = config(false);
    let file = RemoteFile {
        source_id: "thingiverse".into(),
        id: "5".into(),
        name: "5".into(),
        size: None,
        download_url: "https://tv.test/files/5/download".into(),
        kind: FileKind::Other,
    };
    let (name, _) = explore(&t, &c).download(&file).unwrap();
    assert_eq!(name, "Clip v2.3mf");
}

#[test]
fn file_names_from_servers_and_apis_lose_their_paths() {
    let t = Fake::default().on_file(
        "https://tv.test/files/6/download",
        "../../../Library/evil.3mf",
        three_mf(true, Some("C12")),
    );
    let c = config(false);
    let file = RemoteFile {
        source_id: "thingiverse".into(),
        id: "6".into(),
        name: "x".into(),
        size: None,
        download_url: "https://tv.test/files/6/download".into(),
        kind: FileKind::Other,
    };
    let (name, _) = explore(&t, &c).download(&file).unwrap();
    assert_eq!(name, "evil.3mf");

    // No server name: the API's name is cleaned the same way.
    let t = Fake::default().on("https://tv.test/files/7/download", 200, STL);
    let file = RemoteFile {
        id: "7".into(),
        name: "parts/../clip.stl".into(),
        download_url: "https://tv.test/files/7/download".into(),
        ..file
    };
    let (name, _) = explore(&t, &c).download(&file).unwrap();
    assert_eq!(name, "clip.stl");
}

// ---------------------------------------------------------------- other formats

const PLY_TRIANGLE: &[u8] = b"ply\nformat ascii 1.0\nelement vertex 3\nproperty float x\nproperty float y\nproperty float z\nelement face 1\nproperty list uchar int vertex_indices\nend_header\n0 0 0\n20 0 0\n0 20 0\n3 0 1 2\n";

/// A one-file POSIX tar, as `tar -cf` writes it.
fn tar_of(files: &[(&str, &[u8])]) -> Vec<u8> {
    let mut out = Vec::new();
    for (name, data) in files {
        let mut h = [0u8; 512];
        h[..name.len()].copy_from_slice(name.as_bytes());
        h[100..107].copy_from_slice(b"0000644");
        let size = format!("{:011o}", data.len());
        h[124..135].copy_from_slice(size.as_bytes());
        h[156] = b'0';
        h[257..263].copy_from_slice(b"ustar\0");
        h[263..265].copy_from_slice(b"00");
        h[148..156].copy_from_slice(b"        ");
        let sum: u32 = h.iter().map(|&b| u32::from(b)).sum();
        h[148..155].copy_from_slice(format!("{sum:06o}\0").as_bytes());
        out.extend_from_slice(&h);
        out.extend_from_slice(data);
        out.resize(out.len().div_ceil(512) * 512, 0);
    }
    out.extend_from_slice(&[0u8; 1024]);
    out
}

fn gzip(data: &[u8]) -> Vec<u8> {
    let mut e = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::fast());
    e.write_all(data).unwrap();
    e.finish().unwrap()
}

fn slice_request(t: &Fake) -> Request {
    t.seen().into_iter().find(|r| r.url.contains("/v1/slice")).unwrap()
}

#[test]
fn ply_in_a_tar_gz_is_converted_then_sliced() {
    let tgz = gzip(&tar_of(&[
        ("bracket/README.txt", b"hi"),
        ("bracket/bracket.ply", PLY_TRIANGLE),
    ]));
    let sliced = three_mf(true, Some("C12"));
    let t = Fake::default().on("http://192.168.1.20:8765/v1/slice", 200, sliced.clone());
    let c = config(true);
    let mut stages = Vec::new();
    let p = explore(&t, &c)
        .prepare_download("bracket.tar.gz", tgz, &mut |s| stages.push(s))
        .unwrap();
    assert_eq!(
        stages,
        vec![Stage::Unpacking, Stage::Converting, Stage::Slicing, Stage::Checking]
    );
    assert_eq!(p.picked_file, "bracket.ply");
    assert_eq!(p.name, "bracket");
    assert_eq!(p.converted_from.as_deref(), Some("PLY"));
    // The slicer's blank plate picture is replaced with a drawing of the mesh.
    let project = threemf::Project::from_bytes(&p.bytes).unwrap();
    assert!(project.is_sliced());
    let png = project.plates[0].thumbnail_png.as_deref().unwrap();
    assert!(png.starts_with(b"\x89PNG"));
    assert_eq!(u32::from_be_bytes(png[16..20].try_into().unwrap()), 512);
    let req = slice_request(&t);
    assert_eq!(req.url, "http://192.168.1.20:8765/v1/slice?name=bracket.stl");
    // A binary STL with one triangle: 80 + 4 + 50 bytes.
    assert_eq!(req.body.len(), 134);
    assert_eq!(&req.body[80..84], &1u32.to_le_bytes());
}

#[test]
fn gltf_finds_its_bin_next_to_it_in_the_zip() {
    let mut bin = Vec::new();
    for v in [0f32, 0., 0., 0.05, 0., 0., 0., 0.05, 0.] {
        bin.extend_from_slice(&v.to_le_bytes());
    }
    let gltf = br#"{"asset":{"version":"2.0"},"buffers":[{"byteLength":36,"uri":"part%20data.bin"}],
        "bufferViews":[{"buffer":0,"byteLength":36}],
        "accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"}],
        "meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],
        "nodes":[{"mesh":0}],"scenes":[{"nodes":[0]}]}"#;
    let zip = zip_of(&[("model/part.gltf", gltf), ("model/part data.bin", &bin)]);
    let t = Fake::default().on("http://192.168.1.20:8765/v1/slice", 200, three_mf(true, Some("C12")));
    let c = config(true);
    let p = explore(&t, &c).prepare_download("part.zip", zip, &mut |_| {}).unwrap();
    assert_eq!(p.converted_from.as_deref(), Some("glTF"));
    assert_eq!(slice_request(&t).url, "http://192.168.1.20:8765/v1/slice?name=part.stl");
}

#[test]
fn stl_is_preferred_over_a_format_that_needs_converting() {
    let zip = zip_of(&[("a.glb", b"glTF"), ("a.ply", PLY_TRIANGLE), ("a.stl", STL)]);
    let entries = files::unpack("a.zip", &zip).unwrap();
    assert_eq!(entries.len(), 3);
    let best = files::pick_best(&entries, |e| e.name.as_str()).unwrap();
    assert_eq!(best.name, "a.stl");
}

#[test]
fn a_zip_inside_a_zip_is_opened() {
    let inner = zip_of(&[("deep/clip_P1S.gcode.3mf", &three_mf(true, Some("C12")))]);
    let outer = zip_of(&[("files/parts.zip", &inner), ("files/notes.pdf", b"%PDF")]);
    let t = Fake::default();
    let c = config(false);
    let p = explore(&t, &c).prepare_download("all.zip", outer, &mut |_| {}).unwrap();
    assert_eq!(p.picked_file, "clip_P1S.gcode.3mf");
}

#[test]
fn a_single_gzipped_stl_is_opened() {
    let entries = files::unpack("clip.stl.gz", &gzip(STL)).unwrap();
    assert_eq!(
        entries,
        vec![files::Entry {
            name: "clip.stl".into(),
            bytes: STL.to_vec()
        }]
    );
}

#[test]
fn converted_model_without_a_slice_server_says_what_it_is() {
    let t = Fake::default();
    let c = config(false);
    let mut stages = Vec::new();
    let err = explore(&t, &c)
        .prepare_download("bracket.ply", PLY_TRIANGLE.to_vec(), &mut |s| stages.push(s))
        .unwrap_err();
    assert!(err.to_string().contains("a PLY model (converted to STL)"), "{err}");
    assert_eq!(stages, vec![Stage::Converting]);
}

#[test]
fn tiny_converted_models_carry_a_size_warning() {
    // 20 units across in an AMF that says microns: 0.02 mm.
    let amf = br#"<?xml version="1.0"?><amf unit="micron"><object id="1"><mesh><vertices>
        <vertex><coordinates><x>0</x><y>0</y><z>0</z></coordinates></vertex>
        <vertex><coordinates><x>20</x><y>0</y><z>0</z></coordinates></vertex>
        <vertex><coordinates><x>0</x><y>20</y><z>0</z></coordinates></vertex>
        </vertices><volume><triangle><v1>0</v1><v2>1</v2><v3>2</v3></triangle></volume></mesh></object></amf>"#;
    let t = Fake::default().on("http://192.168.1.20:8765/v1/slice", 200, three_mf(true, Some("C12")));
    let c = config(true);
    let p = explore(&t, &c)
        .prepare_download("tiny.amf", amf.to_vec(), &mut |_| {})
        .unwrap();
    assert!(
        p.warnings.iter().any(|w| matches!(w, prepare::Warning::Size(_))),
        "{:?}",
        p.warnings
    );
}

#[test]
fn archives_and_formats_the_ipad_cant_open_say_what_to_do() {
    let t = Fake::default();
    let c = config(true);
    let seven = [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c, 0, 4];
    let err = explore(&t, &c)
        .prepare_download("parts.7z", seven.to_vec(), &mut |_| {})
        .unwrap_err();
    assert!(
        err.to_string().contains("7-Zip") && err.to_string().contains("ZIP version"),
        "{err}"
    );
    let err = explore(&t, &c)
        .prepare_download("robot.fbx", b"Kaydara".to_vec(), &mut |_| {})
        .unwrap_err();
    assert!(err.to_string().contains("FBX file. Export it as STL"), "{err}");
    let err = explore(&t, &c)
        .prepare_download("photo.jpg", vec![0xff, 0xd8, 0xff], &mut |_| {})
        .unwrap_err();
    assert!(err.to_string().contains("PLY, OFF, AMF, glTF and GLB"), "{err}");
    assert!(t.seen().is_empty(), "nothing sent to the slice server");
}

#[test]
fn an_unsliced_project_keeps_its_own_picture_after_slicing() {
    let project = zip_of(&[
        ("3D/3dmodel.model", b"<model/>"),
        ("Metadata/plate_1.png", b"\x89PNG project"),
    ]);
    let t = Fake::default().on("http://192.168.1.20:8765/v1/slice", 200, three_mf(true, Some("C12")));
    let c = config(true);
    let p = explore(&t, &c)
        .prepare_download("vase.3mf", project, &mut |_| {})
        .unwrap();
    assert!(p.sliced_by_server);
    let sliced = threemf::Project::from_bytes(&p.bytes).unwrap();
    assert_eq!(sliced.plates[0].thumbnail_png.as_deref(), Some(&b"\x89PNG project"[..]));
}
