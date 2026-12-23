//! `p1s-slicer`: a small slice server for a computer you own.
//!
//! The iPad can't slice. This program runs on your PC or Steam Deck, takes an
//! STL / OBJ / STEP / unsliced 3MF over the local network, runs the
//! command-line mode of OrcaSlicer or Bambu Studio with your P1S profiles,
//! and sends back a `.gcode.3mf`. The protocol is in `p1s_explore::slicer`.
//!
//! Version 2 is also the "PC server": over HTTPS with a certificate the iPad
//! pins, it pairs iPads with a one-time code (see `p1s_explore::pairing`)
//! and analyses camera frames for the app's failure detection, so the iPad
//! does less work. Slicing is optional: without OrcaSlicer or Bambu Studio
//! installed, the server still pairs and analyses frames.
//!
//! It is deliberately small: HTTP/1.1, one request per connection, one
//! slice at a time, a device token on every request. Run it on your home
//! network only; don't forward its port to the internet.

pub mod devices;
pub mod tls;

use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use p1s_explore::files::FileKind;
use p1s_explore::pairing::{DETECT_PATH, PAIR_PATH};
use p1s_explore::slicer::{Health, HEALTH_PATH, SLICE_PATH};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use tokio::net::TcpListener;
use tokio::sync::{Semaphore, SemaphorePermit};

use devices::DeviceStore;

/// Printer, process and filament settings for slicing meshes. Each file must
/// be a complete preset (no `inherits`), as the slicer's CLI requires.
#[derive(Debug, Clone)]
pub struct Profiles {
    pub machine: PathBuf,
    pub process: PathBuf,
    pub filaments: Vec<PathBuf>,
}

impl Profiles {
    /// `machine.json`, `process.json` and any `filament*.json` in `dir`.
    pub fn from_dir(dir: &Path) -> Option<Self> {
        let machine = dir.join("machine.json");
        let process = dir.join("process.json");
        if !machine.is_file() || !process.is_file() {
            return None;
        }
        let mut filaments: Vec<PathBuf> = std::fs::read_dir(dir)
            .ok()?
            .flatten()
            .map(|e| e.path())
            .filter(|p| {
                p.file_name()
                    .and_then(|n| n.to_str())
                    .is_some_and(|n| n.starts_with("filament") && n.ends_with(".json"))
            })
            .collect();
        filaments.sort();
        Some(Self {
            machine,
            process,
            filaments,
        })
    }
}

#[derive(Debug, Clone)]
pub struct Config {
    /// Path to `orca-slicer` / `bambu-studio` (or `.exe`). Without one the
    /// server pairs and analyses frames but doesn't slice.
    pub slicer: Option<PathBuf>,
    pub profiles: Option<Profiles>,
    /// Also apply `profiles` to 3MF projects instead of their own settings.
    pub force_profiles: bool,
    /// The plain-HTTP server's shared token. `None` with pairing: only
    /// paired devices' tokens are accepted.
    pub token: Option<String>,
    /// Where `devices.json` and `pairing.json` live. `None` turns pairing off.
    pub data_dir: Option<PathBuf>,
    /// The computer's name, shown in the app.
    pub name: String,
    pub max_body: usize,
    pub slice_timeout: Duration,
    /// Where each job's files go. `None` uses the system temp folder. A
    /// Flatpak slicer can't see the host's /tmp, so the CLI uses its data folder.
    pub work_dir: Option<PathBuf>,
}

impl Config {
    pub fn slicer_name(&self) -> String {
        let Some(slicer) = &self.slicer else {
            return String::new();
        };
        let stem = slicer
            .file_name()
            .and_then(|s| s.to_str())
            .unwrap_or("slicer")
            .to_ascii_lowercase();
        if stem.contains("orca") {
            "OrcaSlicer".into()
        } else if stem.contains("bambu") {
            "Bambu Studio".into()
        } else {
            stem
        }
    }
}

/// Purge settings from the app, passed as `?purge=<0..1>` (how lean, see
/// `p1s_make::purge`) and `?into=infill,support`. The server works out the
/// matrix itself from the filaments it loads, so its size always matches.
/// An explicit `?flush=` matrix (row by row, mm³) is still accepted.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct PurgeOptions {
    pub matrix: Vec<f64>,
    /// How lean to plan, 0 cautious to 1 lean, when the server plans.
    pub lean: Option<f64>,
    pub into_infill: bool,
    pub into_support: bool,
}

impl PurgeOptions {
    pub fn from_query(query: &[(String, String)]) -> Option<Self> {
        let flush = query.iter().find(|(k, _)| k == "flush").map(|(_, v)| v.as_str());
        let into = query
            .iter()
            .find(|(k, _)| k == "into")
            .map(|(_, v)| v.as_str())
            .unwrap_or("");
        let matrix: Vec<f64> = flush
            .map(|f| {
                f.split(',')
                    .filter_map(|v| v.trim().parse::<f64>().ok())
                    .filter(|v| v.is_finite() && *v >= 0.0 && *v <= 2000.0)
                    .collect()
            })
            .unwrap_or_default();
        let n = (matrix.len() as f64).sqrt() as usize;
        let matrix = if n * n == matrix.len() && n <= 16 {
            matrix
        } else {
            Vec::new()
        };
        let lean = query
            .iter()
            .find(|(k, _)| k == "purge")
            .and_then(|(_, v)| v.trim().parse::<f64>().ok())
            .filter(|v| v.is_finite())
            .map(|v| v.clamp(0.0, 1.0));
        let opts = Self {
            matrix,
            lean,
            into_infill: into.split(',').any(|v| v == "infill"),
            into_support: into.split(',').any(|v| v == "support"),
        };
        (opts != Self::default()).then_some(opts)
    }

    /// Plans the matrix for these filament colours (`RRGGBB`), when the app
    /// asked the server to plan and there are at least two.
    pub fn plan_for(&mut self, colors: &[String]) {
        if let Some(lean) = self.lean {
            if colors.len() >= 2 && colors.len() <= 16 {
                self.matrix = p1s_make::purge::plan(colors, 1, lean, 0.0)
                    .matrix
                    .into_iter()
                    .flatten()
                    .collect();
            }
        }
    }

    /// The process preset with these settings laid over it, in the keys
    /// OrcaSlicer and Bambu Studio presets use.
    pub fn overlay(&self, process_json: &str) -> Result<String, String> {
        let mut v: serde_json::Value =
            serde_json::from_str(process_json).map_err(|e| format!("process preset: {e}"))?;
        let obj = v.as_object_mut().ok_or("process preset isn't a JSON object")?;
        if !self.matrix.is_empty() {
            let m: Vec<serde_json::Value> = self
                .matrix
                .iter()
                .map(|x| serde_json::Value::String(format!("{x:.0}")))
                .collect();
            obj.insert("flush_volumes_matrix".into(), serde_json::Value::Array(m));
            obj.insert("flush_multiplier".into(), serde_json::Value::String("1".into()));
        }
        if self.into_infill {
            obj.insert("flush_into_infill".into(), serde_json::Value::String("1".into()));
        }
        if self.into_support {
            obj.insert("flush_into_support".into(), serde_json::Value::String("1".into()));
        }
        serde_json::to_string_pretty(&v).map_err(|e| e.to_string())
    }
}

/// A filament preset's colour as `RRGGBB`, from `default_filament_colour`
/// (a string or a one-item list, `#RRGGBB`).
pub fn filament_colour(preset_json: &str) -> Option<String> {
    let v: serde_json::Value = serde_json::from_str(preset_json).ok()?;
    let c = v.get("default_filament_colour")?;
    let s = c.as_str().or_else(|| c.as_array()?.first()?.as_str())?;
    let hex = s.trim().trim_start_matches('#');
    (hex.len() >= 6 && hex[..6].chars().all(|c| c.is_ascii_hexdigit())).then(|| hex[..6].to_uppercase())
}

/// The slicer's command line for one job.
pub fn slicer_args(config: &Config, kind: FileKind, input: &Path, output: &Path) -> Result<Vec<OsString>, String> {
    slicer_args_with(config, kind, input, output, None)
}

/// As [`slicer_args`], with a process preset to use in place of the
/// profile's own (the purge overlay).
pub fn slicer_args_with(
    config: &Config,
    kind: FileKind,
    input: &Path,
    output: &Path,
    process: Option<&Path>,
) -> Result<Vec<OsString>, String> {
    let mut args: Vec<OsString> = Vec::new();
    let use_profiles = match kind {
        FileKind::Mesh => {
            if config.profiles.is_none() {
                return Err(
                    "this server has no P1S profiles, so it can only slice 3MF projects. Put machine.json, process.json and filament.json in its profiles folder"
                        .into(),
                );
            }
            args.extend(["--orient", "1", "--arrange", "1"].map(OsString::from));
            true
        }
        FileKind::Project => config.force_profiles && config.profiles.is_some(),
        _ => return Err(UNSUPPORTED.into()),
    };
    if use_profiles {
        let p = config.profiles.as_ref().unwrap();
        // The CLI wants the machine file before the process file.
        let mut settings = p.machine.clone().into_os_string();
        settings.push(";");
        settings.push(process.unwrap_or(&p.process).as_os_str());
        args.push("--load-settings".into());
        args.push(settings);
        if !p.filaments.is_empty() {
            let mut f = OsString::new();
            for (i, path) in p.filaments.iter().enumerate() {
                if i > 0 {
                    f.push(";");
                }
                f.push(path.as_os_str());
            }
            args.push("--load-filaments".into());
            args.push(f);
        }
    }
    args.extend(["--slice", "0", "--export-3mf"].map(OsString::from));
    args.push(output.as_os_str().to_owned());
    args.push(input.as_os_str().to_owned());
    Ok(args)
}

// ------------------------------------------------------------------ HTTP

struct HttpRequest {
    method: String,
    path: String,
    query: Vec<(String, String)>,
    headers: Vec<(String, String)>,
    body: Vec<u8>,
}

impl HttpRequest {
    fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case(name))
            .map(|(_, v)| v.as_str())
    }
}

pub struct HttpResponse {
    pub status: u16,
    pub content_type: &'static str,
    pub body: Vec<u8>,
}

fn json(status: u16, value: serde_json::Value) -> HttpResponse {
    HttpResponse {
        status,
        content_type: "application/json",
        body: serde_json::to_vec(&value).unwrap_or_default(),
    }
}

fn error(status: u16, message: impl Into<String>) -> HttpResponse {
    json(status, serde_json::json!({ "error": message.into() }))
}

fn reason(status: u16) -> &'static str {
    match status {
        200 => "OK",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        409 => "Conflict",
        501 => "Not Implemented",
        404 => "Not Found",
        408 => "Request Timeout",
        405 => "Method Not Allowed",
        411 => "Length Required",
        413 => "Payload Too Large",
        422 => "Unprocessable Entity",
        500 => "Internal Server Error",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        504 => "Gateway Timeout",
        _ => "Status",
    }
}

const MAX_HEADER: usize = 16 * 1024;
const HEADER_TIMEOUT: Duration = Duration::from_secs(30);

/// How long an upload of `len` bytes may take: two minutes, plus time at
/// 64 KB/s (about 0.5 Mbit/s). One limit for every size used to cut off a
/// 100 MB mesh on slow Wi-Fi after two minutes.
fn body_timeout(len: usize) -> Duration {
    Duration::from_secs(120 + (len / (64 * 1024)) as u64)
}

/// Read one request. `Err` carries the response to send instead.
///
/// `before_body` sees the request line and headers before any of the body is
/// read, so a wrong token or a busy server is answered at once instead of
/// after a 100 MB upload.
async fn read_request<T, S: AsyncRead + Unpin>(
    stream: &mut S,
    max_body: usize,
    before_body: impl FnOnce(&HttpRequest) -> Result<T, HttpResponse>,
) -> Result<(HttpRequest, T), HttpResponse> {
    let mut buf = Vec::with_capacity(4096);
    // The headers are small: a client that can't send them in this time is
    // stuck or stalling on purpose.
    let header_end = tokio::time::timeout(HEADER_TIMEOUT, async {
        loop {
            let mut chunk = [0u8; 4096];
            let n = stream
                .read(&mut chunk)
                .await
                .map_err(|_| error(400, "connection error"))?;
            if n == 0 {
                return Err(error(400, "connection closed early"));
            }
            buf.extend_from_slice(&chunk[..n]);
            if let Some(i) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
                return Ok(i);
            }
            if buf.len() > MAX_HEADER {
                return Err(error(400, "headers too long"));
            }
        }
    })
    .await
    .map_err(|_| error(408, "the request was too slow"))??;
    let head = std::str::from_utf8(&buf[..header_end]).map_err(|_| error(400, "bad request"))?;
    let mut lines = head.split("\r\n");
    let mut first = lines.next().unwrap_or("").split(' ');
    let method = first.next().unwrap_or("").to_string();
    let target = first.next().unwrap_or("").to_string();
    let headers: Vec<(String, String)> = lines
        .filter_map(|l| l.split_once(':'))
        .map(|(k, v)| (k.trim().to_string(), v.trim().to_string()))
        .collect();
    let (path, query) = match target.split_once('?') {
        Some((p, q)) => (p.to_string(), parse_query(q)),
        None => (target, Vec::new()),
    };
    let mut req = HttpRequest {
        method,
        path,
        query,
        headers,
        body: Vec::new(),
    };
    if req.header("transfer-encoding").is_some() {
        return Err(error(411, "send the file with a Content-Length"));
    }
    let len: usize = match req.header("content-length") {
        Some(v) => v.parse().map_err(|_| error(400, "bad Content-Length"))?,
        None => 0,
    };
    if len > max_body {
        return Err(error(
            413,
            format!("the file is bigger than {} MB", max_body / 1024 / 1024),
        ));
    }
    let gate = before_body(&req)?;
    let mut body = buf[header_end + 4..].to_vec();
    if body.len() < len {
        body.reserve(len - body.len());
        let mut rest = stream.take((len - body.len()) as u64);
        tokio::time::timeout(body_timeout(len), rest.read_to_end(&mut body))
            .await
            .map_err(|_| error(408, "the upload was too slow"))?
            .map_err(|_| error(400, "connection error"))?;
    }
    if body.len() < len {
        return Err(error(400, "the upload was cut off"));
    }
    body.truncate(len);
    req.body = body;
    Ok((req, gate))
}

fn parse_query(q: &str) -> Vec<(String, String)> {
    q.split('&')
        .filter_map(|kv| {
            let (k, v) = kv.split_once('=').unwrap_or((kv, ""));
            let v = v.replace('+', " ");
            let v = percent_decode(&v)?;
            Some((k.to_string(), v))
        })
        .collect()
}

fn percent_decode(s: &str) -> Option<String> {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' {
            let hex = s.get(i + 1..i + 3)?;
            out.push(u8::from_str_radix(hex, 16).ok()?);
            i += 3;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

fn token_ok(given: Option<&str>, expected: &str) -> bool {
    let Some(given) = given.and_then(|h| h.strip_prefix("Bearer ")) else {
        return false;
    };
    // Same time whatever the first wrong byte is.
    p1s_explore::pairing::constant_eq(given.trim().as_bytes(), expected.as_bytes()) && !expected.is_empty()
}

/// A camera frame for analysis is at most this big.
const MAX_FRAME: usize = 8 * 1024 * 1024;
/// Width frames are analysed at. Wider than the iPad's 320, for a little
/// more detail in small parts.
const DETECT_WIDTH: usize = 640;
/// TLS handshakes that take longer than this are dropped.
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);
/// Connections open at once. A phone or two needs a handful; the cap keeps
/// something on the network that opens thousands from using up memory and
/// file handles.
const MAX_CONNECTIONS: usize = 64;

/// Shared state for every connection.
pub struct Server {
    config: Config,
    one_at_a_time: Semaphore,
    devices: Option<Mutex<DeviceStore>>,
    /// Frames being analysed at once; more are refused, not queued.
    detecting: Semaphore,
}

impl Server {
    pub fn new(config: Config) -> Arc<Self> {
        let devices = config.data_dir.as_deref().map(|d| Mutex::new(DeviceStore::open(d)));
        Arc::new(Self {
            config,
            one_at_a_time: Semaphore::new(1),
            devices,
            detecting: Semaphore::new(4),
        })
    }

    /// Accept plain-HTTP connections until the listener fails.
    pub async fn serve(self: Arc<Self>, listener: TcpListener) -> std::io::Result<()> {
        self.serve_with(listener, None).await
    }

    /// Accept connections, over TLS when `tls` is given.
    pub async fn serve_with(
        self: Arc<Self>,
        listener: TcpListener,
        tls: Option<tokio_rustls::TlsAcceptor>,
    ) -> std::io::Result<()> {
        let open = Arc::new(Semaphore::new(MAX_CONNECTIONS));
        loop {
            let (stream, peer) = listener.accept().await?;
            // Over the cap: close at once rather than queue.
            let Ok(permit) = open.clone().try_acquire_owned() else {
                drop(stream);
                continue;
            };
            let me = self.clone();
            let tls = tls.clone();
            tokio::spawn(async move {
                let _permit = permit;
                let result = match tls {
                    Some(acceptor) => match tokio::time::timeout(HANDSHAKE_TIMEOUT, acceptor.accept(stream)).await {
                        Ok(Ok(s)) => me.connection(s).await,
                        // Port scans and clients that don't pin this
                        // certificate end here; not worth a log line.
                        _ => Ok(()),
                    },
                    None => me.connection(stream).await,
                };
                if let Err(e) = result {
                    eprintln!("{peer}: {e}");
                }
            });
        }
    }

    /// The bearer token is a paired device's, or the plain server's token.
    fn authorized(&self, header: Option<&str>) -> bool {
        if let Some(t) = &self.config.token {
            if token_ok(header, t) {
                return true;
            }
        }
        let Some(given) = header.and_then(|h| h.strip_prefix("Bearer ")) else {
            return false;
        };
        let Some(store) = &self.devices else {
            return false;
        };
        let mut store = store.lock().unwrap_or_else(|e| e.into_inner());
        // Read the file each time (it is a few hundred bytes), so
        // `p1s-server unpair` from a terminal takes effect at once.
        store.reload();
        store.check(given).is_some()
    }

    async fn connection<S: AsyncRead + AsyncWrite + Unpin>(&self, mut stream: S) -> std::io::Result<()> {
        // Check the token, and that no other slice is running, before the
        // upload is read. The permit is held until this slice is done.
        let gate = |req: &HttpRequest| -> Result<Option<SemaphorePermit<'_>>, HttpResponse> {
            if req.method == "POST" && req.path == PAIR_PATH {
                if self.devices.is_none() {
                    return Err(error(404, "this server doesn't pair. Start it without --plain"));
                }
                if req
                    .header("content-length")
                    .and_then(|v| v.parse::<usize>().ok())
                    .unwrap_or(0)
                    > 4096
                {
                    return Err(error(413, "too big"));
                }
                return Ok(None);
            }
            if !self.authorized(req.header("authorization")) {
                return Err(error(401, "wrong or missing token"));
            }
            if req.method == "POST" && req.path == DETECT_PATH {
                let len = req
                    .header("content-length")
                    .and_then(|v| v.parse::<usize>().ok())
                    .unwrap_or(0);
                if len > MAX_FRAME {
                    return Err(error(413, "the frame is too big"));
                }
                return match self.detecting.try_acquire() {
                    Ok(p) => Ok(Some(p)),
                    Err(_) => Err(error(503, "busy with other frames")),
                };
            }
            if req.method == "POST" && req.path == SLICE_PATH {
                return match self.one_at_a_time.try_acquire() {
                    Ok(p) => Ok(Some(p)),
                    Err(_) => Err(error(503, "already slicing another file. Try again when it's done")),
                };
            }
            Ok(None)
        };
        let response = match read_request(&mut stream, self.config.max_body, gate).await {
            Err(r) => r,
            Ok((req, _permit)) => self.handle(req).await,
        };
        let head = format!(
            "HTTP/1.1 {} {}\r\nContent-Type: {}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            response.status,
            reason(response.status),
            response.content_type,
            response.body.len()
        );
        stream.write_all(head.as_bytes()).await?;
        stream.write_all(&response.body).await?;
        stream.shutdown().await
    }

    /// Answer a request whose token was already checked, holding the slice
    /// permit if it is a slice.
    async fn handle(&self, req: HttpRequest) -> HttpResponse {
        match (req.method.as_str(), req.path.as_str()) {
            ("GET", HEALTH_PATH) => {
                let h = Health {
                    ok: true,
                    slicer: self.config.slicer_name(),
                    mesh_profiles: self.config.slicer.is_some() && self.config.profiles.is_some(),
                    version: env!("CARGO_PKG_VERSION").into(),
                    name: self.config.name.clone(),
                    detect: true,
                };
                json(200, serde_json::to_value(h).unwrap_or_default())
            }
            ("POST", PAIR_PATH) => self.pair(&req.body),
            ("POST", DETECT_PATH) => self.detect(req.body).await,
            ("POST", SLICE_PATH) => {
                let name = req
                    .query
                    .iter()
                    .find(|(k, _)| k == "name")
                    .map(|(_, v)| v.clone())
                    .unwrap_or_else(|| "model.stl".into());
                let purge = PurgeOptions::from_query(&req.query);
                self.slice(&name, req.body, purge).await
            }
            (_, HEALTH_PATH | SLICE_PATH | PAIR_PATH | DETECT_PATH) => error(405, "wrong method"),
            _ => error(404, "not found"),
        }
    }

    /// `{"code": "XXXXX-…", "device_name": "…"}` → `{"token": "…", "name": "…"}`.
    fn pair(&self, body: &[u8]) -> HttpResponse {
        #[derive(serde::Deserialize)]
        struct Ask {
            code: String,
            #[serde(default)]
            device_name: String,
        }
        let Some(store) = &self.devices else {
            return error(404, "this server doesn't pair");
        };
        let Ok(ask) = serde_json::from_slice::<Ask>(body) else {
            return error(400, "bad pairing request");
        };
        let Some((_, secret)) = p1s_explore::pairing::decode_code(&ask.code) else {
            return error(400, "that isn't a pairing code");
        };
        let mut store = store.lock().unwrap_or_else(|e| e.into_inner());
        match store.pair(secret, &ask.device_name) {
            Ok(token) => {
                println!("Paired {}", devices::clean_name(&ask.device_name));
                json(
                    200,
                    serde_json::json!({ "token": token, "name": self.config.name, "version": env!("CARGO_PKG_VERSION") }),
                )
            }
            Err(e) => {
                let status = match e {
                    devices::PairError::Io(_) => 500,
                    devices::PairError::TooMany => 409,
                    _ => 403,
                };
                error(status, e.message())
            }
        }
    }

    /// A camera frame (JPEG) → the measurements the iPad's detector uses.
    async fn detect(&self, body: Vec<u8>) -> HttpResponse {
        if body.is_empty() {
            return error(400, "no frame");
        }
        let sampled = tokio::task::spawn_blocking(move || p1s_watch::sample::sample_jpeg(&body, DETECT_WIDTH)).await;
        match sampled {
            Ok(Ok(sample)) => json(200, serde_json::to_value(sample).unwrap_or_default()),
            Ok(Err(e)) => error(422, format!("couldn't read that frame: {e}")),
            Err(_) => error(500, "the analysis stopped"),
        }
    }

    async fn slice(&self, name: &str, body: Vec<u8>, purge: Option<PurgeOptions>) -> HttpResponse {
        let Some(slicer) = self.config.slicer.clone() else {
            return error(
                501,
                "this computer has no slicer. Install OrcaSlicer or Bambu Studio and restart p1s-server",
            );
        };
        if body.is_empty() {
            return error(400, "the file is empty");
        }
        let kind = FileKind::sniff(name, &body);
        let mut body = body;
        let ext = match kind {
            FileKind::Project => "3mf",
            FileKind::Mesh => match meshconv::Format::detect(name, &body) {
                // Every mesh the converter reads is read here first, so a
                // broken one (cut off, faces pointing at missing corners,
                // coordinates that aren't numbers) gets a clear answer
                // instead of the slicer's exit code. What it writes is a
                // clean binary STL, which is what the slicer gets, except for
                // OBJ: OrcaSlicer reads its colours, which an STL would lose.
                Some(f) => {
                    let n = name.to_string();
                    let original = body;
                    let (converted, original) = tokio::task::spawn_blocking(move || {
                        let r = meshconv::convert(&n, &original, &|_| None);
                        (r, original)
                    })
                    .await
                    .unwrap_or_else(|_| (Err(meshconv::Error::Parse("the converter stopped".into())), Vec::new()));
                    match converted {
                        Ok(_) if f == meshconv::Format::Obj => {
                            body = original;
                            "obj"
                        }
                        Ok(c) => {
                            body = c.stl;
                            "stl"
                        }
                        Err(e) => return error(422, format!("couldn't read {name}: {e}")),
                    }
                }
                // STEP, which the slicer reads itself.
                None => mesh_ext(name),
            },
            FileKind::SlicedProject => return error(422, "that file is already sliced"),
            _ => return error(422, UNSUPPORTED),
        };
        let made = match &self.config.work_dir {
            Some(base) => std::fs::create_dir_all(base).and_then(|_| tempfile::tempdir_in(base)),
            None => tempfile::tempdir(),
        };
        let dir = match made {
            Ok(d) => d,
            Err(e) => return error(500, format!("can't make a work folder: {e}")),
        };
        let input = dir.path().join(format!("{}.{ext}", safe_stem(name)));
        let output = dir.path().join("sliced.gcode.3mf");
        if let Err(e) = tokio::fs::write(&input, &body).await {
            return error(500, format!("can't save the upload: {e}"));
        }
        // Planned purges go into a copy of the process preset; they only
        // apply when this server slices with its own profiles.
        let mut overlay = None;
        if let (Some(mut purge), Some(p)) = (purge, &self.config.profiles) {
            let mut colors = Vec::new();
            for f in &p.filaments {
                if let Ok(text) = tokio::fs::read_to_string(f).await {
                    colors.extend(filament_colour(&text));
                }
            }
            purge.plan_for(&colors);
            match tokio::fs::read_to_string(&p.process)
                .await
                .map_err(|e| e.to_string())
                .and_then(|s| purge.overlay(&s))
            {
                Ok(json) => {
                    let path = dir.path().join("process-purge.json");
                    if tokio::fs::write(&path, json).await.is_ok() {
                        overlay = Some(path);
                    }
                }
                Err(e) => eprintln!("purge settings not applied: {e}"),
            }
        }
        let args = match slicer_args_with(&self.config, kind, &input, &output, overlay.as_deref()) {
            Ok(a) => a,
            Err(m) => return error(422, m),
        };
        let mut cmd = tokio::process::Command::new(&slicer);
        cmd.args(&args)
            .current_dir(dir.path())
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::piped())
            .kill_on_drop(true);
        let child = match cmd.spawn() {
            Ok(c) => c,
            Err(e) => return error(500, format!("can't start {}: {e}", slicer.display())),
        };
        let out = match tokio::time::timeout(self.config.slice_timeout, child.wait_with_output()).await {
            Err(_) => return error(504, "slicing took too long and was stopped"),
            Ok(Err(e)) => return error(500, format!("the slicer failed: {e}")),
            Ok(Ok(o)) => o,
        };
        let sliced = tokio::fs::read(&output).await.ok();
        match sliced {
            Some(bytes) if FileKind::sniff("sliced.gcode.3mf", &bytes) == FileKind::SlicedProject => HttpResponse {
                status: 200,
                content_type: "application/octet-stream",
                body: bytes,
            },
            _ => {
                let stderr = String::from_utf8_lossy(&out.stderr);
                let tail: String = stderr
                    .lines()
                    .rev()
                    .filter(|l| !l.trim().is_empty())
                    .take(3)
                    .collect::<Vec<_>>()
                    .into_iter()
                    .rev()
                    .collect::<Vec<_>>()
                    .join(" / ");
                let code = out.status.code().map_or("a signal".to_string(), |c| c.to_string());
                error(
                    502,
                    if tail.is_empty() {
                        format!(
                            "{} exited with {code} and made no sliced file",
                            self.config.slicer_name()
                        )
                    } else {
                        format!("{} exited with {code}: {tail}", self.config.slicer_name())
                    },
                )
            }
        }
    }
}

const UNSUPPORTED: &str = "send an STL, OBJ, STEP, PLY, OFF, AMF, glTF, GLB or unsliced 3MF";

fn mesh_ext(name: &str) -> &'static str {
    let n = name.to_ascii_lowercase();
    if n.ends_with(".obj") {
        "obj"
    } else if n.ends_with(".step") || n.ends_with(".stp") {
        "step"
    } else {
        "stl"
    }
}

/// A file stem safe on every OS: ASCII letters, digits, `-` and `_`.
fn safe_stem(name: &str) -> String {
    let base = name.rsplit(['/', '\\']).next().unwrap_or(name);
    let stem = base.split('.').next().unwrap_or("");
    let s: String = stem
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() || c == '-' { c } else { '_' })
        .take(60)
        .collect();
    if s.trim_matches('_').is_empty() {
        "model".into()
    } else {
        s
    }
}

/// A new random token, 32 hex characters.
pub fn new_token() -> std::io::Result<String> {
    let mut b = [0u8; 16];
    getrandom::getrandom(&mut b).map_err(|e| std::io::Error::other(e.to_string()))?;
    Ok(b.iter().map(|x| format!("{x:02x}")).collect())
}

#[cfg(test)]
mod tests {

    #[test]
    fn purge_options_parse_and_overlay() {
        let q = vec![
            ("name".to_string(), "a.stl".to_string()),
            ("flush".to_string(), "0,300,120,0".to_string()),
            ("into".to_string(), "infill,support".to_string()),
        ];
        let o = PurgeOptions::from_query(&q).unwrap();
        assert_eq!(o.matrix, vec![0.0, 300.0, 120.0, 0.0]);
        assert!(o.into_infill && o.into_support);
        let json = o.overlay(r#"{"name":"0.20mm Standard","layer_height":"0.2"}"#).unwrap();
        let v: serde_json::Value = serde_json::from_str(&json).unwrap();
        assert_eq!(v["flush_volumes_matrix"][1], "300");
        assert_eq!(v["flush_into_infill"], "1");
        assert_eq!(v["layer_height"], "0.2", "the rest of the preset is kept");
        // Not square, negative, huge or junk: the matrix is dropped.
        for bad in ["1,2,3", "-5,0,0,0", "1e9,0,0,0", "a,b,c,d"] {
            let q = vec![("flush".to_string(), bad.to_string())];
            assert!(
                PurgeOptions::from_query(&q).is_none_or(|o| o.matrix.is_empty()),
                "{bad}"
            );
        }
        assert!(PurgeOptions::from_query(&[]).is_none());
        assert!(o.overlay("not json").is_err());

        // The server plans from its own filaments when asked to.
        let q = vec![("purge".to_string(), "0.8".to_string())];
        let mut o = PurgeOptions::from_query(&q).unwrap();
        o.plan_for(&["FFFFFF".into()]);
        assert!(o.matrix.is_empty(), "one colour needs no matrix");
        o.plan_for(&["FFFFFF".into(), "000000".into(), "FF0000".into()]);
        assert_eq!(o.matrix.len(), 9);
        assert_eq!(o.matrix[0], 0.0);
        assert!(o.matrix[1] > 0.0);
        assert_eq!(
            filament_colour(r##"{"default_filament_colour":["#ff8800"]}"##).as_deref(),
            Some("FF8800")
        );
        assert_eq!(
            filament_colour(r##"{"default_filament_colour":"#00AAFF"}"##).as_deref(),
            Some("00AAFF")
        );
        assert_eq!(filament_colour(r#"{"name":"x"}"#), None);
    }

    use super::*;

    fn config(profiles: bool) -> Config {
        Config {
            work_dir: None,
            slicer: Some("/opt/orca/orca-slicer".into()),
            profiles: profiles.then(|| Profiles {
                machine: "/p/machine.json".into(),
                process: "/p/process.json".into(),
                filaments: vec!["/p/filament.json".into()],
            }),
            force_profiles: false,
            token: Some("t".into()),
            data_dir: None,
            name: "PC".into(),
            max_body: 1024,
            slice_timeout: Duration::from_secs(1),
        }
    }

    fn strs(v: Vec<OsString>) -> Vec<String> {
        v.into_iter().map(|s| s.to_string_lossy().into_owned()).collect()
    }

    #[test]
    fn mesh_args_load_profiles() {
        let a = strs(
            slicer_args(
                &config(true),
                FileKind::Mesh,
                Path::new("/w/in.stl"),
                Path::new("/w/out.gcode.3mf"),
            )
            .unwrap(),
        );
        assert_eq!(
            a,
            [
                "--orient",
                "1",
                "--arrange",
                "1",
                "--load-settings",
                "/p/machine.json;/p/process.json",
                "--load-filaments",
                "/p/filament.json",
                "--slice",
                "0",
                "--export-3mf",
                "/w/out.gcode.3mf",
                "/w/in.stl"
            ]
        );
        assert!(slicer_args(&config(false), FileKind::Mesh, Path::new("a"), Path::new("b")).is_err());
    }

    #[test]
    fn projects_keep_their_own_settings_unless_forced() {
        let a = strs(slicer_args(&config(true), FileKind::Project, Path::new("in.3mf"), Path::new("o")).unwrap());
        assert_eq!(a, ["--slice", "0", "--export-3mf", "o", "in.3mf"]);
        let mut c = config(true);
        c.force_profiles = true;
        let a = strs(slicer_args(&c, FileKind::Project, Path::new("in.3mf"), Path::new("o")).unwrap());
        assert!(a.contains(&"--load-settings".to_string()));
        assert!(!a.contains(&"--arrange".to_string()));
    }

    #[test]
    fn tokens_and_names() {
        assert!(token_ok(Some("Bearer abc"), "abc"));
        assert!(!token_ok(Some("Bearer abd"), "abc"));
        assert!(!token_ok(Some("Bearer ab"), "abc"));
        assert!(!token_ok(Some("abc"), "abc"));
        assert!(!token_ok(None, "abc"));
        assert!(!token_ok(Some("Bearer "), ""));
        assert_eq!(safe_stem("../My Clip (v2).stl"), "My_Clip__v2_");
        assert_eq!(safe_stem("...stl"), "model");
        assert_eq!(new_token().unwrap().len(), 32);
        assert_eq!(percent_decode("a%20b%C3%BC").as_deref(), Some("a bü"));
        assert_eq!(percent_decode("bad%2"), None);
        assert_eq!(config(true).slicer_name(), "OrcaSlicer");
        let mut flatpak = config(true);
        flatpak.slicer = Some("/var/lib/flatpak/exports/bin/io.github.softfever.OrcaSlicer".into());
        assert_eq!(flatpak.slicer_name(), "OrcaSlicer");
        flatpak.slicer = Some("/var/lib/flatpak/exports/bin/com.bambulab.BambuStudio".into());
        assert_eq!(flatpak.slicer_name(), "Bambu Studio");
    }
}
