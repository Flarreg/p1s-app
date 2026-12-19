#![recursion_limit = "256"]
//! Bambu Lab local protocol model, focused on the P1 series (P1S / P1P).
//!
//! This crate does no I/O. It turns typed [`Command`]s into the JSON the
//! printer expects on `device/{serial}/request`, and folds the JSON the printer
//! publishes on `device/{serial}/report` into a [`StatusStore`] that exposes a
//! lenient, typed [`PrinterStatus`] view.
//!
//! The printer sends a full snapshot after a `pushall` request and small deltas
//! afterwards; every field is therefore optional and numbers may arrive as JSON
//! numbers or as strings.

mod command;
mod hms;
mod json;
mod report;
mod status;

pub use command::{
    limits, tray, Command, Fan, Light, NozzleKind, PrintOptions, Sensitivity, SpeedLevel, TrayFilament,
    ValidationError, XcamModule, NOZZLE_DIAMETERS,
};
pub use hms::{HmsCode, PrintError, Severity};
pub use report::{Ack, ModuleVersion, Report};
pub use status::{AmsSettings, AmsTray, AmsUnit, GcodeState, PrintStage, PrinterStatus, StatusStore, XcamStatus};

/// MQTT topic the printer publishes reports on.
pub fn report_topic(serial: &str) -> String {
    format!("device/{serial}/report")
}

/// MQTT topic the printer listens for requests on.
pub fn request_topic(serial: &str) -> String {
    format!("device/{serial}/request")
}

/// The fixed MQTT user name for local (LAN / Developer Mode) access.
pub const LAN_USERNAME: &str = "bblp";

/// Default local ports, from Bambu's published port list.
pub mod ports {
    pub const MQTT: u16 = 8883;
    pub const FTPS: u16 = 990;
    pub const CAMERA: u16 = 6000;
}
