//! The Explore tab: find models on sites, download, slice, save and print.
//!
//! HTTP goes through [`HttpTransport`], implemented in Swift with
//! `URLSession`, so the system's proxy, VPN and certificate handling apply
//! and tests never touch the network.

use std::sync::{Arc, Mutex};

use p1s_explore::http::{Method, Request, Response, Transport};
use p1s_explore::{Config, Explore as Core, FileKind, Stage};

use crate::{on_runtime, P1sError, PrintLibrary, SavedModel};

// ---------------------------------------------------------------- transport

#[derive(Debug, Clone, uniffi::Record)]
pub struct HttpRequest {
    /// "GET" or "POST".
    pub method: String,
    pub url: String,
    pub headers: Vec<HttpHeader>,
    pub body: Vec<u8>,
    pub timeout_seconds: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct HttpHeader {
    pub name: String,
    pub value: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct HttpResponse {
    pub status: u16,
    pub headers: Vec<HttpHeader>,
    pub body: Vec<u8>,
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum TransportError {
    /// No response: offline, DNS, TLS, timeout.
    #[error("{message}")]
    Failed { message: String },
}

impl From<uniffi::UnexpectedUniFFICallbackError> for TransportError {
    fn from(e: uniffi::UnexpectedUniFFICallbackError) -> Self {
        Self::Failed { message: e.reason }
    }
}

/// Implemented in Swift. Called on a background thread that may block: send
/// the request, follow redirects, and return the whole response.
#[uniffi::export(with_foreign)]
pub trait HttpTransport: Send + Sync {
    fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError>;
}

struct Bridge(Arc<dyn HttpTransport>);

impl Transport for Bridge {
    fn send(&self, r: &Request) -> Result<Response, String> {
        let request = HttpRequest {
            method: match r.method {
                Method::Get => "GET".into(),
                Method::Post => "POST".into(),
            },
            url: r.url.clone(),
            headers: r
                .headers
                .iter()
                .map(|(name, value)| HttpHeader {
                    name: name.clone(),
                    value: value.clone(),
                })
                .collect(),
            body: r.body.clone(),
            timeout_seconds: r.timeout_seconds,
        };
        match self.0.send(request) {
            Ok(resp) => Ok(Response {
                status: resp.status,
                headers: resp
                    .headers
                    .into_iter()
                    .map(|h| (h.name.to_ascii_lowercase(), h.value))
                    .collect(),
                body: resp.body,
            }),
            Err(TransportError::Failed { message }) => Err(message),
        }
    }
}

impl From<p1s_explore::Error> for P1sError {
    fn from(e: p1s_explore::Error) -> Self {
        use p1s_explore::Error as E;
        let message = e.to_string();
        match e {
            E::NeedsKey(source_id) | E::Unauthorized(source_id) => Self::NeedsKey { message, source_id },
            E::NeedsSlicer { .. } => Self::NeedsSlicer { message },
            E::Slicer(_) => Self::Slicer { message },
            E::NotPrintable(_) | E::ThreeMf(_) => Self::NotPrintable { message },
            E::Transport(_) | E::Http { .. } | E::RateLimited(_) | E::BadResponse(_) => Self::Network { message },
            E::BrowserOnly(_) | E::Invalid(_) => Self::Invalid { message },
        }
    }
}

// ---------------------------------------------------------------- records

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum SourceKind {
    /// Searched and downloaded by the app through the site's official API.
    Api,
    /// Opened in the in-app browser; the person taps the site's Download.
    Browser,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct ExploreSource {
    pub id: String,
    pub name: String,
    pub kind: SourceKind,
    pub home_url: String,
    pub usual_files: String,
    pub needs_key: bool,
    pub key_help: Option<String>,
}

impl From<&p1s_explore::Source> for ExploreSource {
    fn from(s: &p1s_explore::Source) -> Self {
        Self {
            id: s.id.into(),
            name: s.name.into(),
            kind: match s.kind {
                p1s_explore::SourceKind::Api => SourceKind::Api,
                p1s_explore::SourceKind::Browser => SourceKind::Browser,
            },
            home_url: s.home_url.into(),
            usual_files: s.usual_files.into(),
            needs_key: s.needs_key,
            key_help: s.key_help.map(Into::into),
        }
    }
}

/// Every site the Explore tab offers, API sites first.
#[uniffi::export]
pub fn explore_sources() -> Vec<ExploreSource> {
    p1s_explore::sources::all().iter().map(Into::into).collect()
}

/// The page to open in the in-app browser for a site and search.
#[uniffi::export]
pub fn explore_browse_url(source_id: String, query: String) -> Option<String> {
    p1s_explore::sources::get(&source_id).map(|s| s.browse_url(&query))
}

/// Which site a page belongs to (for labelling a download), if any.
#[uniffi::export]
pub fn explore_source_for_url(url: String) -> Option<ExploreSource> {
    p1s_explore::sources::for_url(&url).map(Into::into)
}

/// Whether a download from the browser looks like something to print, by
/// name and MIME type. Lets the app catch the right downloads.
#[uniffi::export]
pub fn explore_is_model_download(file_name: String, mime_type: Option<String>) -> bool {
    if FileKind::from_name(&file_name).printable() {
        return true;
    }
    let mime = mime_type
        .as_deref()
        .map(|m| m.split(';').next().unwrap_or("").trim().to_ascii_lowercase());
    matches!(
        mime.as_deref(),
        Some(
            "model/stl"
                | "model/x.stl-binary"
                | "model/x.stl-ascii"
                | "model/3mf"
                | "application/vnd.ms-package.3dmanufacturing-3dmodel+xml"
                | "model/obj"
                | "model/step"
                | "model/gltf-binary"
                | "model/gltf+json"
                | "application/vnd.ms-pki.stl"
                | "application/sla"
                | "application/x-amf"
                | "application/zip"
                | "application/x-zip-compressed"
                | "application/gzip"
                | "application/x-gzip"
                | "application/x-tar"
                | "application/x-gtar"
        )
    )
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RemoteModel {
    pub source_id: String,
    pub id: String,
    pub name: String,
    pub creator: Option<String>,
    pub thumbnail_url: Option<String>,
    pub page_url: String,
    pub likes: Option<u64>,
    pub license: Option<String>,
}

impl From<p1s_explore::RemoteModel> for RemoteModel {
    fn from(m: p1s_explore::RemoteModel) -> Self {
        Self {
            source_id: m.source_id,
            id: m.id,
            name: m.name,
            creator: m.creator,
            thumbnail_url: m.thumbnail_url,
            page_url: m.page_url,
            likes: m.likes,
            license: m.license,
        }
    }
}

impl From<RemoteModel> for p1s_explore::RemoteModel {
    fn from(m: RemoteModel) -> Self {
        Self {
            source_id: m.source_id,
            id: m.id,
            name: m.name,
            creator: m.creator,
            thumbnail_url: m.thumbnail_url,
            page_url: m.page_url,
            likes: m.likes,
            license: m.license,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum RemoteFileKind {
    /// Ready to print (if it's for a P1S).
    Sliced,
    /// 3MF that needs slicing.
    Project,
    /// STL, OBJ, STEP, or a format converted to STL first: needs slicing.
    Mesh,
    /// ZIP, TAR or GZ: opened when printed.
    Archive,
    /// Plain G-code: not printable on a P1S from this app.
    Gcode,
    Other,
}

impl From<FileKind> for RemoteFileKind {
    fn from(k: FileKind) -> Self {
        match k {
            FileKind::SlicedProject => Self::Sliced,
            FileKind::Project => Self::Project,
            FileKind::Mesh => Self::Mesh,
            FileKind::Archive => Self::Archive,
            FileKind::Gcode => Self::Gcode,
            FileKind::Other => Self::Other,
        }
    }
}

impl From<RemoteFileKind> for FileKind {
    fn from(k: RemoteFileKind) -> Self {
        match k {
            RemoteFileKind::Sliced => Self::SlicedProject,
            RemoteFileKind::Project => Self::Project,
            RemoteFileKind::Mesh => Self::Mesh,
            RemoteFileKind::Archive => Self::Archive,
            RemoteFileKind::Gcode => Self::Gcode,
            RemoteFileKind::Other => Self::Other,
        }
    }
}

/// What a file is, from its name and bytes. The app uses it to send a sliced
/// 3MF to Print a file and everything else through `import_download`.
#[uniffi::export]
pub fn explore_sniff_file(file_name: String, bytes: Vec<u8>) -> RemoteFileKind {
    FileKind::sniff(&file_name, &bytes).into()
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RemoteFile {
    pub source_id: String,
    pub id: String,
    pub name: String,
    pub size: Option<u64>,
    pub download_url: String,
    pub kind: RemoteFileKind,
    /// The one Print picks when no file is chosen.
    pub recommended: bool,
}

/// Keys and slice server. The app keeps the tokens in the Keychain.
#[derive(Debug, Clone, Default, uniffi::Record)]
pub struct ExploreSettings {
    pub thingiverse_token: Option<String>,
    /// e.g. "192.168.1.20:8765"
    pub slicer_url: Option<String>,
    pub slicer_token: Option<String>,
}

impl From<ExploreSettings> for Config {
    fn from(s: ExploreSettings) -> Self {
        let clean = |v: Option<String>| v.map(|s| s.trim().to_string()).filter(|s| !s.is_empty());
        Self {
            thingiverse_token: clean(s.thingiverse_token),
            slicer_url: clean(s.slicer_url),
            slicer_token: clean(s.slicer_token),
            purge_query: None,
        }
    }
}

/// Check a slice server address the person typed; returns it normalised.
#[uniffi::export]
pub fn explore_normalize_slicer_url(input: String) -> Result<String, P1sError> {
    Ok(p1s_explore::slicer::normalize_url(&input)?)
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SlicerStatus {
    pub slicer: String,
    /// It can slice STL/OBJ/STEP, not only 3MF projects.
    pub mesh_profiles: bool,
    pub version: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PrepareStage {
    Downloading,
    Unpacking,
    /// Turning a PLY, OFF, AMF, glTF or GLB into an STL on the iPad.
    Converting,
    Slicing,
    Checking,
    Saving,
}

impl From<Stage> for PrepareStage {
    fn from(s: Stage) -> Self {
        match s {
            Stage::Downloading => Self::Downloading,
            Stage::Unpacking => Self::Unpacking,
            Stage::Converting => Self::Converting,
            Stage::Slicing => Self::Slicing,
            Stage::Checking => Self::Checking,
        }
    }
}

#[uniffi::export(with_foreign)]
pub trait PrepareObserver: Send + Sync {
    fn on_stage(&self, stage: PrepareStage);
}

/// A model saved to the library and ready to print.
#[derive(Debug, Clone, uniffi::Record)]
pub struct ReadyToPrint {
    pub model: SavedModel,
    /// The file inside the download that was used.
    pub picked_file: String,
    pub sliced_by_server: bool,
    /// The format the model was converted from ("PLY", "glTF", ...), if it
    /// wasn't a format the slicer reads.
    pub converted_from: Option<String>,
    /// What the conversion did, such as changing inches to millimetres.
    pub notes: Vec<String>,
    /// Reasons to ask before printing (sliced for another printer, or for an
    /// unknown one). Empty means one tap can print it.
    pub warnings: Vec<String>,
}

// ---------------------------------------------------------------- object

/// Search sites and turn their models into prints. One per app.
#[derive(uniffi::Object)]
pub struct Explore {
    transport: Arc<dyn HttpTransport>,
    config: Mutex<Config>,
    /// Tests point this at a fake; the app uses Thingiverse's real API.
    thingiverse_base: String,
}

impl Explore {
    fn config(&self) -> Config {
        self.config.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }

    /// Run blocking work (HTTP through Swift, unzip, slicing) off the async
    /// executors, on the library's runtime.
    async fn blocking<T: Send + 'static>(
        &self,
        f: impl FnOnce(&Core<'_>) -> Result<T, p1s_explore::Error> + Send + 'static,
    ) -> Result<T, P1sError> {
        let transport = Bridge(self.transport.clone());
        let config = self.config();
        let base = self.thingiverse_base.clone();
        let joined = on_runtime(async move {
            tokio::task::spawn_blocking(move || {
                let core = Core {
                    transport: &transport,
                    config: &config,
                    thingiverse_base: &base,
                };
                f(&core)
            })
            .await
        })
        .await;
        match joined {
            Ok(r) => Ok(r?),
            Err(e) if e.is_panic() => std::panic::resume_unwind(e.into_panic()),
            Err(_) => Err(P1sError::Invalid {
                message: "cancelled".into(),
            }),
        }
    }

    fn save(
        library: &PrintLibrary,
        prepared: p1s_explore::Prepared,
        source_site: Option<String>,
        source_url: Option<String>,
    ) -> Result<ReadyToPrint, P1sError> {
        let model = library.add_model(prepared.bytes, prepared.name, source_site, source_url)?;
        Ok(ReadyToPrint {
            model,
            picked_file: prepared.picked_file,
            sliced_by_server: prepared.sliced_by_server,
            converted_from: prepared.converted_from,
            notes: prepared.notes,
            warnings: prepared.warnings.iter().map(|w| w.message()).collect(),
        })
    }

    /// For tests: talk to a fake Thingiverse.
    pub fn with_thingiverse_base(
        transport: Arc<dyn HttpTransport>,
        settings: ExploreSettings,
        base: String,
    ) -> Arc<Self> {
        Arc::new(Self {
            transport,
            config: Mutex::new(settings.into()),
            thingiverse_base: base,
        })
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl Explore {
    #[uniffi::constructor]
    pub fn new(transport: Arc<dyn HttpTransport>, settings: ExploreSettings) -> Arc<Self> {
        Self::with_thingiverse_base(transport, settings, p1s_explore::thingiverse::API.into())
    }

    /// Call after the person edits keys or the slice server.
    pub fn set_settings(&self, settings: ExploreSettings) {
        let mut c = self.config.lock().unwrap_or_else(|e| e.into_inner());
        let purge = c.purge_query.take();
        *c = settings.into();
        c.purge_query = purge;
    }

    /// Purge planning for the next slices on the PC server (see
    /// [`crate::purge_plan`]), or `None` for the slicer's own amounts.
    pub fn set_purge(&self, plan: Option<PurgeRequest>) {
        let q = plan.map(|p| {
            // The server plans the matrix from the filaments it loads, so
            // only how lean to go is sent.
            let lean = if p.aggressiveness.is_finite() {
                p.aggressiveness.clamp(0.0, 1.0)
            } else {
                0.5
            };
            let mut into = Vec::new();
            if p.into_infill {
                into.push("infill");
            }
            if p.into_support {
                into.push("support");
            }
            let mut q = format!("purge={lean:.2}");
            if !into.is_empty() {
                q.push_str("&into=");
                q.push_str(&into.join(","));
            }
            q
        });
        self.config.lock().unwrap_or_else(|e| e.into_inner()).purge_query = q;
    }

    /// Search an API site; an empty query gives its popular models.
    /// `page` starts at 1.
    pub async fn search(&self, source_id: String, query: String, page: u32) -> Result<Vec<RemoteModel>, P1sError> {
        let models = self.blocking(move |c| c.search(&source_id, &query, page)).await?;
        Ok(models.into_iter().map(Into::into).collect())
    }

    /// A model's files, the one Print would pick marked `recommended`.
    pub async fn files(&self, model: RemoteModel) -> Result<Vec<RemoteFile>, P1sError> {
        let files = self.blocking(move |c| c.files(&model.into())).await?;
        let best = p1s_explore::files::pick_best(&files, |f| f.name.as_str()).map(|f| f.id.clone());
        Ok(files
            .into_iter()
            .map(|f| RemoteFile {
                recommended: best.as_deref() == Some(f.id.as_str()),
                source_id: f.source_id,
                id: f.id,
                name: f.name,
                size: f.size,
                download_url: f.download_url,
                kind: f.kind.into(),
            })
            .collect())
    }

    /// Reach the slice server and see what it can do.
    pub async fn slicer_status(&self) -> Result<SlicerStatus, P1sError> {
        let h = self.blocking(|c| c.slicer_health()).await?;
        Ok(SlicerStatus {
            slicer: h.slicer,
            mesh_profiles: h.mesh_profiles,
            version: h.version,
        })
    }

    /// The Print button on a search result: download the best file (or
    /// `file`), slice it if needed, and save it to the library. Then print it
    /// with `PrintLibrary::print_now`, after asking about any warnings.
    pub async fn get_printable(
        &self,
        model: RemoteModel,
        file: Option<RemoteFile>,
        library: Arc<PrintLibrary>,
        observer: Option<Arc<dyn PrepareObserver>>,
    ) -> Result<ReadyToPrint, P1sError> {
        let site = p1s_explore::sources::get(&model.source_id).map(|s| s.name.to_string());
        let page = model.page_url.clone();
        let obs = observer.clone();
        let prepared = self
            .blocking(move |c| {
                let file = file.map(|f| p1s_explore::RemoteFile {
                    source_id: f.source_id,
                    id: f.id,
                    name: f.name,
                    size: f.size,
                    download_url: f.download_url,
                    kind: f.kind.into(),
                });
                c.get_printable(&model.into(), file.as_ref(), &mut |s| {
                    if let Some(o) = &obs {
                        o.on_stage(s.into());
                    }
                })
            })
            .await?;
        if let Some(o) = &observer {
            o.on_stage(PrepareStage::Saving);
        }
        Self::save(&library, prepared, site, Some(page))
    }

    /// A file downloaded in the in-app browser from `page_url`: slice if
    /// needed and save it to the library, labelled with its site.
    pub async fn import_download(
        &self,
        bytes: Vec<u8>,
        file_name: String,
        page_url: Option<String>,
        library: Arc<PrintLibrary>,
        observer: Option<Arc<dyn PrepareObserver>>,
    ) -> Result<ReadyToPrint, P1sError> {
        let site = page_url
            .as_deref()
            .and_then(p1s_explore::sources::for_url)
            .map(|s| s.name.to_string());
        let obs = observer.clone();
        let prepared = self
            .blocking(move |c| {
                c.prepare_download(&file_name, bytes, &mut |s| {
                    if let Some(o) = &obs {
                        o.on_stage(s.into());
                    }
                })
            })
            .await?;
        if let Some(o) = &observer {
            o.on_stage(PrepareStage::Saving);
        }
        let url = page_url.filter(|u| u.starts_with("https://") || u.starts_with("http://"));
        Self::save(&library, prepared, site, url)
    }
}

/// What the app read from a `p1s-server pair` QR code or typed code.
#[derive(Debug, Clone, uniffi::Record)]
pub struct PairingTicket {
    /// The address, when it came from a QR code.
    pub host: Option<String>,
    pub port: Option<u16>,
    /// `https://host:port`, when the address is known.
    pub url: Option<String>,
    /// The code as the server printed it, to send back when pairing.
    pub code: String,
    /// The whole certificate fingerprint, from a QR code.
    pub fingerprint: Option<String>,
}

/// Read a pairing QR code (`p1spair://…`) or a typed 20-character code.
#[uniffi::export]
pub fn pairing_parse(input: String) -> Result<PairingTicket, P1sError> {
    let t = p1s_explore::pairing::parse(&input)?;
    Ok(PairingTicket {
        url: t.url(),
        host: t.host,
        port: t.port,
        code: t.code,
        fingerprint: t.fingerprint,
    })
}

/// The certificate the app sees while pairing (`seen`, SHA-256 hex) is the
/// one the code or QR code was made for.
#[uniffi::export]
pub fn pairing_accepts(input: String, seen: String) -> bool {
    p1s_explore::pairing::parse(&input).is_ok_and(|t| t.accepts(&seen))
}

/// The PC server's default port.
#[uniffi::export]
pub fn pairing_default_port() -> u16 {
    p1s_explore::pairing::DEFAULT_PORT
}

/// Purge amounts to slice with.
#[derive(Debug, Clone, uniffi::Record)]
pub struct PurgeRequest {
    /// 0 cautious to 1 lean, as in [`purge_plan`].
    pub aggressiveness: f64,
    pub into_infill: bool,
    pub into_support: bool,
}

/// A purge plan for the filaments in the AMS.
#[derive(Debug, Clone, uniffi::Record)]
pub struct PurgePlanInfo {
    pub matrix: Vec<Vec<f64>>,
    /// The order of colours inside a layer that wastes least.
    pub order: Vec<u32>,
    pub per_layer_default_mm3: f64,
    pub per_layer_planned_mm3: f64,
    pub grams_saved: f64,
    /// Lean enough that a tint of the last colour may show.
    pub bleed_risk: bool,
}

/// Work out purges for `colors` (`RRGGBB`) over `layers` layers, compared
/// with the slicer's flat `default_mm3`. `aggressiveness` 0 is cautious,
/// 1 is lean.
#[uniffi::export]
pub fn purge_plan(colors: Vec<String>, layers: u32, aggressiveness: f64, default_mm3: f64) -> PurgePlanInfo {
    let p = p1s_make::purge::plan(&colors, layers, aggressiveness, default_mm3);
    PurgePlanInfo {
        matrix: p.matrix,
        order: p.order.into_iter().map(|i| i as u32).collect(),
        per_layer_default_mm3: p.per_layer_default,
        per_layer_planned_mm3: p.per_layer_planned,
        grams_saved: p.grams_saved,
        bleed_risk: p.bleed_risk,
    }
}
