//! Print failure detection for Swift: wraps [`p1s_watch::Watch`].

use std::sync::Mutex;
use std::time::Instant;

use p1s_watch::{FindingKind, Level, Sensitivity, StatusInput, Watch, WatchState};

use crate::{JobState, P1sError, StatusSnapshot};

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum WatchSensitivity {
    Low,
    Normal,
    High,
}

impl From<WatchSensitivity> for Sensitivity {
    fn from(s: WatchSensitivity) -> Self {
        match s {
            WatchSensitivity::Low => Self::Low,
            WatchSensitivity::Normal => Self::Normal,
            WatchSensitivity::High => Self::High,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum WatchFindingKind {
    Spaghetti,
    PartMoved,
    NothingOnPlate,
    CameraDark,
    NozzleTemperature,
    BedTemperature,
    LayerStalled,
    PartFanOff,
    SpoolLow,
}

impl From<FindingKind> for WatchFindingKind {
    fn from(k: FindingKind) -> Self {
        match k {
            FindingKind::Spaghetti => Self::Spaghetti,
            FindingKind::PartMoved => Self::PartMoved,
            FindingKind::NothingOnPlate => Self::NothingOnPlate,
            FindingKind::CameraDark => Self::CameraDark,
            FindingKind::NozzleTemperature => Self::NozzleTemperature,
            FindingKind::BedTemperature => Self::BedTemperature,
            FindingKind::LayerStalled => Self::LayerStalled,
            FindingKind::PartFanOff => Self::PartFanOff,
            FindingKind::SpoolLow => Self::SpoolLow,
        }
    }
}

impl From<WatchFindingKind> for FindingKind {
    fn from(k: WatchFindingKind) -> Self {
        match k {
            WatchFindingKind::Spaghetti => Self::Spaghetti,
            WatchFindingKind::PartMoved => Self::PartMoved,
            WatchFindingKind::NothingOnPlate => Self::NothingOnPlate,
            WatchFindingKind::CameraDark => Self::CameraDark,
            WatchFindingKind::NozzleTemperature => Self::NozzleTemperature,
            WatchFindingKind::BedTemperature => Self::BedTemperature,
            WatchFindingKind::LayerStalled => Self::LayerStalled,
            WatchFindingKind::PartFanOff => Self::PartFanOff,
            WatchFindingKind::SpoolLow => Self::SpoolLow,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, uniffi::Enum)]
pub enum WatchLevel {
    Info,
    Watch,
    Alert,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum WatchMode {
    /// Nothing printing.
    Idle,
    /// Collecting the first frames and layers.
    Learning,
    /// Camera and printer reports.
    Watching,
    /// Printer reports only: no camera picture, or too dark.
    ReportsOnly,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct WatchFinding {
    pub kind: WatchFindingKind,
    pub level: WatchLevel,
    /// 0–1, from the measurements; not a probability.
    pub confidence: f32,
    pub title: String,
    pub detail: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct WatchVerdict {
    pub mode: WatchMode,
    /// Worst first.
    pub findings: Vec<WatchFinding>,
    pub frames: u32,
}

/// Watches one printer's job. Thread-safe; feed it from any thread.
#[derive(uniffi::Object)]
pub struct FailureWatch {
    inner: Mutex<Watch>,
    clock: Instant,
}

impl FailureWatch {
    fn now(&self) -> f64 {
        self.clock.elapsed().as_secs_f64()
    }

    fn with<T>(&self, f: impl FnOnce(&mut Watch) -> T) -> T {
        f(&mut self.inner.lock().unwrap_or_else(|e| e.into_inner()))
    }
}

fn input(s: &StatusSnapshot, time_s: f64) -> StatusInput {
    let tray = s.active_tray.and_then(|i| {
        if i == 254 {
            s.external_spool.clone()
        } else {
            s.ams
                .iter()
                .flat_map(|a| a.trays.iter())
                .find(|t| t.index == i)
                .cloned()
        }
    });
    StatusInput {
        time_s,
        active: s.job_active,
        printing: s.state == JobState::Printing,
        job: s.job_name.clone().unwrap_or_default(),
        layer: s.layer.unwrap_or(0),
        total_layers: s.total_layers.unwrap_or(0),
        percent: u32::from(s.percent.unwrap_or(0)),
        nozzle: s.nozzle_temp,
        nozzle_target: s.nozzle_target,
        bed: s.bed_temp,
        bed_target: s.bed_target,
        part_fan_percent: s.part_fan_percent,
        material: tray.as_ref().and_then(|t| t.material.clone()),
        spool_left: tray.and_then(|t| t.remaining_percent),
    }
}

#[uniffi::export]
impl FailureWatch {
    #[uniffi::constructor]
    pub fn new(sensitivity: WatchSensitivity) -> std::sync::Arc<Self> {
        std::sync::Arc::new(Self {
            inner: Mutex::new(Watch::new(sensitivity.into())),
            clock: Instant::now(),
        })
    }

    pub fn set_sensitivity(&self, sensitivity: WatchSensitivity) {
        self.with(|w| w.set_sensitivity(sensitivity.into()));
    }

    /// Write temperatures in findings in °F (true) or °C (false).
    pub fn set_fahrenheit(&self, fahrenheit: bool) {
        self.with(|w| w.set_fahrenheit(fahrenheit));
    }

    pub fn update_status(&self, status: StatusSnapshot) {
        let now = self.now();
        self.with(|w| w.update_status(input(&status, now)));
    }

    /// Look at a camera frame (JPEG). Decoding takes a few milliseconds:
    /// call it off the main thread, about once every two seconds.
    pub fn add_frame(&self, jpeg: Vec<u8>) -> Result<(), P1sError> {
        let sample = p1s_watch::sample_jpeg(&jpeg, 320).map_err(|message| P1sError::Invalid { message })?;
        let now = self.now();
        self.with(|w| w.add_frame(&sample, now));
        Ok(())
    }

    /// A frame the PC server already analysed (its JSON answer).
    pub fn add_sample_json(&self, json: String) -> Result<(), P1sError> {
        let sample: p1s_watch::FrameSample = serde_json::from_str(&json)
            .ok()
            .filter(p1s_watch::FrameSample::is_valid)
            .ok_or_else(|| P1sError::Invalid {
                message: "the PC server sent an analysis the app can't read".into(),
            })?;
        let now = self.now();
        self.with(|w| w.add_frame(&sample, now));
        Ok(())
    }

    pub fn verdict(&self) -> WatchVerdict {
        let now = self.now();
        let v = self.with(|w| w.verdict(now));
        WatchVerdict {
            mode: match v.state {
                WatchState::Idle => WatchMode::Idle,
                WatchState::Learning => WatchMode::Learning,
                WatchState::Watching => WatchMode::Watching,
                WatchState::ReportsOnly => WatchMode::ReportsOnly,
            },
            findings: v
                .findings
                .into_iter()
                .map(|f| WatchFinding {
                    kind: f.kind.into(),
                    level: match f.level {
                        Level::Info => WatchLevel::Info,
                        Level::Watch => WatchLevel::Watch,
                        Level::Alert => WatchLevel::Alert,
                    },
                    confidence: f.confidence,
                    title: f.title,
                    detail: f.detail,
                })
                .collect(),
            frames: v.frames,
        }
    }

    /// Stop reporting this kind of finding until the next job.
    pub fn dismiss(&self, kind: WatchFindingKind) {
        self.with(|w| w.dismiss(kind.into()));
    }
}
