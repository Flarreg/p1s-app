//! Swift bindings for `p1s-core`, generated with UniFFI.
//!
//! The iPad app talks to the printer only through this crate. Everything runs
//! on one Tokio runtime owned by the library, so Swift's async functions and
//! callbacks never need to know about Tokio.
//!
//! Shape of the API:
//! - [`PrinterSession`]: one connected printer. Commands are `async`.
//! - [`PrinterObserver`]: implemented in Swift, receives status and
//!   connection changes on a background thread.
//! - [`CameraObserver`], [`ProgressObserver`]: camera frames and upload
//!   progress.
//! - [`preview_file`]: read a sliced 3MF without a printer.

use std::sync::{Arc, LazyLock, Mutex};
use std::time::Duration;

use bambu_proto::{ports, Severity};
use p1s_core::{
    AmsTray, Command, Connection, Fan, FatalReason, GcodeState, Light, MqttError, Outcome, PrintOptions, Printer,
    PrinterInfo, PrinterStatus, SpeedLevel,
};
use tokio::runtime::Runtime;
use tokio::task::JoinHandle;

uniffi::setup_scaffolding!();

mod alerts;
mod assist;
mod handy;
mod make;
mod music;
mod print_errors;
mod remote;
mod search;
mod watch;
pub use alerts::*;
pub use handy::*;
pub use make::*;
pub use music::*;
pub use remote::*;
pub use search::*;
pub use watch::*;

static RUNTIME: LazyLock<Runtime> = LazyLock::new(|| {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .thread_name("p1s")
        .build()
        .expect("failed to start the p1s runtime")
});

/// Run a future on the library's runtime and wait for it from any executor.
pub(crate) async fn on_runtime<T: Send + 'static>(fut: impl std::future::Future<Output = T> + Send + 'static) -> T {
    match RUNTIME.spawn(fut).await {
        Ok(v) => v,
        Err(e) if e.is_panic() => std::panic::resume_unwind(e.into_panic()),
        Err(_) => unreachable!("the p1s runtime is never shut down"),
    }
}

// ---------------------------------------------------------------- errors

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum P1sError {
    /// Bad input: a temperature out of range, a missing access code, …
    #[error("{message}")]
    Invalid { message: String },
    /// No link to the printer right now.
    #[error("{message}")]
    NotConnected { message: String },
    /// The printer refused the user name or access code.
    #[error("{message}")]
    WrongAccessCode { message: String },
    /// The printer's certificate changed since it was first trusted.
    #[error("{message}")]
    CertificateChanged { message: String },
    /// The printer said no.
    #[error("{message}")]
    Refused { message: String },
    /// A job is loaded already.
    #[error("{message}")]
    Busy { message: String },
    /// The 3MF can't be printed as it is (not sliced, no matching filament, …).
    #[error("{message}")]
    NotPrintable { message: String },
    /// Network, file transfer or camera trouble.
    #[error("{message}")]
    Network { message: String },
    /// A site needs the person's API key (missing or refused).
    #[error("{message}")]
    NeedsKey { message: String, source_id: String },
    /// The file has to be sliced and no slice server is set up.
    #[error("{message}")]
    NeedsSlicer { message: String },
    /// The slice server is unreachable, refused the token or failed.
    #[error("{message}")]
    Slicer { message: String },
}

impl From<p1s_core::Error> for P1sError {
    fn from(e: p1s_core::Error) -> Self {
        use p1s_core::Error as E;
        let message = e.to_string();
        match e {
            E::Setup(_) | E::Pin(_) => Self::Invalid { message },
            E::Mqtt(m) => match m {
                MqttError::Invalid(_) => Self::Invalid { message },
                MqttError::NotConnected => Self::NotConnected { message },
                MqttError::Refused { .. } => Self::Refused { message },
                _ => Self::Network { message },
            },
            E::ThreeMf(_) | E::NotPrintable(_) => Self::NotPrintable { message },
            E::Busy(_) => Self::Busy { message },
            E::StorageFull => Self::Refused { message },
            E::Ftps(_) | E::Camera(_) => Self::Network { message },
        }
    }
}

// ---------------------------------------------------------------- settings

/// What the app stores for a printer. Keep the access code in the Keychain.
#[derive(Debug, Clone, uniffi::Record)]
pub struct PrinterSettings {
    pub name: String,
    pub host: String,
    pub serial: String,
    pub access_code: String,
    /// SHA-256 of the printer's certificate, recorded on first connection.
    /// `None` trusts whatever the printer presents next and records it.
    pub cert_fingerprint: Option<String>,
    /// Port overrides, for the simulator. `None` uses the printer's standard ports.
    #[uniffi(default = None)]
    pub mqtt_port: Option<u16>,
    #[uniffi(default = None)]
    pub ftps_port: Option<u16>,
    #[uniffi(default = None)]
    pub camera_port: Option<u16>,
}

impl PrinterSettings {
    fn to_info(&self) -> PrinterInfo {
        let mut info = PrinterInfo::new(
            self.name.trim(),
            self.host.trim(),
            self.serial.trim(),
            self.access_code.trim(),
        );
        info.cert_fingerprint = self.cert_fingerprint.clone().filter(|s| !s.trim().is_empty());
        if let Some(p) = self.mqtt_port {
            info.mqtt_port = p;
        }
        if let Some(p) = self.ftps_port {
            info.ftps_port = p;
        }
        if let Some(p) = self.camera_port {
            info.camera_port = p;
        }
        info
    }

    fn from_info(info: &PrinterInfo) -> Self {
        Self {
            name: info.name.clone(),
            host: info.host.clone(),
            serial: info.serial.clone(),
            access_code: info.access_code.clone(),
            cert_fingerprint: info.cert_fingerprint.clone(),
            mqtt_port: (info.mqtt_port != ports::MQTT).then_some(info.mqtt_port),
            ftps_port: (info.ftps_port != ports::FTPS).then_some(info.ftps_port),
            camera_port: (info.camera_port != ports::CAMERA).then_some(info.camera_port),
        }
    }
}

/// Check settings before saving them, without connecting.
#[uniffi::export]
pub fn validate_settings(settings: PrinterSettings) -> Result<(), P1sError> {
    settings.to_info().validate().map_err(Into::into)
}

// ---------------------------------------------------------------- status

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum JobState {
    Idle,
    Preparing,
    Printing,
    Paused,
    Finished,
    Failed,
    Unknown,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PrintSpeed {
    Silent,
    Standard,
    Sport,
    Ludicrous,
}

impl From<SpeedLevel> for PrintSpeed {
    fn from(s: SpeedLevel) -> Self {
        match s {
            SpeedLevel::Silent => Self::Silent,
            SpeedLevel::Standard => Self::Standard,
            SpeedLevel::Sport => Self::Sport,
            SpeedLevel::Ludicrous => Self::Ludicrous,
        }
    }
}

impl From<PrintSpeed> for SpeedLevel {
    fn from(s: PrintSpeed) -> Self {
        match s {
            PrintSpeed::Silent => Self::Silent,
            PrintSpeed::Standard => Self::Standard,
            PrintSpeed::Sport => Self::Sport,
            PrintSpeed::Ludicrous => Self::Ludicrous,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FanKind {
    /// Part cooling fan on the toolhead.
    Part,
    /// Auxiliary fan on the left of the chamber.
    Aux,
    /// Exhaust fan at the back.
    Chamber,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum AlertSeverity {
    Fatal,
    Serious,
    Common,
    Info,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct Alert {
    /// `0300_0100_0001_0007` style code.
    pub code: String,
    pub severity: AlertSeverity,
    /// Bambu wiki page for the code.
    pub help_url: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct Tray {
    /// Global index used in print requests: AMS unit × 4 + slot, 254 = external spool.
    pub index: u32,
    pub loaded: bool,
    pub material: Option<String>,
    pub name: Option<String>,
    /// `RRGGBB` hex, without `#`.
    pub color_hex: Option<String>,
    pub remaining_percent: Option<u8>,
    pub nozzle_temp_min: Option<u16>,
    pub nozzle_temp_max: Option<u16>,
    /// Bambu filament preset id, e.g. `GFA00`.
    pub filament_id: Option<String>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct AmsInfo {
    pub index: u32,
    /// 1 (wet) to 5 (dry).
    pub humidity_level: Option<u8>,
    pub temperature: Option<f32>,
    pub trays: Vec<Tray>,
}

/// Everything the dashboard shows, flattened for Swift.
#[derive(Debug, Clone, uniffi::Record)]
pub struct StatusSnapshot {
    /// False until the first full report arrives.
    pub has_data: bool,
    pub state: JobState,
    pub state_label: String,
    /// Detailed stage such as "Heatbed preheating", when the printer reports one.
    pub stage_label: Option<String>,
    /// True when pause and stop make sense.
    pub job_active: bool,
    pub percent: Option<u8>,
    pub remaining_minutes: Option<u32>,
    pub layer: Option<u32>,
    pub total_layers: Option<u32>,
    pub job_name: Option<String>,
    pub nozzle_temp: Option<f32>,
    pub nozzle_target: Option<f32>,
    pub bed_temp: Option<f32>,
    pub bed_target: Option<f32>,
    pub chamber_temp: Option<f32>,
    pub speed: Option<PrintSpeed>,
    pub speed_percent: Option<u32>,
    pub part_fan_percent: Option<u8>,
    pub aux_fan_percent: Option<u8>,
    pub chamber_fan_percent: Option<u8>,
    pub chamber_light: Option<bool>,
    pub timelapse: Option<bool>,
    pub sd_card: Option<bool>,
    pub wifi_signal: Option<String>,
    pub nozzle_diameter: Option<String>,
    /// A job failure, unless it was a cancellation.
    pub error_code: Option<String>,
    pub error_help_url: Option<String>,
    /// What the error means and what to do, when the code is a known one.
    pub error_text: Option<String>,
    /// A firmware update is running on the printer.
    pub firmware_updating: bool,
    /// Its percentage, when the printer gives one.
    pub firmware_progress: Option<u8>,
    pub alerts: Vec<Alert>,
    /// The running job's file on the SD card, as the printer names it.
    pub gcode_file: Option<String>,
    /// Parts of the running job that were skipped, by their slicer ids.
    pub skipped_parts: Vec<u64>,
    pub ams: Vec<AmsInfo>,
    pub external_spool: Option<Tray>,
    pub active_tray: Option<u32>,
    /// AMS options as the printer reports them.
    pub ams_read_on_insert: Option<bool>,
    pub ams_read_at_power_on: Option<bool>,
    pub ams_estimate_remaining: Option<bool>,
    /// `stainless_steel` or `hardened_steel`, as the printer reports it.
    pub nozzle_type: Option<String>,
    /// The hotend's own fan; it should spin whenever the nozzle is hot.
    pub heatbreak_fan_percent: Option<u8>,
    pub camera_recording: Option<bool>,
    /// The printer's own spaghetti check: on, pauses the print, how sensitive.
    pub spaghetti_detection: Option<bool>,
    pub spaghetti_pauses_print: Option<bool>,
    pub spaghetti_sensitivity: Option<DetectionSensitivity>,
}

fn tray(index: u32, t: &AmsTray) -> Tray {
    Tray {
        index,
        loaded: t.is_loaded(),
        material: t.material.clone().filter(|s| !s.is_empty()),
        name: t.name.clone().filter(|s| !s.is_empty()),
        color_hex: t
            .color
            .as_deref()
            .map(|c| c.trim_start_matches('#').chars().take(6).collect::<String>())
            .filter(|c| c.len() == 6),
        remaining_percent: t.remaining_percent,
        nozzle_temp_min: t.nozzle_temp_min,
        nozzle_temp_max: t.nozzle_temp_max,
        filament_id: t.filament_id.clone().filter(|s| !s.is_empty()),
    }
}

impl StatusSnapshot {
    fn from_status(s: &PrinterStatus) -> Self {
        let state = match &s.state {
            None => JobState::Unknown,
            Some(GcodeState::Idle) => JobState::Idle,
            Some(GcodeState::Prepare | GcodeState::Slicing) => JobState::Preparing,
            Some(GcodeState::Running) => JobState::Printing,
            Some(GcodeState::Pause) => JobState::Paused,
            Some(GcodeState::Finish) => JobState::Finished,
            Some(GcodeState::Failed) => JobState::Failed,
            Some(GcodeState::Unknown(_)) => JobState::Unknown,
        };
        let stage_label = s
            .stage
            .filter(|st| st.0 > 0 && !matches!(state, JobState::Idle | JobState::Finished))
            .map(|st| st.label().to_string());
        let error = s.print_error.filter(|e| e.0 != 0 && !e.is_cancellation());
        Self {
            has_data: s.state.is_some(),
            state,
            state_label: s
                .state
                .as_ref()
                .map_or("Waiting for printer".into(), |st| st.label().to_string()),
            stage_label,
            job_active: s.state.as_ref().is_some_and(|st| st.is_active()),
            percent: s.percent,
            remaining_minutes: s.remaining_minutes,
            layer: s.layer,
            total_layers: s.total_layers,
            job_name: s
                .job_name
                .clone()
                .or_else(|| s.gcode_file.clone())
                .filter(|n| !n.is_empty()),
            nozzle_temp: s.nozzle_temp,
            nozzle_target: s.nozzle_target,
            bed_temp: s.bed_temp,
            bed_target: s.bed_target,
            // A P1S has no chamber sensor (only the X1 series does), so any
            // number in this field isn't a reading. Left out, the screens
            // hide the row rather than show a made-up temperature.
            chamber_temp: None,
            speed: s.speed_level.map(Into::into),
            speed_percent: s.speed_percent,
            part_fan_percent: s.part_fan_percent,
            aux_fan_percent: s.aux_fan_percent,
            chamber_fan_percent: s.chamber_fan_percent,
            chamber_light: s.chamber_light,
            timelapse: s.timelapse,
            sd_card: s.sd_card,
            wifi_signal: s.wifi_signal.clone(),
            nozzle_diameter: s.nozzle_diameter.clone(),
            error_code: error.map(|e| e.id()),
            error_help_url: error.map(|e| e.wiki_url()),
            error_text: error
                .and_then(|e| print_errors::print_error_text(&e.id()))
                .map(String::from),
            firmware_updating: s.firmware_update.is_some(),
            firmware_progress: s.firmware_update.flatten(),
            gcode_file: s.gcode_file.clone(),
            skipped_parts: s.skipped_objects.clone(),
            alerts: s
                .hms
                .iter()
                .map(|h| Alert {
                    code: h.id(),
                    severity: match h.severity() {
                        Severity::Fatal => AlertSeverity::Fatal,
                        Severity::Serious => AlertSeverity::Serious,
                        Severity::Common => AlertSeverity::Common,
                        _ => AlertSeverity::Info,
                    },
                    help_url: h.wiki_url(),
                })
                .collect(),
            ams: s
                .ams
                .iter()
                .map(|u| AmsInfo {
                    index: u.id,
                    humidity_level: u.humidity_level,
                    temperature: u.temperature,
                    trays: u
                        .trays
                        .iter()
                        .map(|t| tray(u.id.saturating_mul(4).saturating_add(t.id), t))
                        .collect(),
                })
                .collect(),
            external_spool: s.external_spool.as_ref().map(|t| tray(254, t)),
            active_tray: s.active_tray,
            ams_read_on_insert: s.ams_settings.insert_detect,
            ams_read_at_power_on: s.ams_settings.power_on_detect,
            ams_estimate_remaining: s.ams_settings.remain_estimate,
            nozzle_type: s.nozzle_type.clone().filter(|t| !t.is_empty()),
            heatbreak_fan_percent: s.heatbreak_fan_percent,
            camera_recording: s.camera_recording,
            spaghetti_detection: s.xcam.spaghetti,
            spaghetti_pauses_print: s.xcam.pause_print,
            spaghetti_sensitivity: s.xcam.sensitivity.map(DetectionSensitivity::from),
        }
    }
}

// ---------------------------------------------------------------- connection

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum ConnectionState {
    Connecting,
    Connected,
    /// The link dropped; retrying on its own.
    Reconnecting {
        reason: String,
        attempt: u32,
    },
    /// Stopped: the access code is wrong. Ask the user to check it.
    WrongAccessCode {
        message: String,
    },
    /// Stopped: the certificate changed. Offer "forget and trust again".
    CertificateChanged {
        message: String,
    },
    Closed,
}

impl From<&Connection> for ConnectionState {
    fn from(c: &Connection) -> Self {
        match c {
            Connection::Connecting => Self::Connecting,
            Connection::Connected => Self::Connected,
            Connection::Reconnecting { reason, attempt } => Self::Reconnecting {
                reason: reason.clone(),
                attempt: *attempt,
            },
            Connection::Failed(f @ FatalReason::BadAccessCode) => Self::WrongAccessCode { message: f.to_string() },
            Connection::Failed(f @ FatalReason::CertificateChanged(_)) => {
                Self::CertificateChanged { message: f.to_string() }
            }
            Connection::Closed => Self::Closed,
        }
    }
}

/// Implemented in Swift. Called on a background thread; hop to the main actor.
#[uniffi::export(with_foreign)]
pub trait PrinterObserver: Send + Sync {
    fn on_status(&self, status: StatusSnapshot);
    fn on_connection(&self, state: ConnectionState);
}

#[uniffi::export(with_foreign)]
pub trait CameraObserver: Send + Sync {
    /// One JPEG frame, about one per second on a P1S.
    fn on_frame(&self, jpeg: Vec<u8>);
    /// The stream ended; `message` says why. Call `start_camera` again to retry.
    fn on_camera_stopped(&self, message: String);
}

#[uniffi::export(with_foreign)]
pub trait ProgressObserver: Send + Sync {
    fn on_progress(&self, sent_bytes: u64, total_bytes: u64);
}

// ---------------------------------------------------------------- printing

#[derive(Debug, Clone, uniffi::Record)]
pub struct PlateInfo {
    pub index: u32,
    pub sliced: bool,
    pub print_minutes: Option<u32>,
    pub weight_grams: Option<f32>,
    pub objects: Vec<String>,
    /// The parts with the ids Skip Parts needs. Empty for files whose
    /// slicer wrote no ids.
    pub parts: Vec<PlatePart>,
    pub thumbnail_png: Option<Vec<u8>>,
}

/// One part on a plate, for Skip Parts.
#[derive(Debug, Clone, uniffi::Record)]
pub struct PlatePart {
    pub id: u64,
    pub name: String,
    /// Skipped already in the slicer.
    pub skipped: bool,
    /// Footprint on the 256 × 256 mm bed: x0, y0, x1, y1 in millimetres,
    /// with y pointing to the back. Empty when the file has none.
    pub bbox: Vec<f32>,
}

impl From<&threemf::Part> for PlatePart {
    fn from(p: &threemf::Part) -> Self {
        Self {
            id: p.id,
            name: p.name.clone(),
            skipped: p.skipped,
            bbox: p.bbox.map(|b| b.to_vec()).unwrap_or_default(),
        }
    }
}

/// The parts of each sliced plate of a print file, for Skip Parts on a
/// job that is already running.
#[derive(Debug, Clone, uniffi::Record)]
pub struct PlateParts {
    pub plate: u32,
    pub parts: Vec<PlatePart>,
}

/// Read the parts of every sliced plate in a 3MF.
#[uniffi::export]
pub fn job_parts(bytes: Vec<u8>) -> Result<Vec<PlateParts>, P1sError> {
    let project = threemf::Project::from_bytes(&bytes).map_err(|e| P1sError::Invalid {
        message: format!("couldn't read the print file: {e}"),
    })?;
    Ok(project
        .sliced_plates()
        .map(|p| PlateParts {
            plate: p.index,
            parts: p.parts.iter().map(PlatePart::from).collect(),
        })
        .collect())
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FilamentMatch {
    /// 1-based filament slot in the project.
    pub filament: u32,
    pub material: String,
    /// `RRGGBB` hex, without `#`.
    pub color_hex: String,
    pub grams: Option<f32>,
    /// Tray chosen automatically, if any matches.
    pub tray: Option<u32>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct PrintPreview {
    pub slicer: Option<String>,
    pub plates: Vec<PlateInfo>,
    /// Plate the preview describes.
    pub plate: u32,
    pub filaments: Vec<FilamentMatch>,
    /// Every filament has a tray.
    pub trays_matched: bool,
}

/// How to start a print. Sensible defaults come from [`default_print_request`].
#[derive(Debug, Clone, uniffi::Record)]
pub struct PrintRequest {
    pub plate: u32,
    pub use_ams: bool,
    /// One tray per project filament (position = filament − 1), or empty to
    /// match automatically. Use −1 for filament slots the plate doesn't use.
    pub trays: Vec<i32>,
    pub timelapse: bool,
    pub bed_leveling: bool,
    pub flow_calibration: bool,
    pub vibration_calibration: bool,
    pub layer_inspect: bool,
}

impl PrintRequest {
    fn to_options(&self, file: &str) -> PrintOptions {
        let mut options = PrintOptions::new(file);
        options.plate = self.plate.max(1);
        options.use_ams = self.use_ams;
        options.ams_mapping = if self.use_ams { self.trays.clone() } else { Vec::new() };
        options.timelapse = self.timelapse;
        options.bed_leveling = self.bed_leveling;
        options.flow_calibration = self.flow_calibration;
        options.vibration_calibration = self.vibration_calibration;
        options.layer_inspect = self.layer_inspect;
        options
    }
}

#[uniffi::export]
pub fn default_print_request(plate: u32) -> PrintRequest {
    let o = PrintOptions::new("");
    PrintRequest {
        plate: plate.max(1),
        use_ams: true,
        trays: Vec::new(),
        timelapse: o.timelapse,
        bed_leveling: o.bed_leveling,
        flow_calibration: o.flow_calibration,
        vibration_calibration: o.vibration_calibration,
        layer_inspect: o.layer_inspect,
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum CommandResult {
    /// The printer acknowledged it.
    Confirmed,
    /// Sent, but the printer didn't acknowledge it in time. Watch the status.
    Sent,
}

impl From<Outcome> for CommandResult {
    fn from(o: Outcome) -> Self {
        match o {
            Outcome::Confirmed => Self::Confirmed,
            Outcome::Sent => Self::Sent,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct SdFile {
    pub name: String,
    pub size: u64,
    pub is_dir: bool,
    pub modified: String,
}

fn preview_from_plan(plan: p1s_core::PrintPlan) -> PrintPreview {
    let plates = plan
        .project
        .plates
        .iter()
        .map(|p| PlateInfo {
            index: p.index,
            sliced: p.sliced,
            print_minutes: p.print_seconds.map(|s| s.div_ceil(60)),
            weight_grams: p.weight_grams,
            objects: p.objects.clone(),
            parts: p.parts.iter().map(PlatePart::from).collect(),
            thumbnail_png: p.thumbnail_png.clone(),
        })
        .collect();
    let filaments = plan
        .project
        .plate(plan.plate)
        .map(|p| {
            p.filaments
                .iter()
                .map(|f| FilamentMatch {
                    filament: f.id,
                    material: f.material.clone(),
                    color_hex: f.color.trim_start_matches('#').chars().take(6).collect(),
                    grams: f.used_grams,
                    tray: plan
                        .mapping
                        .mapping
                        .get(f.id.saturating_sub(1) as usize)
                        .copied()
                        .filter(|t| *t >= 0)
                        .map(|t| t as u32),
                })
                .collect()
        })
        .unwrap_or_default();
    PrintPreview {
        slicer: plan.project.slicer.clone(),
        plates,
        plate: plan.plate,
        filaments,
        trays_matched: plan.mapping.is_complete(),
    }
}

/// Read a 3MF without a printer: plates, times, filaments. No trays matched.
#[uniffi::export]
pub fn preview_file(bytes: Vec<u8>, plate: Option<u32>) -> Result<PrintPreview, P1sError> {
    Ok(preview_from_plan(p1s_core::plan_print(
        &bytes,
        plate,
        &PrinterStatus::default(),
    )?))
}

// ---------------------------------------------------------------- session

/// One printer connection. Create it once per printer and keep it.
#[derive(uniffi::Object)]
pub struct PrinterSession {
    pub(crate) printer: Printer,
    observer_task: Mutex<Option<JoinHandle<()>>>,
    camera_task: Mutex<Option<JoinHandle<()>>>,
}

impl Drop for PrinterSession {
    fn drop(&mut self) {
        self.stop_tasks();
        let printer = self.printer.clone();
        RUNTIME.spawn(async move { printer.close().await });
    }
}

impl PrinterSession {
    fn stop_tasks(&self) {
        for slot in [&self.observer_task, &self.camera_task] {
            if let Some(t) = slot.lock().unwrap_or_else(|e| e.into_inner()).take() {
                t.abort();
            }
        }
    }

    async fn run(&self, cmd: Command) -> Result<CommandResult, P1sError> {
        let printer = self.printer.clone();
        Ok(on_runtime(async move { printer.command(cmd).await }).await?.into())
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PrinterSession {
    /// Start connecting. Returns at once; watch [`PrinterObserver::on_connection`].
    #[uniffi::constructor]
    pub fn new(settings: PrinterSettings) -> Result<Arc<Self>, P1sError> {
        let _guard = RUNTIME.enter();
        let printer = Printer::connect(settings.to_info())?;
        Ok(Arc::new(Self {
            printer,
            observer_task: Mutex::new(None),
            camera_task: Mutex::new(None),
        }))
    }

    /// Settings including the certificate fingerprint learnt on first
    /// connection. Save them after the first `Connected`.
    pub fn settings(&self) -> PrinterSettings {
        PrinterSettings::from_info(&self.printer.info())
    }

    pub fn status(&self) -> StatusSnapshot {
        StatusSnapshot::from_status(&self.printer.current_status())
    }

    /// The printer's last full report as JSON, for the app to keep and show
    /// at the next launch before the printer answers. Empty before the
    /// first report.
    pub fn status_cache(&self) -> Vec<u8> {
        let raw = self.printer.raw_status().borrow().clone();
        if raw.is_null() || raw.as_object().is_some_and(|o| o.is_empty()) {
            return Vec::new();
        }
        serde_json::to_vec(&*raw).unwrap_or_default()
    }

    pub fn connection(&self) -> ConnectionState {
        (&*self.printer.connection().borrow()).into()
    }

    /// Deliver status and connection changes to `observer`, replacing any
    /// previous observer. The current values are delivered right away.
    pub fn set_observer(&self, observer: Arc<dyn PrinterObserver>) {
        let mut status = self.printer.status();
        let mut conn = self.printer.connection();
        let task = RUNTIME.spawn(async move {
            observer.on_connection((&*conn.borrow_and_update()).into());
            observer.on_status(StatusSnapshot::from_status(&status.borrow_and_update()));
            // Status can arrive several times a second; the UI needs at most ~4.
            let mut last_status = tokio::time::Instant::now();
            loop {
                tokio::select! {
                    r = conn.changed() => {
                        if r.is_err() { break; }
                        let state: ConnectionState = (&*conn.borrow_and_update()).into();
                        observer.on_connection(state);
                    }
                    r = status.changed() => {
                        if r.is_err() { break; }
                        let since = last_status.elapsed();
                        if since < Duration::from_millis(250) {
                            tokio::time::sleep(Duration::from_millis(250) - since).await;
                        }
                        last_status = tokio::time::Instant::now();
                        let snap = StatusSnapshot::from_status(&status.borrow_and_update());
                        observer.on_status(snap);
                    }
                }
            }
        });
        if let Some(old) = self
            .observer_task
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .replace(task)
        {
            old.abort();
        }
    }

    /// Wait until connected, or fail with the reason it can't connect.
    pub async fn wait_connected(&self, timeout_seconds: u32) -> Result<(), P1sError> {
        let printer = self.printer.clone();
        let res = on_runtime(async move {
            printer
                .wait_connected(Duration::from_secs(timeout_seconds.max(1) as u64))
                .await
        })
        .await;
        match res {
            Ok(()) => Ok(()),
            Err(c) => Err(match ConnectionState::from(&c) {
                ConnectionState::WrongAccessCode { message } => P1sError::WrongAccessCode { message },
                ConnectionState::CertificateChanged { message } => P1sError::CertificateChanged { message },
                ConnectionState::Reconnecting { reason, .. } => P1sError::NotConnected {
                    message: format!("can't reach the printer: {reason}"),
                },
                _ => P1sError::NotConnected {
                    message: "can't reach the printer; check that it's on and on the same network".into(),
                },
            }),
        }
    }

    pub async fn pause(&self) -> Result<CommandResult, P1sError> {
        self.run(Command::Pause).await
    }

    pub async fn resume(&self) -> Result<CommandResult, P1sError> {
        self.run(Command::Resume).await
    }

    pub async fn stop(&self) -> Result<CommandResult, P1sError> {
        self.run(Command::Stop).await
    }

    /// Ask for a full status report.
    pub async fn refresh(&self) -> Result<(), P1sError> {
        let printer = self.printer.clone();
        Ok(on_runtime(async move { printer.refresh().await }).await?)
    }

    pub async fn set_nozzle_temp(&self, celsius: u16) -> Result<CommandResult, P1sError> {
        self.run(Command::SetNozzleTemp(celsius)).await
    }

    pub async fn set_bed_temp(&self, celsius: u16) -> Result<CommandResult, P1sError> {
        self.run(Command::SetBedTemp(celsius)).await
    }

    pub async fn set_fan(&self, fan: FanKind, percent: u8) -> Result<CommandResult, P1sError> {
        let fan = match fan {
            FanKind::Part => Fan::Part,
            FanKind::Aux => Fan::Aux,
            FanKind::Chamber => Fan::Chamber,
        };
        self.run(Command::SetFan(fan, percent)).await
    }

    pub async fn set_light(&self, on: bool) -> Result<CommandResult, P1sError> {
        self.run(Command::SetLight(Light::Chamber, on)).await
    }

    pub async fn set_speed(&self, speed: PrintSpeed) -> Result<CommandResult, P1sError> {
        self.run(Command::SetSpeed(speed.into())).await
    }

    pub async fn home(&self) -> Result<CommandResult, P1sError> {
        self.run(Command::Home).await
    }

    /// Relative move in millimetres. Refused while a job is running.
    pub async fn jog(&self, x: f32, y: f32, z: f32) -> Result<CommandResult, P1sError> {
        if self
            .printer
            .current_status()
            .state
            .as_ref()
            .is_some_and(|s| s.is_active())
        {
            return Err(P1sError::Busy {
                message: "can't move the axes while a job is loaded".into(),
            });
        }
        let feed_mm_min = if z != 0.0 && x == 0.0 && y == 0.0 { 900 } else { 3000 };
        self.run(Command::Move { x, y, z, feed_mm_min }).await
    }

    /// Raw G-code. The printer runs it as given.
    pub async fn send_gcode(&self, gcode: String) -> Result<CommandResult, P1sError> {
        self.run(Command::Gcode(gcode)).await
    }

    pub async fn list_files(&self) -> Result<Vec<SdFile>, P1sError> {
        let printer = self.printer.clone();
        let files = on_runtime(async move { printer.list_files().await }).await?;
        Ok(files
            .into_iter()
            .map(|f| SdFile {
                name: f.name,
                size: f.size,
                is_dir: f.is_dir,
                modified: f.modified,
            })
            .collect())
    }

    pub async fn delete_file(&self, name: String) -> Result<(), P1sError> {
        let printer = self.printer.clone();
        Ok(on_runtime(async move { printer.delete_file(&name).await }).await?)
    }

    /// How a 3MF would print now: plates, and which trays each filament uses.
    pub fn preview_print(&self, bytes: Vec<u8>, plate: Option<u32>) -> Result<PrintPreview, P1sError> {
        Ok(preview_from_plan(self.printer.plan_print(&bytes, plate)?))
    }

    /// Upload a sliced 3MF to the SD card and start it.
    pub async fn print_file(
        &self,
        bytes: Vec<u8>,
        file_name: String,
        request: PrintRequest,
        progress: Option<Arc<dyn ProgressObserver>>,
    ) -> Result<CommandResult, P1sError> {
        let printer = self.printer.clone();
        let file_name = sanitize_file_name(&file_name);
        let options = request.to_options(&file_name);
        let outcome = on_runtime(async move {
            // The upload reports every 64 KB chunk; a 40 MB file would wake
            // the app's main thread 600 times for a bar that moves 300
            // points. Pass on a change of at least 0.5%, and the end.
            let mut last_step = u64::MAX;
            printer
                .upload_and_print(&bytes, &file_name, options, |sent, total| {
                    let step = sent.saturating_mul(200) / total.max(1);
                    if step == last_step && sent < total {
                        return;
                    }
                    last_step = step;
                    if let Some(p) = &progress {
                        p.on_progress(sent, total);
                    }
                })
                .await
        })
        .await?;
        Ok(outcome.into())
    }

    /// Stream camera frames to `observer` until [`stop_camera`](Self::stop_camera).
    pub fn start_camera(&self, observer: Arc<dyn CameraObserver>) {
        let printer = self.printer.clone();
        let task = RUNTIME.spawn(async move {
            let mut cam = match printer.camera().await {
                Ok(c) => c,
                Err(e) => {
                    observer.on_camera_stopped(e.to_string());
                    return;
                }
            };
            loop {
                match cam.next_frame().await {
                    Ok(frame) => observer.on_frame(frame.jpeg),
                    Err(e) => {
                        observer.on_camera_stopped(e.to_string());
                        return;
                    }
                }
            }
        });
        if let Some(old) = self.camera_task.lock().unwrap_or_else(|e| e.into_inner()).replace(task) {
            old.abort();
        }
    }

    pub fn stop_camera(&self) {
        if let Some(t) = self.camera_task.lock().unwrap_or_else(|e| e.into_inner()).take() {
            t.abort();
        }
    }

    /// Call when the app comes to the foreground or the network changes. Checks
    /// the link within a few seconds and reconnects at once if it died while
    /// the iPad slept. Returns true when the link is known to work.
    pub async fn wake(&self) -> bool {
        let printer = self.printer.clone();
        on_runtime(async move { printer.wake().await }).await
    }

    /// Seconds since the printer last reported anything.
    pub fn seconds_since_update(&self) -> Option<u32> {
        self.printer
            .last_report_age()
            .map(|d| d.as_secs().min(u32::MAX as u64) as u32)
    }

    /// Download a file from the SD card, e.g. to look at a 3MF before reprinting it.
    pub async fn download_file(&self, name: String) -> Result<Vec<u8>, P1sError> {
        let printer = self.printer.clone();
        Ok(on_runtime(async move { printer.download_file(&name).await }).await?)
    }

    /// Start a 3MF that is already on the SD card. `bytes` is its content from
    /// [`download_file`](Self::download_file), used to check the plate and trays.
    pub async fn print_sd_file(
        &self,
        bytes: Vec<u8>,
        sd_name: String,
        request: PrintRequest,
    ) -> Result<CommandResult, P1sError> {
        let printer = self.printer.clone();
        let options = request.to_options(&sd_name);
        Ok(
            on_runtime(async move { printer.print_sd_file(&bytes, &sd_name, options).await })
                .await?
                .into(),
        )
    }

    /// Disconnect. The session can't be used afterwards.
    pub async fn close(&self) {
        self.stop_tasks();
        let printer = self.printer.clone();
        on_runtime(async move { printer.close().await }).await;
    }
}

mod cad;
mod demo;
mod explore;
mod library;
mod print_path;
mod shape;
mod shape_cache;
pub use demo::*;
pub use explore::*;
pub use library::*;
pub use print_path::*;
pub use shape::*;

/// SD card names: keep it short, ASCII and free of path separators.
pub(crate) fn sanitize_file_name(name: &str) -> String {
    let base = name.rsplit(['/', '\\']).next().unwrap_or(name);
    let mut out: String = base
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || "._-".contains(c) {
                c
            } else {
                '_'
            }
        })
        .collect();
    // A leading dot hides the file on the SD card, and an empty name gave
    // just ".3mf"; both get a plain name instead.
    let (stem, ext) = if out.to_ascii_lowercase().ends_with(".3mf") {
        out.split_at(out.len() - 4)
    } else {
        (out.as_str(), ".3mf")
    };
    let stem = stem.trim_start_matches('.');
    let stem = if stem.trim_matches(['.', '_']).is_empty() {
        "print"
    } else {
        stem
    };
    out = format!("{stem}{ext}");
    if out.len() > 80 {
        // Keep the whole ".gcode.3mf" of a sliced file, not just ".3mf".
        let suffix = if out.to_ascii_lowercase().ends_with(".gcode.3mf") {
            ".gcode.3mf"
        } else {
            ".3mf"
        };
        out = format!("{}{suffix}", &out[..80 - suffix.len()]);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn file_names_are_safe() {
        assert_eq!(
            sanitize_file_name("My Benchy (v2).gcode.3mf"),
            "My_Benchy__v2_.gcode.3mf"
        );
        assert_eq!(sanitize_file_name("../../etc/passwd"), "passwd.3mf");
        assert_eq!(sanitize_file_name("Würfel.3MF"), "W_rfel.3MF");
        assert!(sanitize_file_name(&"a".repeat(200)).len() <= 80);
        let long = sanitize_file_name(&format!("{}.gcode.3mf", "b".repeat(200)));
        assert_eq!(long.len(), 80);
        assert!(long.ends_with(".gcode.3mf"));
        // These used to give ".3mf" and "....3mf", hidden files on the card.
        assert_eq!(sanitize_file_name(""), "print.3mf");
        assert_eq!(sanitize_file_name("..."), "print.3mf");
        assert_eq!(sanitize_file_name(".3mf"), "print.3mf");
        assert_eq!(sanitize_file_name("???.3mf"), "print.3mf");
        assert_eq!(sanitize_file_name(".hidden.3mf"), "hidden.3mf");
    }
}

/// A status saved with [`PrinterSession::status_cache`], read back. `None`
/// when the bytes aren't a saved report.
#[uniffi::export]
pub fn status_from_cache(bytes: Vec<u8>) -> Option<StatusSnapshot> {
    let v: serde_json::Value = serde_json::from_slice(&bytes).ok()?;
    if !v.is_object() {
        return None;
    }
    let status = bambu_proto::PrinterStatus::from_value(&v);
    Some(StatusSnapshot::from_status(&status))
}

#[cfg(test)]
mod status_cache_tests {
    use super::*;

    #[test]
    fn a_saved_report_reads_back() {
        let s = status_from_cache(br#"{"nozzle_temper": 212.0, "gcode_state": "IDLE"}"#.to_vec()).unwrap();
        assert_eq!(s.nozzle_temp, Some(212.0));
    }

    #[test]
    fn anything_else_is_none() {
        assert!(status_from_cache(b"not json".to_vec()).is_none());
        assert!(status_from_cache(b"[1, 2]".to_vec()).is_none());
        assert!(status_from_cache(Vec::new()).is_none());
    }
}
