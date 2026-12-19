//! Printer tools the Bambu Handy app has: AMS filament settings, loading and
//! unloading, print options, calibration, the extruder, firmware versions,
//! SD card folders and timelapses.

use std::time::Duration;

use bambu_proto::{limits, tray, TrayFilament};
use p1s_core::{Command, Event};

use crate::{on_runtime, CommandResult, P1sError, PrinterSession, SdFile};

/// Filament to set for an AMS slot or the external spool.
#[derive(Debug, Clone, uniffi::Record)]
pub struct TrayFilamentSetting {
    /// Global tray index as in [`crate::Tray::index`]: AMS × 4 + slot, 254 = external spool.
    pub tray: u32,
    /// Bambu preset id, e.g. `GFA00` for PLA Basic.
    pub filament_id: String,
    /// `PLA`, `PETG`, …
    pub material: String,
    /// `RRGGBB` or `RRGGBBAA`.
    pub color_hex: String,
    pub nozzle_min: u16,
    pub nozzle_max: u16,
}

/// One part of the printer and its firmware.
#[derive(Debug, Clone, uniffi::Record)]
pub struct FirmwareModule {
    /// `ota` (the printer), `mc` (motion controller), `ams/0`, …
    pub name: String,
    pub version: Option<String>,
    pub hardware: Option<String>,
    pub serial: Option<String>,
}

/// Where each frame of a timelapse sits in its file.
#[derive(Debug, Clone, uniffi::Record)]
pub struct TimelapseIndex {
    pub offsets: Vec<u64>,
    pub lengths: Vec<u32>,
    pub fps: f64,
    pub width: u32,
    pub height: u32,
}

/// Read a P1S timelapse (an MJPEG AVI) so the app can play it frame by frame.
#[uniffi::export]
pub fn timelapse_index(bytes: Vec<u8>) -> Result<TimelapseIndex, P1sError> {
    let read = p1s_mock::avi::read(&bytes).ok_or_else(|| P1sError::Invalid {
        message: "this file isn't a timelapse the app can play".into(),
    })?;
    Ok(TimelapseIndex {
        offsets: read.frames.iter().map(|r| r.start as u64).collect(),
        lengths: read.frames.iter().map(|r| (r.end - r.start) as u32).collect(),
        fps: read.fps,
        width: read.width,
        height: read.height,
    })
}

#[uniffi::export(async_runtime = "tokio")]
impl PrinterSession {
    /// Load filament from a tray (index as in [`crate::Tray::index`]), or
    /// unload with 255. `temp` is the nozzle temperature to load at.
    pub async fn change_filament(&self, target: u32, temp: u16) -> Result<CommandResult, P1sError> {
        if self.job_loaded() {
            return Err(P1sError::Busy {
                message: "can't load or unload filament while a job is loaded".into(),
            });
        }
        self.run(Command::ChangeFilament { target, temp }).await
    }

    pub async fn unload_filament(&self) -> Result<CommandResult, P1sError> {
        self.change_filament(tray::UNLOAD, 220).await
    }

    /// Tell the printer what filament is in a slot.
    pub async fn set_tray_filament(&self, setting: TrayFilamentSetting) -> Result<CommandResult, P1sError> {
        let (ams_id, tray_id) = if setting.tray == tray::EXTERNAL {
            (255, tray::EXTERNAL)
        } else {
            (setting.tray / 4, setting.tray % 4)
        };
        self.run(Command::SetTrayFilament(TrayFilament {
            ams_id,
            tray_id,
            filament_id: setting.filament_id,
            material: setting.material,
            color: setting.color_hex,
            nozzle_min: setting.nozzle_min,
            nozzle_max: setting.nozzle_max,
        }))
        .await
    }

    /// AMS options: read the spool's tag when one goes in, read every slot at
    /// power on, estimate how much filament is left.
    pub async fn set_ams_options(
        &self,
        ams: u32,
        read_on_insert: bool,
        read_at_power_on: bool,
        estimate_remaining: bool,
    ) -> Result<CommandResult, P1sError> {
        self.run(Command::AmsSettings {
            ams_id: ams,
            insert_detect: read_on_insert,
            power_on_detect: read_at_power_on,
            remain_estimate: estimate_remaining,
        })
        .await
    }

    /// Print options; `None` leaves one as it is.
    pub async fn set_print_options(
        &self,
        auto_recovery: Option<bool>,
        auto_refill: Option<bool>,
    ) -> Result<CommandResult, P1sError> {
        self.run(Command::PrintOption {
            auto_recovery,
            auto_switch_filament: auto_refill,
        })
        .await
    }

    /// Start a calibration. Refused while a job is loaded.
    pub async fn calibrate(
        &self,
        bed_leveling: bool,
        vibration: bool,
        motor_noise: bool,
    ) -> Result<CommandResult, P1sError> {
        if self.job_loaded() {
            return Err(P1sError::Busy {
                message: "can't calibrate while a job is loaded".into(),
            });
        }
        self.run(Command::Calibrate {
            bed_leveling,
            vibration,
            motor_noise,
        })
        .await
    }

    /// Stop printing some parts of the running job, by the ids from
    /// [`crate::job_parts`]. Skipped parts can't be brought back.
    pub async fn skip_parts(&self, ids: Vec<u64>) -> Result<CommandResult, P1sError> {
        if !self.job_loaded() {
            return Err(P1sError::Invalid {
                message: "no print is running".into(),
            });
        }
        let mut ids = ids;
        ids.sort_unstable();
        ids.dedup();
        self.run(Command::SkipObjects(ids)).await
    }

    /// Push (positive) or pull back (negative) filament, in millimetres.
    /// Refused while a job is loaded or the nozzle is below 170 °C, where
    /// the filament would grind instead of flowing.
    pub async fn extrude(&self, millimetres: f32) -> Result<CommandResult, P1sError> {
        if self.job_loaded() {
            return Err(P1sError::Busy {
                message: "can't move filament while a job is loaded".into(),
            });
        }
        let nozzle = self.printer.current_status().nozzle_temp.unwrap_or(0.0);
        if nozzle < limits::MIN_EXTRUDE_C {
            return Err(P1sError::Invalid {
                message: format!(
                    "heat the nozzle to at least {:.0} °C first (it's {nozzle:.0} °C)",
                    limits::MIN_EXTRUDE_C
                ),
            });
        }
        self.run(Command::Extrude(millimetres)).await
    }

    /// Firmware versions of the printer, its motion controller and each AMS.
    pub async fn firmware_versions(&self) -> Result<Vec<FirmwareModule>, P1sError> {
        let printer = self.printer.clone();
        on_runtime(async move {
            let mut events = printer.events();
            printer.command(Command::GetVersion).await?;
            let wait = async {
                loop {
                    match events.recv().await {
                        Ok(Event::Version(v)) => return Some(v),
                        Ok(_) | Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                        Err(_) => return None,
                    }
                }
            };
            match tokio::time::timeout(Duration::from_secs(8), wait).await {
                Ok(Some(v)) => Ok(v
                    .into_iter()
                    .map(|m| FirmwareModule {
                        name: m.name,
                        version: m.sw_ver.filter(|s| !s.is_empty()),
                        hardware: m.hw_ver.filter(|s| !s.is_empty()),
                        serial: m.serial.filter(|s| !s.is_empty()),
                    })
                    .collect()),
                _ => Err(P1sError::Network {
                    message: "the printer didn't send its firmware versions".into(),
                }),
            }
        })
        .await
    }

    /// List a folder on the SD card, e.g. `/timelapse`.
    pub async fn list_folder(&self, path: String) -> Result<Vec<SdFile>, P1sError> {
        let printer = self.printer.clone();
        let files = on_runtime(async move {
            let mut ftp = printer.files().await?;
            let files = ftp.list(&path).await;
            let _ = ftp.quit().await;
            Ok::<_, p1s_core::Error>(files?)
        })
        .await?;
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
}

impl PrinterSession {
    fn job_loaded(&self) -> bool {
        self.printer
            .current_status()
            .state
            .as_ref()
            .is_some_and(|s| s.is_active())
    }
}
