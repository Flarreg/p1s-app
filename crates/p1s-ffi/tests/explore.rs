//! Explore end to end: a fake Thingiverse, the real `p1s-slicer` server
//! with a stand-in slicer program, the model library and the simulated P1S.
//! Nothing reaches the internet. Unix only (the stand-in slicer is a script).
#![cfg(unix)]

use std::io::{Read, Write};
use std::os::unix::fs::PermissionsExt;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use p1s_ffi::*;
use p1s_mock::{MockConfig, MockPrinter};

const TV: &str = "https://tv.test";
const STL: &[u8] = b"solid clip\n facet normal 0 0 1\n outer loop\n vertex 0 0 0\n vertex 20 0 0\n vertex 0 20 0\n endloop\n endfacet\nendsolid\n";

fn sliced(printer: &str) -> Vec<u8> {
    let info = format!(
        r##"<config><plate><metadata key="index" value="1"/><metadata key="printer_model_id" value="{printer}"/>
        <metadata key="prediction" value="1200"/><filament id="1" type="PETG" color="#FF0000" used_g="4"/></plate></config>"##
    );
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

fn zip_of(files: &[(&str, &[u8])]) -> Vec<u8> {
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut z = zip::ZipWriter::new(&mut buf);
        let o = zip::write::SimpleFileOptions::default();
        for (n, b) in files {
            z.start_file(*n, o).unwrap();
            z.write_all(b).unwrap();
        }
        z.finish().unwrap();
    }
    buf.into_inner()
}

/// Fake Thingiverse by URL prefix; real HTTP to 127.0.0.1 (the slice server).
struct Transport {
    routes: Vec<(String, Vec<u8>)>,
    seen: Mutex<Vec<String>>,
}

impl HttpTransport for Transport {
    fn send(&self, r: HttpRequest) -> Result<HttpResponse, TransportError> {
        self.seen.lock().unwrap().push(format!("{} {}", r.method, r.url));
        if let Some(rest) = r.url.strip_prefix("http://127.0.0.1:") {
            return Ok(local_http(rest, &r));
        }
        let (_, body) = self
            .routes
            .iter()
            .find(|(p, _)| r.url.starts_with(p.as_str()))
            .ok_or_else(|| TransportError::Failed {
                message: format!("offline: {}", r.url),
            })?;
        Ok(HttpResponse {
            status: 200,
            headers: vec![],
            body: body.clone(),
        })
    }
}

fn local_http(rest: &str, r: &HttpRequest) -> HttpResponse {
    let (port, path) = rest.split_once('/').unwrap();
    let mut s = std::net::TcpStream::connect(("127.0.0.1", port.parse::<u16>().unwrap())).unwrap();
    s.set_read_timeout(Some(Duration::from_secs(30))).unwrap();
    let mut head = format!(
        "{} /{path} HTTP/1.1\r\nHost: x\r\nContent-Length: {}\r\n",
        r.method,
        r.body.len()
    );
    for h in &r.headers {
        head.push_str(&format!("{}: {}\r\n", h.name, h.value));
    }
    head.push_str("\r\n");
    s.write_all(head.as_bytes()).unwrap();
    s.write_all(&r.body).unwrap();
    let mut out = Vec::new();
    s.read_to_end(&mut out).unwrap();
    let end = out.windows(4).position(|w| w == b"\r\n\r\n").unwrap();
    HttpResponse {
        status: std::str::from_utf8(&out[9..12]).unwrap().parse().unwrap(),
        headers: vec![],
        body: out[end + 4..].to_vec(),
    }
}

#[derive(Default)]
struct Stages(Mutex<Vec<PrepareStage>>);
impl PrepareObserver for Stages {
    fn on_stage(&self, stage: PrepareStage) {
        self.0.lock().unwrap().push(stage);
    }
}

async fn start_slicer(dir: &std::path::Path) -> std::net::SocketAddr {
    let fixture = dir.join("fixture.gcode.3mf");
    std::fs::write(&fixture, sliced("C12")).unwrap();
    let script = dir.join("orca-slicer");
    std::fs::write(
        &script,
        format!(
            "#!/bin/sh\nout=\"\"\nwhile [ $# -gt 0 ]; do [ \"$1\" = --export-3mf ] && out=\"$2\"; shift; done\ncp '{}' \"$out\"\n",
            fixture.display()
        ),
    )
    .unwrap();
    std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o755)).unwrap();
    let profiles = dir.join("profiles");
    std::fs::create_dir_all(&profiles).unwrap();
    for f in ["machine.json", "process.json", "filament.json"] {
        std::fs::write(profiles.join(f), "{}").unwrap();
    }
    let config = p1s_slicer::Config {
        work_dir: None,
        slicer: Some(script),
        profiles: p1s_slicer::Profiles::from_dir(&profiles),
        force_profiles: false,
        token: Some("slice-token-0123456789".into()),
        data_dir: None,
        name: "Test PC".into(),
        max_body: 8 * 1024 * 1024,
        slice_timeout: Duration::from_secs(20),
    };
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(p1s_slicer::Server::new(config).serve(listener));
    addr
}

fn settings(m: &MockPrinter) -> PrinterSettings {
    PrinterSettings {
        name: "Mock".into(),
        host: "127.0.0.1".into(),
        serial: m.serial.clone(),
        access_code: m.access_code.clone(),
        cert_fingerprint: None,
        mqtt_port: Some(m.mqtt_addr.port()),
        ftps_port: Some(m.ftps_addr.port()),
        camera_port: Some(m.camera_addr.port()),
    }
}

async fn eventually(what: &str, f: impl Fn() -> bool) {
    for _ in 0..200 {
        if f() {
            return;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("timed out waiting for {what}");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn search_slice_and_print_with_clear_plate_checks() {
    let work = tempfile::tempdir().unwrap();
    let slicer = start_slicer(work.path()).await;
    let transport = Arc::new(Transport {
        routes: vec![
            (
                format!("{TV}/search/"),
                br#"{"total":1,"hits":[{"id":101,"name":"Cable clip","public_url":"https://www.thingiverse.com/thing:101","creator":{"name":"maker1"}}]}"#.to_vec(),
            ),
            (
                format!("{TV}/things/101/files"),
                br#"[{"id":1,"name":"photo.jpg","download_url":"https://tv.test/files/1/download"},
                     {"id":2,"name":"clip.stl","size":80,"download_url":"https://tv.test/files/2/download"}]"#
                    .to_vec(),
            ),
            (format!("{TV}/files/2/download"), STL.to_vec()),
        ],
        seen: Mutex::new(vec![]),
    });
    let explore = Explore::with_thingiverse_base(
        transport.clone(),
        ExploreSettings {
            thingiverse_token: Some("tv-token".into()),
            slicer_url: Some(format!("127.0.0.1:{}", slicer.port())),
            slicer_token: Some("slice-token-0123456789".into()),
        },
        TV.into(),
    );
    let lib_dir = tempfile::tempdir().unwrap();
    let lib = PrintLibrary::open(lib_dir.path().to_string_lossy().into_owned()).unwrap();

    // The slice server answers with the token.
    let status = explore.slicer_status().await.unwrap();
    assert!(status.mesh_profiles);
    assert_eq!(status.slicer, "OrcaSlicer");

    // Search, then see which file Print would take.
    let results = explore
        .search("thingiverse".into(), "cable clip".into(), 1)
        .await
        .unwrap();
    assert_eq!(results[0].name, "Cable clip");
    let files = explore.files(results[0].clone()).await.unwrap();
    assert_eq!(files.iter().find(|f| f.recommended).unwrap().name, "clip.stl");
    assert_eq!(files[1].kind, RemoteFileKind::Mesh);

    // Print: download → real slice server → library.
    let stages = Arc::new(Stages::default());
    let ready = explore
        .get_printable(results[0].clone(), None, lib.clone(), Some(stages.clone()))
        .await
        .unwrap();
    assert!(ready.sliced_by_server);
    assert!(ready.warnings.is_empty(), "{:?}", ready.warnings);
    assert_eq!(ready.model.source_site.as_deref(), Some("Thingiverse"));
    assert_eq!(
        ready.model.source_url.as_deref(),
        Some("https://www.thingiverse.com/thing:101")
    );
    assert_eq!(ready.model.plates[0].print_minutes, Some(20));
    assert_eq!(
        *stages.0.lock().unwrap(),
        [
            PrepareStage::Downloading,
            PrepareStage::Slicing,
            PrepareStage::Checking,
            PrepareStage::Saving
        ]
    );
    let seen = transport.seen.lock().unwrap().clone();
    assert!(
        !seen.iter().any(|u| u.contains("files/1/")),
        "the photo wasn't downloaded: {seen:?}"
    );

    // The printer is free: one tap starts it.
    let m = MockPrinter::start(MockConfig::for_tests()).await.unwrap();
    let session = PrinterSession::new(settings(&m)).unwrap();
    session.wait_connected(10).await.unwrap();
    eventually("first status", || session.status().has_data).await;
    let first = lib
        .print_now(ready.model.id.clone(), default_print_request(1), session.clone(), None)
        .await
        .unwrap();
    assert!(matches!(first, PrintNowResult::Started { .. }), "{first:?}");
    eventually("printing", || session.status().job_active).await;
    lib.observe(session.clone()).unwrap();

    // A ZIP from the in-app browser with a P1S file inside: no slicing, and
    // queued behind the running print.
    let zip = zip_of(&[("readme.txt", b"hi"), ("hook_P1S.gcode.3mf", &sliced("C12"))]);
    let before = transport.seen.lock().unwrap().len();
    let hook = explore
        .import_download(
            zip,
            "hook.zip".into(),
            Some("https://makerworld.com/en/models/42".into()),
            lib.clone(),
            None,
        )
        .await
        .unwrap();
    assert!(!hook.sliced_by_server);
    assert_eq!(
        transport.seen.lock().unwrap().len(),
        before,
        "no network for a ready file"
    );
    assert_eq!(hook.model.source_site.as_deref(), Some("MakerWorld"));
    assert_eq!(hook.model.name, "hook P1S");
    let second = lib
        .print_now(hook.model.id.clone(), default_print_request(1), session.clone(), None)
        .await
        .unwrap();
    let PrintNowResult::Queued { item_id, ahead, .. } = second else {
        panic!("expected queued, got {second:?}")
    };
    assert_eq!(ahead, 1);

    // The first print finishes: the hook waits for the plate to be cleared.
    m.with_state(|s| {
        s.gcode_state = "FINISH".into();
        s.percent = 100;
    });
    eventually("finished", || !session.status().job_active).await;
    lib.observe(session.clone()).unwrap();
    assert_eq!(
        lib.next(session.clone()),
        QueueNext::ClearPlate {
            next_item_id: item_id.clone()
        }
    );
    // Another one-tap print now also stops at the clear-plate question.
    let third = lib
        .print_now(ready.model.id.clone(), default_print_request(1), session.clone(), None)
        .await
        .unwrap();
    assert!(matches!(third, PrintNowResult::NeedsClearPlate { .. }), "{third:?}");
    assert!(matches!(
        lib.start_next(session.clone(), None).await,
        Err(P1sError::Busy { .. })
    ));
    lib.confirm_plate_clear().unwrap();
    lib.start_next(session.clone(), None).await.unwrap();
    eventually("printing again", || session.status().job_active).await;
    session.close().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn warnings_and_missing_setup_are_reported() {
    let transport = Arc::new(Transport {
        routes: vec![],
        seen: Mutex::new(vec![]),
    });
    let explore = Explore::new(transport.clone(), ExploreSettings::default());
    let lib_dir = tempfile::tempdir().unwrap();
    let lib = PrintLibrary::open(lib_dir.path().to_string_lossy().into_owned()).unwrap();

    // Sliced for an X1 Carbon: saved, but with a warning to ask about.
    let ready = explore
        .import_download(sliced("BL-P001"), "boat.gcode.3mf".into(), None, lib.clone(), None)
        .await
        .unwrap();
    assert_eq!(ready.warnings.len(), 1);
    assert!(ready.warnings[0].contains("X1 Carbon"));
    assert_eq!(ready.model.source_site, None);

    // An STL with no slice server says how to fix it, and saves nothing.
    let err = explore
        .import_download(STL.to_vec(), "clip.stl".into(), None, lib.clone(), None)
        .await
        .unwrap_err();
    assert!(matches!(err, P1sError::NeedsSlicer { .. }), "{err:?}");
    assert_eq!(lib.models(false, String::new()).len(), 1);

    // No Thingiverse key: asked for, nothing sent.
    let err = explore.search("thingiverse".into(), "x".into(), 1).await.unwrap_err();
    assert!(matches!(err, P1sError::NeedsKey { ref source_id, .. } if source_id == "thingiverse"));
    assert!(transport.seen.lock().unwrap().is_empty());

    // Browser-only sites have no search here.
    assert!(matches!(
        explore.search("printables".into(), "x".into(), 1).await,
        Err(P1sError::Invalid { .. })
    ));

    // Helpers the Swift side uses.
    assert!(explore_sources().len() >= 12);
    assert_eq!(explore_sources()[0].kind, SourceKind::Api);
    assert_eq!(
        explore_browse_url("printables".into(), "gear".into()).as_deref(),
        Some("https://www.printables.com/search/models?q=gear")
    );
    assert_eq!(
        explore_source_for_url("https://www.printables.com/model/1".into()).map(|s| s.name),
        Some("Printables".into())
    );
    assert!(explore_is_model_download("x.STL".into(), None));
    // The 3MF format's own registered type, which some sites send.
    assert!(explore_is_model_download(
        "download".into(),
        Some("application/vnd.ms-package.3dmanufacturing-3dmodel+xml".into())
    ));
    assert!(explore_is_model_download("download".into(), Some("model/3mf".into())));
    assert!(explore_is_model_download("part.glb".into(), None));
    assert!(explore_is_model_download("parts.tar.gz".into(), None));
    assert!(explore_is_model_download(
        "download".into(),
        Some("model/gltf-binary".into())
    ));
    assert!(explore_is_model_download(
        "download".into(),
        Some("application/gzip; charset=binary".into())
    ));
    assert!(!explore_is_model_download(
        "photo.jpg".into(),
        Some("image/jpeg".into())
    ));
    assert_eq!(
        explore_normalize_slicer_url("192.168.1.5".into()).unwrap(),
        "http://192.168.1.5:8765"
    );
}

#[test]
fn sniffs_files_for_the_app() {
    assert_eq!(
        explore_sniff_file("a.ply".into(), b"ply\n".to_vec()),
        RemoteFileKind::Mesh
    );
    assert_eq!(
        explore_sniff_file("a.3mf".into(), b"<html>".to_vec()),
        RemoteFileKind::Other
    );
    assert_eq!(
        explore_sniff_file("a.gcode".into(), b"G28".to_vec()),
        RemoteFileKind::Gcode
    );
}
