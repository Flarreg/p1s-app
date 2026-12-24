//! One printer, one handle.
//!
//! [`Printer`] ties the MQTT link, the FTPS file transfer and the camera
//! together under a single certificate pin, and adds the higher-level steps
//! an app needs: confirmed commands, sending a sliced 3MF and starting it with
//! a sensible AMS mapping.

use std::sync::Arc;
use std::time::Duration;

pub use bambu_cam::{CameraStream, Frame};
pub use bambu_ftps::RemoteFile;
pub use bambu_mqtt::{Connection, Error as MqttError, Event, FatalReason};
pub use bambu_proto::{
    AmsTray, AmsUnit, Command, Fan, GcodeState, HmsCode, Light, PrintError, PrintOptions, PrintStage, PrinterStatus,
    SpeedLevel,
};
pub use bambu_tls::{CertPin, Fingerprint};
pub use threemf::{AmsMapping, Plate, Project};

use bambu_mqtt::{PrinterClient, PrinterConfig};
use bambu_tls::rustls::ClientConfig;
use serde::{Deserialize, Serialize};
use tokio::sync::watch;

/// How a printer is reached. Save this (it holds the pinned certificate).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PrinterInfo {
    pub name: String,
    pub host: String,
    pub serial: String,
    pub access_code: String,
    #[serde(default = "default_mqtt")]
    pub mqtt_port: u16,
    #[serde(default = "default_ftps")]
    pub ftps_port: u16,
    #[serde(default = "default_camera")]
    pub camera_port: u16,
    /// SHA-256 of the printer's certificate, recorded on first connect.
    #[serde(default)]
    pub cert_fingerprint: Option<String>,
}

fn default_mqtt() -> u16 {
    bambu_proto::ports::MQTT
}
fn default_ftps() -> u16 {
    bambu_proto::ports::FTPS
}
fn default_camera() -> u16 {
    bambu_proto::ports::CAMERA
}

impl PrinterInfo {
    pub fn new(
        name: impl Into<String>,
        host: impl Into<String>,
        serial: impl Into<String>,
        access_code: impl Into<String>,
    ) -> Self {
        Self {
            name: name.into(),
            host: host.into(),
            serial: serial.into(),
            access_code: access_code.into(),
            mqtt_port: default_mqtt(),
            ftps_port: default_ftps(),
            camera_port: default_camera(),
            cert_fingerprint: None,
        }
    }

    /// Basic sanity checks before trying to connect.
    pub fn validate(&self) -> Result<(), Error> {
        if self.host.trim().is_empty() {
            return Err(Error::Setup(
                "enter the printer's IP address (Settings → WLAN on the printer)".into(),
            ));
        }
        if self.serial.trim().is_empty() {
            return Err(Error::Setup(
                "enter the printer's serial number (Settings → Device on the printer)".into(),
            ));
        }
        if self.access_code.trim().len() != 8 {
            return Err(Error::Setup(
                "the access code is the 8 characters shown under Settings → WLAN on the printer".into(),
            ));
        }
        Ok(())
    }
}

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("{0}")]
    Setup(String),
    #[error("saved certificate fingerprint is invalid: {0}")]
    Pin(#[from] bambu_tls::PinError),
    #[error(transparent)]
    Mqtt(#[from] bambu_mqtt::Error),
    #[error("file transfer: {0}")]
    Ftps(#[from] bambu_ftps::Error),
    #[error("camera: {0}")]
    Camera(#[from] bambu_cam::Error),
    #[error("3MF: {0}")]
    ThreeMf(#[from] threemf::Error),
    #[error("{0}")]
    NotPrintable(String),
    #[error("the printer is busy ({0}); wait for the current job to finish or stop it first")]
    Busy(String),
    #[error("the printer's microSD card is full; delete some files on the SD card screen and try again")]
    StorageFull,
}

/// Whether the printer confirmed a command.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Outcome {
    Confirmed,
    /// Sent, but no acknowledgement arrived in time. Watch the status.
    Sent,
}

/// What would happen if a 3MF were printed now.
#[derive(Debug, Clone)]
pub struct PrintPlan {
    pub project: Project,
    pub plate: u32,
    pub mapping: AmsMapping,
}

const CONFIRM_TIMEOUT: Duration = Duration::from_secs(5);

/// A connected printer.
#[derive(Clone)]
pub struct Printer {
    info: PrinterInfo,
    pin: CertPin,
    tls: Arc<ClientConfig>,
    ftps_tls: Arc<ClientConfig>,
    mqtt: PrinterClient,
}

impl Printer {
    /// Start connecting. Returns immediately; see [`Printer::wait_connected`].
    pub fn connect(info: PrinterInfo) -> Result<Self, Error> {
        info.validate()?;
        let pin = match &info.cert_fingerprint {
            Some(fp) => CertPin::pinned(Fingerprint::from_hex(fp)?),
            None => CertPin::trust_on_first_use(),
        };
        let tls = bambu_tls::client_config(pin.clone());
        let ftps_tls = bambu_tls::ftps_client_config(pin.clone());
        let mut cfg = PrinterConfig::new(info.host.trim(), info.serial.trim(), info.access_code.trim());
        cfg.port = info.mqtt_port;
        cfg.pin = pin.clone();
        let mqtt = PrinterClient::connect(cfg);
        Ok(Self {
            info,
            pin,
            tls,
            ftps_tls,
            mqtt,
        })
    }

    /// The connection details, including the certificate fingerprint once
    /// it's known. Save this after the first successful connection.
    pub fn info(&self) -> PrinterInfo {
        let mut info = self.info.clone();
        if let Some(fp) = self.pin.fingerprint() {
            info.cert_fingerprint = Some(fp.to_hex());
        }
        info
    }

    pub async fn wait_connected(&self, timeout: Duration) -> Result<(), Connection> {
        self.mqtt.wait_connected(timeout).await
    }

    pub async fn wait_for_status(&self, timeout: Duration) -> Option<Arc<PrinterStatus>> {
        self.mqtt.wait_for_status(timeout).await
    }

    pub fn status(&self) -> watch::Receiver<Arc<PrinterStatus>> {
        self.mqtt.status()
    }

    pub fn current_status(&self) -> Arc<PrinterStatus> {
        self.mqtt.status().borrow().clone()
    }

    pub fn raw_status(&self) -> watch::Receiver<Arc<serde_json::Value>> {
        self.mqtt.raw_status()
    }

    pub fn connection(&self) -> watch::Receiver<Connection> {
        self.mqtt.connection()
    }

    pub fn events(&self) -> tokio::sync::broadcast::Receiver<Event> {
        self.mqtt.events()
    }

    /// Send a command; wait briefly for the printer's acknowledgement.
    pub async fn command(&self, cmd: Command) -> Result<Outcome, Error> {
        match self.mqtt.send_and_confirm(&cmd, CONFIRM_TIMEOUT).await {
            Ok(_) => Ok(Outcome::Confirmed),
            Err(bambu_mqtt::Error::Timeout(_)) => Ok(Outcome::Sent),
            Err(e) => Err(e.into()),
        }
    }

    pub async fn pause(&self) -> Result<Outcome, Error> {
        self.command(Command::Pause).await
    }

    pub async fn resume(&self) -> Result<Outcome, Error> {
        self.command(Command::Resume).await
    }

    pub async fn stop(&self) -> Result<Outcome, Error> {
        self.command(Command::Stop).await
    }

    /// Call when the app returns to the foreground or the network changes:
    /// checks the link within a few seconds and reconnects at once if it died.
    /// Returns `true` when the link is known to be working.
    pub async fn wake(&self) -> bool {
        self.wake_with(Duration::from_secs(10), Duration::from_secs(4)).await
    }

    /// [`Self::wake`] with explicit timings: check the link when nothing
    /// arrived for `stale_after`, and give the printer `probe` to answer.
    pub async fn wake_with(&self, stale_after: Duration, probe: Duration) -> bool {
        self.mqtt.wake(stale_after, probe).await
    }

    /// How long ago the printer last reported anything.
    pub fn last_report_age(&self) -> Option<Duration> {
        self.mqtt.last_message_age()
    }

    /// Disconnect from the printer. Background reconnects stop.
    pub async fn close(&self) {
        self.mqtt.close().await;
    }

    pub async fn refresh(&self) -> Result<(), Error> {
        Ok(self.mqtt.refresh().await?)
    }

    /// Open an FTPS session to the SD card.
    pub async fn files(&self) -> Result<bambu_ftps::FtpsClient, Error> {
        Ok(bambu_ftps::FtpsClient::connect_with_configs(
            self.info.host.trim(),
            self.info.ftps_port,
            self.info.access_code.trim(),
            self.ftps_tls.clone(),
            Some(self.tls.clone()),
        )
        .await?)
    }

    pub async fn list_files(&self) -> Result<Vec<RemoteFile>, Error> {
        let mut ftp = self.files().await?;
        let files = ftp.list("/").await?;
        let _ = ftp.quit().await;
        Ok(files)
    }

    pub async fn delete_file(&self, name: &str) -> Result<(), Error> {
        let mut ftp = self.files().await?;
        ftp.delete(name).await?;
        let _ = ftp.quit().await;
        Ok(())
    }

    /// Open the camera stream.
    pub async fn camera(&self) -> Result<CameraStream, Error> {
        Ok(CameraStream::connect_with_config(
            self.info.host.trim(),
            self.info.camera_port,
            self.info.access_code.trim(),
            self.tls.clone(),
        )
        .await?)
    }

    /// Work out how a 3MF would print: which plate and which AMS trays.
    /// `plate` defaults to the first sliced plate.
    pub fn plan_print(&self, bytes: &[u8], plate: Option<u32>) -> Result<PrintPlan, Error> {
        plan_print(bytes, plate, &self.current_status())
    }

    /// Upload a sliced 3MF to the SD card and start it.
    ///
    /// Refuses when a job is already loaded, when the plate isn't sliced, or
    /// when `use_ams` is on and a filament has no matching tray (unless the
    /// caller passes its own `ams_mapping`).
    pub async fn upload_and_print(
        &self,
        bytes: &[u8],
        file_name: &str,
        options: PrintOptions,
        progress: impl FnMut(u64, u64),
    ) -> Result<Outcome, Error> {
        let options = self.prepare_print(bytes, file_name, options)?;
        let mut ftp = self.files().await?;
        if let Err(e) = ftp.upload_bytes(bytes, &options.file, progress).await {
            drop(ftp);
            // The printer keeps whatever arrived. A cut-off 3MF left on the
            // card looks printable in the SD card list and frees no space,
            // so take it off, on a fresh connection since this one may be
            // dead. Best effort: the upload's error is what gets reported.
            self.remove_partial(&options.file).await;
            return Err(if e.is_storage_full() {
                Error::StorageFull
            } else {
                e.into()
            });
        }
        let _ = ftp.quit().await;
        self.command(Command::StartPrint(options)).await
    }

    async fn remove_partial(&self, name: &str) {
        let attempt = async {
            let mut ftp = self.files().await?;
            let r = ftp.delete(name).await;
            let _ = ftp.quit().await;
            r.map_err(Error::from)
        };
        match tokio::time::timeout(Duration::from_secs(10), attempt).await {
            Ok(Ok(())) => tracing::info!(name, "removed a partial upload"),
            Ok(Err(e)) => tracing::warn!(name, error = %e, "couldn't remove a partial upload"),
            Err(_) => tracing::warn!(name, "timed out removing a partial upload"),
        }
    }

    /// Download a file from the SD card, e.g. to preview a 3MF before reprinting it.
    pub async fn download_file(&self, name: &str) -> Result<Vec<u8>, Error> {
        let mut ftp = self.files().await?;
        let bytes = ftp.download(name).await?;
        let _ = ftp.quit().await;
        Ok(bytes)
    }

    /// Start a 3MF that is already on the SD card. `bytes` is its content
    /// (from [`Self::download_file`]), used to check the plate and match trays.
    pub async fn print_sd_file(&self, bytes: &[u8], sd_name: &str, options: PrintOptions) -> Result<Outcome, Error> {
        let options = self.prepare_print(bytes, sd_name, options)?;
        self.command(Command::StartPrint(options)).await
    }

    /// Checks shared by both ways of starting a print.
    fn prepare_print(&self, bytes: &[u8], file_name: &str, mut options: PrintOptions) -> Result<PrintOptions, Error> {
        let status = self.current_status();
        if let Some(state) = status.state.as_ref().filter(|s| s.is_active()) {
            return Err(Error::Busy(state.label().to_string()));
        }
        if status.firmware_update.is_some() {
            return Err(Error::NotPrintable(
                "the printer is updating its firmware. Wait until it's done and has restarted".into(),
            ));
        }
        if status.sd_card == Some(false) {
            return Err(Error::NotPrintable("there's no microSD card in the printer".into()));
        }
        let plan = plan_print(bytes, Some(options.plate), &status)?;
        if let Some(plate) = plan.project.plate(plan.plate) {
            fits_printer(plate, status.nozzle_diameter.as_deref()).map_err(Error::NotPrintable)?;
        }
        if options.use_ams && options.ams_mapping.is_empty() {
            if !plan.mapping.is_complete() {
                let missing: Vec<String> = plan
                    .mapping
                    .unmatched
                    .iter()
                    .map(|f| format!("{} {}", f.material, f.color))
                    .collect();
                return Err(Error::NotPrintable(format!(
                    "no loaded AMS tray matches: {}. Load the filament or choose trays by hand",
                    missing.join(", ")
                )));
            }
            options.ams_mapping = plan.mapping.mapping.clone();
        }
        options.file = file_name.trim_start_matches('/').to_string();
        Ok(options)
    }
}

/// Printers whose files a P1S turns away ("not compatible with current
/// printer model", 0500-4037). A file for the X1 family runs on a P1S, and
/// an unknown id is let through: the printer has the last word.
const OTHER_PRINTERS: &[(&str, &str)] = &[("N1", "A1 mini"), ("N2S", "A1"), ("O1D", "H2D")];

/// Checks the printer itself makes once the file arrives, done here first so
/// a mismatch is caught before an upload rather than as an error code after
/// it: the slicer's nozzle size against the installed one (0500-4038), and
/// files sliced for a printer of another kind.
pub fn fits_printer(plate: &threemf::Plate, printer_nozzle: Option<&str>) -> Result<(), String> {
    if let Some(name) = plate
        .printer_model_id
        .as_deref()
        .and_then(|id| OTHER_PRINTERS.iter().find(|(m, _)| *m == id.trim()))
        .map(|(_, name)| name)
    {
        return Err(format!(
            "this file was sliced for a Bambu Lab {name}, and the P1S won't print it. Slice it again for the P1S"
        ));
    }
    let size = |s: &str| s.split(',').next().and_then(|v| v.trim().parse::<f32>().ok());
    if let (Some(file), Some(installed)) = (
        plate.nozzle_diameter.as_deref().and_then(size),
        printer_nozzle.and_then(size),
    ) {
        if (file - installed).abs() > 0.01 {
            return Err(format!(
                "this file was sliced for a {file} mm nozzle, but the printer has a {installed} mm nozzle. Slice it again for {installed} mm, or set the right nozzle on the Device screen if the printer has it wrong"
            ));
        }
    }
    Ok(())
}

/// [`Printer::plan_print`] without a connection, for previews.
pub fn plan_print(bytes: &[u8], plate: Option<u32>, status: &PrinterStatus) -> Result<PrintPlan, Error> {
    let project = Project::from_bytes(bytes)?;
    if !project.is_sliced() {
        return Err(Error::NotPrintable(
            "this 3MF isn't sliced; in Bambu Studio or OrcaSlicer use \"Export plate sliced file\"".into(),
        ));
    }
    let plate_no = match plate {
        Some(n) => n,
        None => project.sliced_plates().next().map(|p| p.index).unwrap_or(1),
    };
    let p = project
        .plate(plate_no)
        .filter(|p| p.sliced)
        .ok_or_else(|| Error::NotPrintable(format!("plate {plate_no} isn't sliced in this file")))?;
    let trays: Vec<threemf::LoadedTray> = status
        .loaded_trays()
        .into_iter()
        .map(|(i, t)| threemf::LoadedTray {
            index: i as i32,
            material: t.material.clone().unwrap_or_default(),
            color: t.color.clone().unwrap_or_default(),
        })
        .collect();
    let mapping = threemf::auto_ams_mapping(&p.filaments, &trays);
    Ok(PrintPlan {
        plate: plate_no,
        mapping,
        project,
    })
}

#[cfg(test)]
mod fit_tests {
    use super::fits_printer;

    fn plate(model: Option<&str>, nozzle: Option<&str>) -> threemf::Plate {
        threemf::Plate {
            index: 1,
            sliced: true,
            printer_model_id: model.map(String::from),
            nozzle_diameter: nozzle.map(String::from),
            ..Default::default()
        }
    }

    #[test]
    fn a_p1s_file_with_the_right_nozzle_fits() {
        assert!(fits_printer(&plate(Some("C12"), Some("0.4")), Some("0.4")).is_ok());
        assert!(
            fits_printer(&plate(Some("BL-P001"), Some("0.4")), Some("0.4")).is_ok(),
            "X1 files run on a P1S"
        );
        assert!(
            fits_printer(&plate(None, None), None).is_ok(),
            "nothing known, nothing refused"
        );
        assert!(
            fits_printer(&plate(Some("C12"), Some("0.4")), None).is_ok(),
            "printer hasn't said yet"
        );
    }

    #[test]
    fn a_wrong_nozzle_or_printer_is_refused_before_upload() {
        let e = fits_printer(&plate(Some("C12"), Some("0.6")), Some("0.4")).unwrap_err();
        assert!(e.contains("0.6 mm nozzle") && e.contains("0.4 mm"), "{e}");
        let e = fits_printer(&plate(Some("N1"), Some("0.4")), Some("0.4")).unwrap_err();
        assert!(e.contains("A1 mini"), "{e}");
        assert!(
            fits_printer(&plate(Some("C12"), Some("0.4,0.4")), Some("0.40")).is_ok(),
            "same size written two ways"
        );
    }
}
