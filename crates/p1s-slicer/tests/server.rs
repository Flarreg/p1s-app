//! The slice server over real sockets, with a fake slicer script in place of
//! OrcaSlicer. Unix only, since the fake slicer is a shell script.
#![cfg(unix)]

use std::io::Write;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::time::Duration;

use p1s_slicer::{Config, Profiles, Server};
use tokio::io::{AsyncReadExt, AsyncWriteExt};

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

/// A stand-in slicer: records its arguments, then writes `fixture` to the
/// path after `--export-3mf` (or fails, if `fixture` is "FAIL").
fn fake_slicer(dir: &Path, fixture: &Path) -> std::path::PathBuf {
    let script = dir.join("orca-slicer");
    let log = dir.join("args.log");
    std::fs::write(
        &script,
        format!(
            r#"#!/bin/sh
printf '%s\n' "$@" > '{log}'
out=""
while [ $# -gt 0 ]; do
  if [ "$1" = "--export-3mf" ]; then out="$2"; fi
  shift
done
if [ "$(cat '{fixture}')" = "FAIL" ]; then echo "Slicing failed: object outside the plate" >&2; exit 3; fi
cp '{fixture}' "$out"
"#,
            log = log.display(),
            fixture = fixture.display()
        ),
    )
    .unwrap();
    std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o755)).unwrap();
    script
}

async fn start(dir: &Path, fixture: &[u8], profiles: bool) -> std::net::SocketAddr {
    let fixture_path = dir.join("fixture.bin");
    std::fs::write(&fixture_path, fixture).unwrap();
    let profiles = profiles.then(|| {
        let p = dir.join("profiles");
        std::fs::create_dir_all(&p).unwrap();
        for f in ["machine.json", "process.json", "filament_pla.json"] {
            std::fs::write(p.join(f), "{}").unwrap();
        }
        Profiles::from_dir(&p).unwrap()
    });
    let config = Config {
        work_dir: None,
        slicer: Some(fake_slicer(dir, &fixture_path)),
        profiles,
        force_profiles: false,
        token: Some("s3cret-token-123456".into()),
        data_dir: None,
        name: "test-pc".into(),
        max_body: 64 * 1024,
        slice_timeout: Duration::from_secs(20),
    };
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(Server::new(config).serve(listener));
    addr
}

/// Minimal client: returns (status, body).
async fn call(
    addr: std::net::SocketAddr,
    method: &str,
    path: &str,
    token: Option<&str>,
    body: &[u8],
) -> (u16, Vec<u8>) {
    let mut s = tokio::net::TcpStream::connect(addr).await.unwrap();
    let auth = token.map_or(String::new(), |t| format!("Authorization: Bearer {t}\r\n"));
    let head = format!(
        "{method} {path} HTTP/1.1\r\nHost: x\r\n{auth}Content-Length: {}\r\n\r\n",
        body.len()
    );
    s.write_all(head.as_bytes()).await.unwrap();
    s.write_all(body).await.unwrap();
    let mut out = Vec::new();
    s.read_to_end(&mut out).await.unwrap();
    let end = out.windows(4).position(|w| w == b"\r\n\r\n").unwrap();
    let status = std::str::from_utf8(&out[9..12]).unwrap().parse().unwrap();
    (status, out[end + 4..].to_vec())
}

const TOKEN: Option<&str> = Some("s3cret-token-123456");
const STL: &[u8] = b"solid c\n facet normal 0 0 1\n outer loop\n vertex 0 0 0\n vertex 20 0 0\n vertex 0 20 0\n endloop\n endfacet\nendsolid\n";

#[tokio::test]
async fn health_needs_the_token() {
    let dir = tempfile::tempdir().unwrap();
    let addr = start(dir.path(), &sliced_3mf(), true).await;
    let (status, _) = call(addr, "GET", "/v1/health", None, b"").await;
    assert_eq!(status, 401);
    let (status, _) = call(addr, "GET", "/v1/health", Some("wrong"), b"").await;
    assert_eq!(status, 401);
    let (status, body) = call(addr, "GET", "/v1/health", TOKEN, b"").await;
    assert_eq!(status, 200);
    let h: p1s_explore::slicer::Health = serde_json::from_slice(&body).unwrap();
    assert!(h.ok && h.mesh_profiles);
    assert_eq!(h.slicer, "OrcaSlicer");
    let (status, _) = call(addr, "GET", "/nope", TOKEN, b"").await;
    assert_eq!(status, 404);
    let (status, _) = call(addr, "GET", "/v1/slice", TOKEN, b"").await;
    assert_eq!(status, 405);
}

#[tokio::test]
async fn slices_an_stl_with_the_profiles() {
    let dir = tempfile::tempdir().unwrap();
    let sliced = sliced_3mf();
    let addr = start(dir.path(), &sliced, true).await;
    let (status, body) = call(addr, "POST", "/v1/slice?name=My%20Clip.stl", TOKEN, STL).await;
    assert_eq!(status, 200, "{}", String::from_utf8_lossy(&body));
    assert_eq!(body, sliced);
    let args = std::fs::read_to_string(dir.path().join("args.log")).unwrap();
    let args: Vec<&str> = args.lines().collect();
    assert_eq!(&args[..4], ["--orient", "1", "--arrange", "1"]);
    assert!(
        args[5].ends_with("machine.json;") || args[5].contains("machine.json;"),
        "{args:?}"
    );
    assert!(args.contains(&"--load-filaments"));
    assert!(args.last().unwrap().ends_with("My_Clip.stl"), "{args:?}");
}

#[tokio::test]
async fn refuses_what_it_cant_slice() {
    let dir = tempfile::tempdir().unwrap();
    let addr = start(dir.path(), &sliced_3mf(), false).await;
    // No profiles: meshes are refused with a reason, before the slicer runs.
    let (status, body) = call(addr, "POST", "/v1/slice?name=a.stl", TOKEN, STL).await;
    assert_eq!(status, 422);
    assert!(String::from_utf8_lossy(&body).contains("profiles"));
    assert!(!dir.path().join("args.log").exists());
    // Already sliced, junk, empty, too big.
    let (status, _) = call(addr, "POST", "/v1/slice?name=a.gcode.3mf", TOKEN, &sliced_3mf()).await;
    assert_eq!(status, 422);
    let (status, _) = call(addr, "POST", "/v1/slice?name=a.pdf", TOKEN, b"%PDF").await;
    assert_eq!(status, 422);
    let (status, _) = call(addr, "POST", "/v1/slice?name=a.stl", TOKEN, b"").await;
    assert_eq!(status, 400);
    let (status, _) = call(addr, "POST", "/v1/slice?name=a.stl", TOKEN, &vec![b's'; 70 * 1024]).await;
    assert_eq!(status, 413);
}

#[tokio::test]
async fn reports_slicer_failures() {
    let dir = tempfile::tempdir().unwrap();
    let addr = start(dir.path(), b"FAIL", true).await;
    let (status, body) = call(addr, "POST", "/v1/slice?name=a.stl", TOKEN, STL).await;
    assert_eq!(status, 502);
    let msg = String::from_utf8_lossy(&body);
    assert!(
        msg.contains("outside the plate") && msg.contains("exited with 3"),
        "{msg}"
    );

    // A slicer that "succeeds" but writes something unsliced.
    let dir = tempfile::tempdir().unwrap();
    let addr = start(dir.path(), b"not a zip", true).await;
    let (status, _) = call(addr, "POST", "/v1/slice?name=a.stl", TOKEN, STL).await;
    assert_eq!(status, 502);
}

/// A wrong token is answered from the headers alone: the server doesn't wait
/// for (or read) the upload, so nobody can make it take in a big file.
#[tokio::test]
async fn rejects_a_wrong_token_before_the_upload() {
    let dir = tempfile::tempdir().unwrap();
    let addr = start(dir.path(), &sliced_3mf(), true).await;
    let mut s = tokio::net::TcpStream::connect(addr).await.unwrap();
    // Declares 60 KB (under the limit) but sends none of it.
    s.write_all(
        b"POST /v1/slice?name=a.stl HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer nope\r\nContent-Length: 61440\r\n\r\n",
    )
    .await
    .unwrap();
    let mut out = Vec::new();
    tokio::time::timeout(Duration::from_secs(5), s.read_to_end(&mut out))
        .await
        .expect("answered without waiting for the body")
        .unwrap();
    assert_eq!(&out[9..12], b"401");
    assert!(!dir.path().join("args.log").exists());
}

#[tokio::test]
async fn converts_a_ply_to_stl_before_slicing() {
    let dir = tempfile::tempdir().unwrap();
    let sliced = sliced_3mf();
    let addr = start(dir.path(), &sliced, true).await;
    let ply = b"ply\nformat ascii 1.0\nelement vertex 3\nproperty float x\nproperty float y\nproperty float z\nelement face 1\nproperty list uchar int vertex_indices\nend_header\n0 0 0\n20 0 0\n0 20 0\n3 0 1 2\n";
    let (status, body) = call(addr, "POST", "/v1/slice?name=bracket.ply", TOKEN, ply).await;
    assert_eq!(status, 200, "{}", String::from_utf8_lossy(&body));
    assert_eq!(body, sliced);
    let args = std::fs::read_to_string(dir.path().join("args.log")).unwrap();
    assert!(args.lines().last().unwrap().ends_with("bracket.stl"), "{args}");

    // A PLY that can't be read is refused before the slicer runs.
    std::fs::remove_file(dir.path().join("args.log")).unwrap();
    let (status, body) = call(
        addr,
        "POST",
        "/v1/slice?name=bad.ply",
        TOKEN,
        b"ply\nformat ascii 1.0\n",
    )
    .await;
    assert_eq!(status, 422);
    assert!(String::from_utf8_lossy(&body).contains("couldn't read bad.ply"));
    assert!(!dir.path().join("args.log").exists());
}

// ---- Version 2: pairing over TLS, frame analysis, no slicer ----

async fn start_paired(dir: &Path) -> (std::net::SocketAddr, String) {
    let id = p1s_slicer::tls::Identity::load_or_create(dir, &[]).unwrap();
    let config = Config {
        work_dir: None,
        slicer: None,
        profiles: None,
        force_profiles: false,
        token: None,
        data_dir: Some(dir.to_path_buf()),
        name: "arch-pc".into(),
        max_body: 1024 * 1024,
        slice_timeout: Duration::from_secs(5),
    };
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(Server::new(config).serve_with(listener, Some(id.acceptor().unwrap())));
    (addr, id.fingerprint())
}

/// The iPad's side: TLS pinned to `fingerprint`, one request.
async fn call_tls(
    addr: std::net::SocketAddr,
    fingerprint: &str,
    method: &str,
    path: &str,
    token: Option<&str>,
    body: &[u8],
) -> std::io::Result<(u16, Vec<u8>)> {
    let pin = bambu_tls::CertPin::pinned(bambu_tls::Fingerprint::from_hex(fingerprint).unwrap());
    let connector = tokio_rustls::TlsConnector::from(bambu_tls::client_config(pin));
    let tcp = tokio::net::TcpStream::connect(addr).await?;
    let mut s = connector
        .connect(bambu_tls::server_name("p1s-server").unwrap(), tcp)
        .await?;
    let auth = token.map_or(String::new(), |t| format!("Authorization: Bearer {t}\r\n"));
    let head = format!(
        "{method} {path} HTTP/1.1\r\nHost: x\r\n{auth}Content-Length: {}\r\n\r\n",
        body.len()
    );
    s.write_all(head.as_bytes()).await?;
    s.write_all(body).await?;
    let mut out = Vec::new();
    let _ = s.read_to_end(&mut out).await;
    let end = out.windows(4).position(|w| w == b"\r\n\r\n").unwrap();
    let status = std::str::from_utf8(&out[9..12]).unwrap().parse().unwrap();
    Ok((status, out[end + 4..].to_vec()))
}

#[tokio::test]
async fn pairs_over_tls_and_analyses_frames() {
    let dir = tempfile::tempdir().unwrap();
    let (addr, fp) = start_paired(dir.path()).await;

    // Another certificate is refused by the pinned client.
    let other = p1s_slicer::tls::Identity::generate(&[]).unwrap().fingerprint();
    assert!(call_tls(addr, &other, "GET", "/v1/health", None, b"").await.is_err());

    // Nothing works without a token, and there is no code open yet.
    let (status, _) = call_tls(addr, &fp, "GET", "/v1/health", None, b"").await.unwrap();
    assert_eq!(status, 401);
    let store = p1s_slicer::devices::DeviceStore::open(dir.path());
    let ask = |code: &str| serde_json::json!({"code": code, "device_name": "Test iPad"}).to_string();
    let wrong = p1s_explore::pairing::make_code(&fp, 1).unwrap();
    let (status, body) = call_tls(addr, &fp, "POST", "/v1/pair", None, ask(&wrong).as_bytes())
        .await
        .unwrap();
    assert_eq!(status, 403, "{}", String::from_utf8_lossy(&body));

    // `p1s-server pair` opens a code; the app reads it and pairs.
    let secret = store.open_pairing().unwrap();
    let code = p1s_explore::pairing::make_code(&fp, secret).unwrap();
    let ticket =
        p1s_explore::pairing::parse(&p1s_explore::pairing::qr_link("127.0.0.1", addr.port(), &code, &fp)).unwrap();
    assert!(ticket.accepts(&fp) && !ticket.accepts(&other));
    let (status, body) = call_tls(addr, &fp, "POST", "/v1/pair", None, ask(&ticket.code).as_bytes())
        .await
        .unwrap();
    assert_eq!(status, 200, "{}", String::from_utf8_lossy(&body));
    let reply: serde_json::Value = serde_json::from_slice(&body).unwrap();
    let token = reply["token"].as_str().unwrap().to_string();
    assert_eq!(reply["name"], "arch-pc");
    // The code is used up.
    let (status, _) = call_tls(addr, &fp, "POST", "/v1/pair", None, ask(&ticket.code).as_bytes())
        .await
        .unwrap();
    assert_eq!(status, 403);

    let (status, body) = call_tls(addr, &fp, "GET", "/v1/health", Some(&token), b"")
        .await
        .unwrap();
    assert_eq!(status, 200);
    let h: p1s_explore::slicer::Health = serde_json::from_slice(&body).unwrap();
    assert!(h.detect && !h.mesh_profiles);
    assert_eq!((h.name.as_str(), h.slicer.as_str()), ("arch-pc", ""));

    // No slicer: slicing is refused with a reason.
    let (status, body) = call_tls(addr, &fp, "POST", "/v1/slice?name=a.stl", Some(&token), STL)
        .await
        .unwrap();
    assert_eq!(status, 501, "{}", String::from_utf8_lossy(&body));

    // A demo camera frame comes back as the detector's measurements.
    let sim = p1s_mock::SimState::demo(1.0);
    let jpeg = p1s_mock::frame::render(&sim, 1);
    let (status, body) = call_tls(addr, &fp, "POST", "/v1/detect/frame", Some(&token), &jpeg)
        .await
        .unwrap();
    assert_eq!(status, 200, "{}", String::from_utf8_lossy(&body));
    let sample: p1s_watch::sample::FrameSample = serde_json::from_slice(&body).unwrap();
    assert!(sample.is_valid());
    assert!(body.len() < 4000);
    let (status, _) = call_tls(addr, &fp, "POST", "/v1/detect/frame", Some(&token), b"not a jpeg")
        .await
        .unwrap();
    assert_eq!(status, 422);

    // Unpairing from the terminal takes effect at once.
    p1s_slicer::devices::DeviceStore::open(dir.path()).unpair(None).unwrap();
    let (status, _) = call_tls(addr, &fp, "GET", "/v1/health", Some(&token), b"")
        .await
        .unwrap();
    assert_eq!(status, 401);
}
