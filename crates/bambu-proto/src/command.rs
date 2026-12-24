//! Requests sent to `device/{serial}/request`.

use serde_json::{json, Value};

/// Hard limits for the P1S, used to reject obviously wrong values before
/// they reach the printer. Taken from Bambu's P1S specifications.
pub mod limits {
    pub const NOZZLE_MAX_C: u16 = 300;
    pub const BED_MAX_C: u16 = 100;
    /// Build volume is 256 mm on each axis; a relative move never needs more.
    pub const MAX_MOVE_MM: f32 = 256.0;
    pub const MAX_FEED_MM_MIN: u32 = 12_000;
    /// One press of the extruder buttons feeds or retracts at most this much.
    pub const MAX_EXTRUDE_MM: f32 = 50.0;
    /// Most parts sent in one skip command.
    pub const MAX_SKIP_OBJECTS: usize = 256;
    /// The hotend has to be at least this hot before the extruder moves.
    pub const MIN_EXTRUDE_C: f32 = 170.0;
    /// Toolhead travel in the printer's own coordinates, 0 to this, for X and Y.
    pub const BED_XY_MM: f32 = 256.0;
    /// Bed travel for Z, 0 (nozzle at the bed) to this.
    pub const BED_Z_MM: f32 = 250.0;
    /// Most points in one traced path (outline check, drawing in the air).
    pub const MAX_PATH_POINTS: usize = 500;
    /// How far a traced path may lower the bed first, in millimetres.
    pub const MAX_PATH_LIFT_MM: f32 = 20.0;
}

/// Tray numbers in `ams_change_filament`: AMS index × 4 + slot, these two
/// for the spool holder on the back and for unloading.
pub mod tray {
    pub const EXTERNAL: u32 = 254;
    pub const UNLOAD: u32 = 255;
}

#[derive(Debug, Clone, PartialEq, thiserror::Error)]
pub enum ValidationError {
    #[error("nozzle temperature {0} °C is above the P1S maximum of {max} °C", max = limits::NOZZLE_MAX_C)]
    NozzleTooHot(u16),
    #[error("bed temperature {0} °C is above the P1S maximum of {max} °C", max = limits::BED_MAX_C)]
    BedTooHot(u16),
    #[error("fan speed {0}% is above 100%")]
    FanOutOfRange(u8),
    #[error("position {0} mm is outside the printer's travel")]
    OutsideBed(f32),
    #[error("a path needs 2 to {max} points", max = limits::MAX_PATH_POINTS)]
    BadPath,
    #[error("move of {0} mm is outside ±{max} mm", max = limits::MAX_MOVE_MM)]
    MoveTooFar(f32),
    #[error("feed rate {0} mm/min is outside 1..={max}", max = limits::MAX_FEED_MM_MIN)]
    BadFeed(u32),
    #[error("plate numbers start at 1")]
    BadPlate,
    #[error("file name must be a plain name or path on the SD card without '..', quotes or control characters")]
    BadFileName,
    #[error("G-code must not be empty")]
    EmptyGcode,
    #[error("AMS slot {0} doesn't exist")]
    BadTray(u32),
    #[error("filament details are invalid: {0}")]
    BadFilament(&'static str),
    #[error("extrude between 0.1 and {max} mm at a time", max = limits::MAX_EXTRUDE_MM)]
    BadExtrude(f32),
    #[error("choose at least one calibration")]
    NoCalibration,
    #[error("choose between 1 and {max} parts to skip", max = limits::MAX_SKIP_OBJECTS)]
    BadSkip,
}

/// Print speed profiles, as shown on the printer screen.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SpeedLevel {
    Silent = 1,
    Standard = 2,
    Sport = 3,
    Ludicrous = 4,
}

impl SpeedLevel {
    pub fn from_level(level: i64) -> Option<Self> {
        Some(match level {
            1 => Self::Silent,
            2 => Self::Standard,
            3 => Self::Sport,
            4 => Self::Ludicrous,
            _ => return None,
        })
    }

    pub fn label(self) -> &'static str {
        match self {
            Self::Silent => "Silent",
            Self::Standard => "Standard",
            Self::Sport => "Sport",
            Self::Ludicrous => "Ludicrous",
        }
    }
}

/// The P1S's controllable fans, by their `M106 P<n>` index.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Fan {
    /// Part cooling fan on the toolhead.
    Part = 1,
    /// Auxiliary fan on the left side of the chamber.
    Aux = 2,
    /// Chamber exhaust fan at the back.
    Chamber = 3,
}

/// Lights the P1S exposes. (The X1's `work_light` doesn't exist on a P1S.)
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Light {
    Chamber,
}

impl Light {
    fn node(self) -> &'static str {
        match self {
            Self::Chamber => "chamber_light",
        }
    }
}

/// The printer's own camera checks (`xcam`), as named in its settings.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum XcamModule {
    /// Spots a print that has come loose and turned into "spaghetti".
    Spaghetti,
    /// Watches the whole print (`printing_monitor`).
    PrintMonitor,
    /// Checks the build plate's marker matches the plate type.
    BuildplateMarker,
}

impl XcamModule {
    pub fn name(self) -> &'static str {
        match self {
            Self::Spaghetti => "spaghetti_detector",
            Self::PrintMonitor => "printing_monitor",
            Self::BuildplateMarker => "buildplate_marker_detector",
        }
    }
}

/// How readily the printer's camera check pauses a print.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Sensitivity {
    Low,
    Medium,
    High,
}

impl Sensitivity {
    pub fn name(self) -> &'static str {
        match self {
            Self::Low => "low",
            Self::Medium => "medium",
            Self::High => "high",
        }
    }

    pub fn parse(s: &str) -> Option<Self> {
        Some(match s {
            "low" => Self::Low,
            "medium" | "middle" => Self::Medium,
            "high" => Self::High,
            _ => return None,
        })
    }
}

/// The nozzle fitted, as the printer is told in its settings.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum NozzleKind {
    StainlessSteel,
    HardenedSteel,
}

impl NozzleKind {
    pub fn name(self) -> &'static str {
        match self {
            Self::StainlessSteel => "stainless_steel",
            Self::HardenedSteel => "hardened_steel",
        }
    }
}

/// Nozzle sizes Bambu makes for the P1S.
pub const NOZZLE_DIAMETERS: [f32; 4] = [0.2, 0.4, 0.6, 0.8];

/// Options for starting a sliced 3MF that is already on the SD card.
#[derive(Debug, Clone, PartialEq)]
pub struct PrintOptions {
    /// Path of the 3MF on the SD card, relative to its root (e.g. `cube.3mf`).
    pub file: String,
    /// 1-based plate number inside the 3MF.
    pub plate: u32,
    /// Name shown on the printer screen; defaults to the file stem.
    pub job_name: Option<String>,
    pub use_ams: bool,
    /// One AMS tray index per filament in the 3MF (0..=3 for the first AMS,
    /// 4..=7 for the second, 254 for the external spool).
    pub ams_mapping: Vec<i32>,
    pub bed_leveling: bool,
    pub flow_calibration: bool,
    pub vibration_calibration: bool,
    pub timelapse: bool,
    pub layer_inspect: bool,
    /// Override for the `url` field. By default `file:///sdcard/<file>`.
    pub url: Option<String>,
}

impl PrintOptions {
    pub fn new(file: impl Into<String>) -> Self {
        Self {
            file: file.into(),
            plate: 1,
            job_name: None,
            use_ams: false,
            ams_mapping: Vec::new(),
            bed_leveling: true,
            flow_calibration: true,
            vibration_calibration: true,
            timelapse: false,
            // Needs the X1 lidar; a P1S has none.
            layer_inspect: false,
            url: None,
        }
    }
}

/// A request to the printer.
#[derive(Debug, Clone, PartialEq)]
pub enum Command {
    /// Ask for a full status snapshot.
    PushAll,
    /// Ask for firmware and module versions.
    GetVersion,
    Pause,
    Resume,
    Stop,
    SetSpeed(SpeedLevel),
    SetNozzleTemp(u16),
    SetBedTemp(u16),
    /// Fan speed in percent, 0–100.
    SetFan(Fan, u8),
    SetLight(Light, bool),
    /// Home all axes.
    Home,
    /// Relative move of one or more axes, in millimetres.
    Move {
        x: f32,
        y: f32,
        z: f32,
        feed_mm_min: u32,
    },
    /// Raw G-code lines. Use with care: the printer runs them as given.
    Gcode(String),
    /// Start a 3MF on the SD card.
    StartPrint(PrintOptions),
    /// Load the filament in `target` (AMS index × 4 + slot, or
    /// [`tray::EXTERNAL`]), or unload with [`tray::UNLOAD`]. The printer
    /// heats the nozzle to `temp` for the swap.
    ChangeFilament {
        target: u32,
        temp: u16,
    },
    /// Tell the AMS what filament is in a slot (for spools without RFID).
    SetTrayFilament(TrayFilament),
    /// AMS behaviour, as in the printer's AMS settings.
    AmsSettings {
        ams_id: u32,
        /// Read a Bambu spool's RFID tag when it is inserted.
        insert_detect: bool,
        /// Read every slot's tag when the printer starts.
        power_on_detect: bool,
        /// Estimate what's left on Bambu spools.
        remain_estimate: bool,
    },
    /// Print options from the printer's settings. `None` leaves one as is.
    PrintOption {
        /// Recover automatically when a motor skips steps.
        auto_recovery: Option<bool>,
        /// Switch to a matching spool in another slot when one runs out.
        auto_switch_filament: Option<bool>,
    },
    /// Run calibrations outside a print.
    Calibrate {
        bed_leveling: bool,
        vibration: bool,
        motor_noise: bool,
    },
    /// Feed (positive) or retract (negative) filament, in millimetres.
    Extrude(f32),
    /// Stop printing these parts of the running job, by the ids the slicer
    /// gave them (`identify_id` in the 3MF). The printer can't bring a part
    /// back once it's skipped.
    SkipObjects(Vec<u64>),
    /// Move to a position in the printer's coordinates (after homing). An
    /// axis left `None` stays where it is.
    MoveTo {
        x: Option<f32>,
        y: Option<f32>,
        z: Option<f32>,
        feed_mm_min: u32,
    },
    /// Lower the bed by `lift_mm`, then move the toolhead through these
    /// points with no filament: an outline check or a drawing in the air.
    TracePath {
        points: Vec<(f32, f32)>,
        lift_mm: f32,
        feed_mm_min: u32,
    },
    /// Turn one of the printer's camera checks on or off.
    Xcam {
        module: XcamModule,
        enabled: bool,
        /// Pause the print when it triggers (only the spaghetti check has this).
        pause_print: Option<bool>,
        sensitivity: Option<Sensitivity>,
    },
    /// Tell the printer which nozzle is fitted.
    SetNozzle {
        diameter: f32,
        kind: NozzleKind,
    },
    /// The camera's own recording, used for the printer's video.
    CameraRecording(bool),
    /// Record a timelapse of every print.
    CameraTimelapse(bool),
    /// Flash the chamber light a few times, to find the printer.
    BlinkLight,
}

/// A filament description for [`Command::SetTrayFilament`].
#[derive(Debug, Clone, PartialEq)]
pub struct TrayFilament {
    /// 0–3 for the first AMS; 255 with `tray_id` 254 for the external spool.
    pub ams_id: u32,
    pub tray_id: u32,
    /// Bambu's filament preset id, e.g. "GFA00" for Bambu PLA Basic.
    pub filament_id: String,
    /// Material, e.g. "PLA".
    pub material: String,
    /// `RRGGBB` or `RRGGBBAA` hex.
    pub color: String,
    pub nozzle_min: u16,
    pub nozzle_max: u16,
}

impl TrayFilament {
    fn check(&self) -> Result<(), ValidationError> {
        let external = self.ams_id == 255 && self.tray_id == tray::EXTERNAL;
        if !external && (self.ams_id > 3 || self.tray_id > 3) {
            return Err(ValidationError::BadTray(self.ams_id * 4 + self.tray_id));
        }
        let plain = |s: &str, max: usize| {
            !s.is_empty() && s.len() <= max && s.chars().all(|c| c.is_ascii_alphanumeric() || "-+ ".contains(c))
        };
        if !plain(&self.material, 16) {
            return Err(ValidationError::BadFilament("material"));
        }
        if !plain(&self.filament_id, 16) {
            return Err(ValidationError::BadFilament("preset"));
        }
        let hex = self.color.trim_start_matches('#');
        if !(hex.len() == 6 || hex.len() == 8) || !hex.chars().all(|c| c.is_ascii_hexdigit()) {
            return Err(ValidationError::BadFilament("colour"));
        }
        if self.nozzle_min > self.nozzle_max || self.nozzle_max > limits::NOZZLE_MAX_C || self.nozzle_min < 150 {
            return Err(ValidationError::BadFilament("nozzle temperatures"));
        }
        Ok(())
    }

    /// The colour as the printer stores it: upper-case `RRGGBBAA`.
    fn color_rgba(&self) -> String {
        let hex = self.color.trim_start_matches('#').to_ascii_uppercase();
        if hex.len() == 6 {
            format!("{hex}FF")
        } else {
            hex
        }
    }
}

impl Command {
    /// Check values against the P1S's limits.
    pub fn validate(&self) -> Result<(), ValidationError> {
        match self {
            Self::SetNozzleTemp(t) if *t > limits::NOZZLE_MAX_C => Err(ValidationError::NozzleTooHot(*t)),
            Self::SetBedTemp(t) if *t > limits::BED_MAX_C => Err(ValidationError::BedTooHot(*t)),
            Self::SetFan(_, p) if *p > 100 => Err(ValidationError::FanOutOfRange(*p)),
            Self::Move { x, y, z, feed_mm_min } => {
                for d in [*x, *y, *z] {
                    if !d.is_finite() || d.abs() > limits::MAX_MOVE_MM {
                        return Err(ValidationError::MoveTooFar(d));
                    }
                }
                if *feed_mm_min == 0 || *feed_mm_min > limits::MAX_FEED_MM_MIN {
                    return Err(ValidationError::BadFeed(*feed_mm_min));
                }
                Ok(())
            }
            Self::Gcode(g) if g.trim().is_empty() => Err(ValidationError::EmptyGcode),
            Self::ChangeFilament { target, temp } => {
                if *target > 15 && *target != tray::EXTERNAL && *target != tray::UNLOAD {
                    return Err(ValidationError::BadTray(*target));
                }
                if *temp > limits::NOZZLE_MAX_C {
                    return Err(ValidationError::NozzleTooHot(*temp));
                }
                Ok(())
            }
            Self::SetTrayFilament(f) => f.check(),
            Self::AmsSettings { ams_id, .. } if *ams_id > 3 => Err(ValidationError::BadTray(*ams_id * 4)),
            Self::Calibrate {
                bed_leveling: false,
                vibration: false,
                motor_noise: false,
            } => Err(ValidationError::NoCalibration),
            Self::Extrude(mm) if !mm.is_finite() || mm.abs() < 0.1 || mm.abs() > limits::MAX_EXTRUDE_MM => {
                Err(ValidationError::BadExtrude(*mm))
            }
            Self::SkipObjects(ids) if ids.is_empty() || ids.len() > limits::MAX_SKIP_OBJECTS => {
                Err(ValidationError::BadSkip)
            }
            Self::MoveTo { x, y, z, feed_mm_min } => {
                for (v, max) in [(x, limits::BED_XY_MM), (y, limits::BED_XY_MM), (z, limits::BED_Z_MM)] {
                    if let Some(v) = v {
                        if !v.is_finite() || *v < 0.0 || *v > max {
                            return Err(ValidationError::OutsideBed(*v));
                        }
                    }
                }
                if x.is_none() && y.is_none() && z.is_none() {
                    return Err(ValidationError::BadPath);
                }
                if *feed_mm_min == 0 || *feed_mm_min > limits::MAX_FEED_MM_MIN {
                    return Err(ValidationError::BadFeed(*feed_mm_min));
                }
                Ok(())
            }
            Self::TracePath {
                points,
                lift_mm,
                feed_mm_min,
            } => {
                if points.len() < 2 || points.len() > limits::MAX_PATH_POINTS {
                    return Err(ValidationError::BadPath);
                }
                for &(x, y) in points {
                    for v in [x, y] {
                        if !v.is_finite() || !(0.0..=limits::BED_XY_MM).contains(&v) {
                            return Err(ValidationError::OutsideBed(v));
                        }
                    }
                }
                if !lift_mm.is_finite() || *lift_mm < 0.0 || *lift_mm > limits::MAX_PATH_LIFT_MM {
                    return Err(ValidationError::MoveTooFar(*lift_mm));
                }
                if *feed_mm_min == 0 || *feed_mm_min > limits::MAX_FEED_MM_MIN {
                    return Err(ValidationError::BadFeed(*feed_mm_min));
                }
                Ok(())
            }
            Self::SetNozzle { diameter, .. } if !NOZZLE_DIAMETERS.iter().any(|d| (d - diameter).abs() < 0.001) => {
                Err(ValidationError::BadFilament("nozzle size"))
            }
            Self::StartPrint(o) => {
                if o.plate == 0 {
                    return Err(ValidationError::BadPlate);
                }
                if !is_safe_sd_path(&o.file) {
                    return Err(ValidationError::BadFileName);
                }
                Ok(())
            }
            _ => Ok(()),
        }
    }

    /// The command name the printer echoes back in its acknowledgement.
    pub fn name(&self) -> &'static str {
        match self {
            Self::PushAll => "pushall",
            Self::GetVersion => "get_version",
            Self::Pause => "pause",
            Self::Resume => "resume",
            Self::Stop => "stop",
            Self::SetSpeed(_) => "print_speed",
            Self::SetNozzleTemp(_)
            | Self::SetBedTemp(_)
            | Self::SetFan(..)
            | Self::Home
            | Self::Move { .. }
            | Self::MoveTo { .. }
            | Self::TracePath { .. }
            | Self::Extrude(_)
            | Self::Gcode(_) => "gcode_line",
            Self::ChangeFilament { .. } => "ams_change_filament",
            Self::SetTrayFilament(_) => "ams_filament_setting",
            Self::AmsSettings { .. } => "ams_user_setting",
            Self::PrintOption { .. } => "print_option",
            Self::Calibrate { .. } => "calibration",
            Self::SetLight(..) | Self::BlinkLight => "ledctrl",
            Self::Xcam { .. } => "xcam_control_set",
            Self::SetNozzle { .. } => "set_accessories",
            Self::CameraRecording(_) => "ipcam_record_set",
            Self::CameraTimelapse(_) => "ipcam_timelapse",
            Self::StartPrint(_) => "project_file",
            Self::SkipObjects(_) => "skip_objects",
        }
    }

    /// Build the JSON payload. `sequence_id` lets acknowledgements be matched
    /// to requests.
    pub fn to_json(&self, sequence_id: u64) -> Value {
        let seq = sequence_id.to_string();
        let print =
            |command: &str, param: String| json!({"print": {"sequence_id": seq, "command": command, "param": param}});
        let gcode = |g: String| print("gcode_line", ensure_newline(g));
        match self {
            Self::PushAll => json!({"pushing": {
                "sequence_id": seq, "command": "pushall", "version": 1, "push_target": 1
            }}),
            Self::GetVersion => json!({"info": {"sequence_id": seq, "command": "get_version"}}),
            Self::Pause => print("pause", String::new()),
            Self::Resume => print("resume", String::new()),
            Self::Stop => print("stop", String::new()),
            Self::SetSpeed(level) => print("print_speed", (*level as u8).to_string()),
            Self::SetNozzleTemp(t) => gcode(format!("M104 S{t}")),
            Self::SetBedTemp(t) => gcode(format!("M140 S{t}")),
            Self::SetFan(fan, pct) => {
                let s = (u32::from(*pct.min(&100)) * 255 + 50) / 100;
                gcode(format!("M106 P{} S{s}", *fan as u8))
            }
            Self::SetLight(light, on) => json!({"system": {
                "sequence_id": seq,
                "command": "ledctrl",
                "led_node": light.node(),
                "led_mode": if *on { "on" } else { "off" },
                "led_on_time": 500,
                "led_off_time": 500,
                "loop_times": 0,
                "interval_time": 0
            }}),
            Self::Home => gcode("G28".into()),
            Self::Move { x, y, z, feed_mm_min } => {
                let mut axes = String::new();
                for (name, d) in [("X", x), ("Y", y), ("Z", z)] {
                    if *d != 0.0 {
                        axes.push_str(&format!(" {name}{}", fmt_mm(*d)));
                    }
                }
                gcode(format!("M211 S\nM211 X1 Y1 Z1\nM1002 push_ref_mode\nG91\nG1{axes} F{feed_mm_min}\nM1002 pop_ref_mode\nM211 R"))
            }
            Self::Gcode(g) => gcode(g.clone()),
            Self::Extrude(mm) => gcode(format!("M83\nG1 E{} F300\nM82", fmt_mm(*mm))),
            Self::ChangeFilament { target, temp } => json!({"print": {
                "sequence_id": seq,
                "command": "ams_change_filament",
                "target": target,
                "curr_temp": temp,
                "tar_temp": temp
            }}),
            Self::SetTrayFilament(f) => json!({"print": {
                "sequence_id": seq,
                "command": "ams_filament_setting",
                "ams_id": f.ams_id,
                "tray_id": f.tray_id,
                "tray_info_idx": f.filament_id,
                "tray_color": f.color_rgba(),
                "nozzle_temp_min": f.nozzle_min,
                "nozzle_temp_max": f.nozzle_max,
                "tray_type": f.material
            }}),
            Self::AmsSettings {
                ams_id,
                insert_detect,
                power_on_detect,
                remain_estimate,
            } => json!({"print": {
                "sequence_id": seq,
                "command": "ams_user_setting",
                "ams_id": ams_id,
                "tray_read_option": insert_detect,
                "startup_read_option": power_on_detect,
                "calibrate_remain_flag": remain_estimate
            }}),
            Self::PrintOption {
                auto_recovery,
                auto_switch_filament,
            } => {
                let mut body = json!({"sequence_id": seq, "command": "print_option"});
                if let Some(on) = auto_recovery {
                    body["auto_recovery"] = json!(on);
                }
                if let Some(on) = auto_switch_filament {
                    body["auto_switch_filament"] = json!(on);
                }
                json!({ "print": body })
            }
            Self::Calibrate {
                bed_leveling,
                vibration,
                motor_noise,
            } => {
                // Bit 1 bed leveling, bit 2 vibration compensation, bit 3
                // motor noise cancellation, as Bambu Studio sends them.
                let option =
                    (u32::from(*bed_leveling) << 1) | (u32::from(*vibration) << 2) | (u32::from(*motor_noise) << 3);
                json!({"print": {"sequence_id": seq, "command": "calibration", "option": option}})
            }
            Self::SkipObjects(ids) => {
                json!({"print": {"sequence_id": seq, "command": "skip_objects", "obj_list": ids}})
            }
            Self::MoveTo { x, y, z, feed_mm_min } => {
                let mut axes = String::new();
                for (name, v) in [("X", x), ("Y", y), ("Z", z)] {
                    if let Some(v) = v {
                        axes.push_str(&format!(" {name}{}", fmt_mm(*v)));
                    }
                }
                gcode(format!("M211 S\nM211 X1 Y1 Z1\nM1002 push_ref_mode\nG90\nG1{axes} F{feed_mm_min}\nM1002 pop_ref_mode\nM211 R"))
            }
            Self::TracePath {
                points,
                lift_mm,
                feed_mm_min,
            } => {
                let mut g = String::from("M211 S\nM211 X1 Y1 Z1\nM1002 push_ref_mode\n");
                if *lift_mm > 0.0 {
                    g.push_str(&format!("G91\nG1 Z{} F600\n", fmt_mm(*lift_mm)));
                }
                g.push_str("G90\n");
                for (x, y) in points {
                    g.push_str(&format!("G1 X{} Y{} F{feed_mm_min}\n", fmt_mm(*x), fmt_mm(*y)));
                }
                g.push_str("M1002 pop_ref_mode\nM211 R");
                gcode(g)
            }
            Self::Xcam {
                module,
                enabled,
                pause_print,
                sensitivity,
            } => {
                let mut body = json!({
                    "sequence_id": seq,
                    "command": "xcam_control_set",
                    "module_name": module.name(),
                    "control": enabled,
                    "enable": enabled,
                });
                if let Some(p) = pause_print {
                    body["print_halt"] = json!(p);
                }
                if let Some(s) = sensitivity {
                    body["halt_print_sensitivity"] = json!(s.name());
                }
                json!({ "xcam": body })
            }
            Self::SetNozzle { diameter, kind } => json!({"system": {
                "sequence_id": seq,
                "command": "set_accessories",
                "accessory_type": "nozzle",
                "nozzle_diameter": (diameter * 10.0).round() / 10.0,
                "nozzle_type": kind.name()
            }}),
            Self::CameraRecording(on) => json!({"camera": {
                "sequence_id": seq,
                "command": "ipcam_record_set",
                "control": if *on { "enable" } else { "disable" }
            }}),
            Self::CameraTimelapse(on) => json!({"camera": {
                "sequence_id": seq,
                "command": "ipcam_timelapse",
                "control": if *on { "enable" } else { "disable" }
            }}),
            Self::BlinkLight => json!({"system": {
                "sequence_id": seq,
                "command": "ledctrl",
                "led_node": "chamber_light",
                "led_mode": "flashing",
                "led_on_time": 300,
                "led_off_time": 300,
                "loop_times": 5,
                "interval_time": 0
            }}),
            Self::StartPrint(o) => {
                let job = o.job_name.clone().unwrap_or_else(|| file_stem(&o.file));
                let url = o
                    .url
                    .clone()
                    .unwrap_or_else(|| format!("file:///sdcard/{}", o.file.trim_start_matches('/')));
                let mapping: Vec<Value> = o.ams_mapping.iter().map(|&t| json!(t)).collect();
                json!({"print": {
                    "sequence_id": seq,
                    "command": "project_file",
                    "param": format!("Metadata/plate_{}.gcode", o.plate),
                    "url": url,
                    "file": o.file.trim_start_matches('/'),
                    "subtask_name": job,
                    "project_id": "0",
                    "profile_id": "0",
                    "task_id": "0",
                    "subtask_id": "0",
                    "md5": "",
                    "bed_type": "auto",
                    "timelapse": o.timelapse,
                    "bed_leveling": o.bed_leveling,
                    "flow_cali": o.flow_calibration,
                    "vibration_cali": o.vibration_calibration,
                    "layer_inspect": o.layer_inspect,
                    "use_ams": o.use_ams,
                    "ams_mapping": mapping
                }})
            }
        }
    }
}

fn ensure_newline(mut g: String) -> String {
    if !g.ends_with('\n') {
        g.push('\n');
    }
    g
}

fn fmt_mm(d: f32) -> String {
    let s = format!("{d:.2}");
    s.trim_end_matches('0').trim_end_matches('.').to_string()
}

fn file_stem(path: &str) -> String {
    let name = path.rsplit('/').next().unwrap_or(path);
    name.strip_suffix(".gcode.3mf")
        .or_else(|| name.strip_suffix(".3mf"))
        .unwrap_or(name)
        .to_string()
}

/// A path is safe to place in a JSON URL and an FTP command: no parent
/// directory segments, quotes, backslashes or control characters.
pub(crate) fn is_safe_sd_path(path: &str) -> bool {
    !path.trim().is_empty()
        && !path.split('/').any(|seg| seg == "..")
        && !path.chars().any(|c| c.is_control() || matches!(c, '"' | '\\'))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pushall_shape() {
        let v = Command::PushAll.to_json(7);
        assert_eq!(v["pushing"]["command"], "pushall");
        assert_eq!(v["pushing"]["sequence_id"], "7");
    }

    #[test]
    fn pause_resume_stop() {
        for (c, name) in [
            (Command::Pause, "pause"),
            (Command::Resume, "resume"),
            (Command::Stop, "stop"),
        ] {
            let v = c.to_json(1);
            assert_eq!(v["print"]["command"], name);
            assert_eq!(v["print"]["param"], "");
            assert_eq!(c.name(), name);
        }
    }

    #[test]
    fn temps_and_fans_become_gcode() {
        assert_eq!(Command::SetBedTemp(60).to_json(1)["print"]["param"], "M140 S60\n");
        assert_eq!(Command::SetNozzleTemp(220).to_json(1)["print"]["param"], "M104 S220\n");
        assert_eq!(
            Command::SetFan(Fan::Part, 100).to_json(1)["print"]["param"],
            "M106 P1 S255\n"
        );
        assert_eq!(
            Command::SetFan(Fan::Chamber, 50).to_json(1)["print"]["param"],
            "M106 P3 S128\n"
        );
        assert_eq!(
            Command::SetFan(Fan::Aux, 0).to_json(1)["print"]["param"],
            "M106 P2 S0\n"
        );
    }

    #[test]
    fn validation() {
        assert!(Command::SetNozzleTemp(301).validate().is_err());
        assert!(Command::SetNozzleTemp(300).validate().is_ok());
        assert!(Command::SetBedTemp(101).validate().is_err());
        assert!(Command::SetFan(Fan::Part, 101).validate().is_err());
        assert!(Command::Move {
            x: 300.0,
            y: 0.0,
            z: 0.0,
            feed_mm_min: 3000
        }
        .validate()
        .is_err());
        assert!(Command::Move {
            x: 10.0,
            y: 0.0,
            z: 0.0,
            feed_mm_min: 0
        }
        .validate()
        .is_err());
        assert!(Command::Gcode("  ".into()).validate().is_err());
        let mut o = PrintOptions::new("../etc.3mf");
        assert!(Command::StartPrint(o.clone()).validate().is_err());
        o.file = "ok.3mf".into();
        o.plate = 0;
        assert!(Command::StartPrint(o.clone()).validate().is_err());
        o.plate = 2;
        assert!(Command::StartPrint(o).validate().is_ok());
    }

    #[test]
    fn move_gcode() {
        let v = Command::Move {
            x: 10.0,
            y: -2.5,
            z: 0.0,
            feed_mm_min: 3000,
        }
        .to_json(1);
        let p = v["print"]["param"].as_str().unwrap();
        assert!(p.contains("G91\nG1 X10 Y-2.5 F3000\n"), "{p}");
    }

    #[test]
    fn move_to_and_paths() {
        let v = Command::MoveTo {
            x: Some(128.0),
            y: None,
            z: Some(10.0),
            feed_mm_min: 6000,
        }
        .to_json(2);
        let p = v["print"]["param"].as_str().unwrap();
        assert!(p.contains("G90\nG1 X128 Z10 F6000\n"), "{p}");
        assert!(p.contains("M211 X1 Y1 Z1"), "soft limits on: {p}");
        assert!(Command::MoveTo {
            x: Some(-1.0),
            y: None,
            z: None,
            feed_mm_min: 6000
        }
        .validate()
        .is_err());
        assert!(Command::MoveTo {
            x: None,
            y: Some(257.0),
            z: None,
            feed_mm_min: 6000
        }
        .validate()
        .is_err());
        assert!(Command::MoveTo {
            x: None,
            y: None,
            z: None,
            feed_mm_min: 6000
        }
        .validate()
        .is_err());
        assert!(Command::MoveTo {
            x: Some(f32::NAN),
            y: None,
            z: None,
            feed_mm_min: 6000
        }
        .validate()
        .is_err());

        let t = Command::TracePath {
            points: vec![(10.0, 10.0), (50.0, 10.0), (50.0, 40.0)],
            lift_mm: 5.0,
            feed_mm_min: 3000,
        };
        t.validate().unwrap();
        let p = t.to_json(3)["print"]["param"].as_str().unwrap().to_string();
        assert!(p.contains("G91\nG1 Z5 F600\nG90\nG1 X10 Y10 F3000\n"), "{p}");
        assert!(!p.contains(" E"), "never extrudes: {p}");
        let one = Command::TracePath {
            points: vec![(1.0, 1.0)],
            lift_mm: 5.0,
            feed_mm_min: 3000,
        };
        assert!(one.validate().is_err());
        let far = Command::TracePath {
            points: vec![(1.0, 1.0), (300.0, 1.0)],
            lift_mm: 5.0,
            feed_mm_min: 3000,
        };
        assert!(far.validate().is_err());
        let deep = Command::TracePath {
            points: vec![(1.0, 1.0), (2.0, 1.0)],
            lift_mm: 50.0,
            feed_mm_min: 3000,
        };
        assert!(deep.validate().is_err());
    }

    #[test]
    fn printer_settings_commands() {
        let v = Command::Xcam {
            module: XcamModule::Spaghetti,
            enabled: true,
            pause_print: Some(true),
            sensitivity: Some(Sensitivity::High),
        }
        .to_json(5);
        assert_eq!(v["xcam"]["command"], "xcam_control_set");
        assert_eq!(v["xcam"]["module_name"], "spaghetti_detector");
        assert_eq!(v["xcam"]["halt_print_sensitivity"], "high");
        let n = Command::SetNozzle {
            diameter: 0.6,
            kind: NozzleKind::HardenedSteel,
        };
        n.validate().unwrap();
        assert_eq!(n.to_json(6)["system"]["nozzle_type"], "hardened_steel");
        assert!(Command::SetNozzle {
            diameter: 0.5,
            kind: NozzleKind::StainlessSteel
        }
        .validate()
        .is_err());
        assert_eq!(Command::CameraTimelapse(true).to_json(7)["camera"]["control"], "enable");
        assert_eq!(Command::BlinkLight.to_json(8)["system"]["led_mode"], "flashing");
    }

    #[test]
    fn ams_commands() {
        let v = Command::ChangeFilament { target: 2, temp: 220 }.to_json(4);
        assert_eq!(v["print"]["command"], "ams_change_filament");
        assert_eq!(v["print"]["target"], 2);
        assert_eq!(v["print"]["tar_temp"], 220);
        assert!(Command::ChangeFilament { target: 16, temp: 220 }.validate().is_err());
        assert!(Command::ChangeFilament {
            target: tray::UNLOAD,
            temp: 220
        }
        .validate()
        .is_ok());

        let mut f = TrayFilament {
            ams_id: 0,
            tray_id: 3,
            filament_id: "GFA00".into(),
            material: "PLA".into(),
            color: "#ff8800".into(),
            nozzle_min: 190,
            nozzle_max: 230,
        };
        let cmd = Command::SetTrayFilament(f.clone());
        assert!(cmd.validate().is_ok());
        let v = cmd.to_json(5);
        assert_eq!(v["print"]["tray_color"], "FF8800FF");
        assert_eq!(v["print"]["tray_info_idx"], "GFA00");
        assert_eq!(v["print"]["tray_id"], 3);
        f.color = "red".into();
        assert!(Command::SetTrayFilament(f.clone()).validate().is_err());
        f.color = "FF0000".into();
        f.material = "PLA\"}".into();
        assert!(Command::SetTrayFilament(f.clone()).validate().is_err());
        f.material = "PLA".into();
        f.tray_id = 4;
        assert!(Command::SetTrayFilament(f.clone()).validate().is_err());
        f.ams_id = 255;
        f.tray_id = tray::EXTERNAL;
        assert!(Command::SetTrayFilament(f).validate().is_ok());

        let v = Command::AmsSettings {
            ams_id: 0,
            insert_detect: true,
            power_on_detect: false,
            remain_estimate: true,
        }
        .to_json(6);
        assert_eq!(v["print"]["tray_read_option"], true);
        assert_eq!(v["print"]["startup_read_option"], false);
    }

    #[test]
    fn options_calibration_extrude() {
        let v = Command::PrintOption {
            auto_recovery: Some(true),
            auto_switch_filament: None,
        }
        .to_json(1);
        assert_eq!(v["print"]["auto_recovery"], true);
        assert!(v["print"].get("auto_switch_filament").is_none());
        let c = Command::Calibrate {
            bed_leveling: true,
            vibration: true,
            motor_noise: false,
        };
        assert_eq!(c.to_json(1)["print"]["option"], 6);
        assert!(Command::Calibrate {
            bed_leveling: false,
            vibration: false,
            motor_noise: false
        }
        .validate()
        .is_err());
        assert_eq!(
            Command::Extrude(-5.0).to_json(1)["print"]["param"],
            "M83\nG1 E-5 F300\nM82\n"
        );
        assert!(Command::Extrude(51.0).validate().is_err());
        assert!(Command::Extrude(0.0).validate().is_err());
    }

    #[test]
    fn skip_objects() {
        let c = Command::SkipObjects(vec![101, 205]);
        let v = c.to_json(4);
        assert_eq!(v["print"]["command"], "skip_objects");
        assert_eq!(v["print"]["obj_list"], json!([101, 205]));
        assert_eq!(c.name(), "skip_objects");
        assert!(c.validate().is_ok());
        assert!(Command::SkipObjects(vec![]).validate().is_err());
    }

    #[test]
    fn light() {
        let v = Command::SetLight(Light::Chamber, true).to_json(3);
        assert_eq!(v["system"]["led_node"], "chamber_light");
        assert_eq!(v["system"]["led_mode"], "on");
    }

    #[test]
    fn start_print() {
        let mut o = PrintOptions::new("benchy.gcode.3mf");
        o.plate = 2;
        o.use_ams = true;
        o.ams_mapping = vec![0, 2];
        let v = Command::StartPrint(o).to_json(9);
        let p = &v["print"];
        assert_eq!(p["command"], "project_file");
        assert_eq!(p["param"], "Metadata/plate_2.gcode");
        assert_eq!(p["url"], "file:///sdcard/benchy.gcode.3mf");
        assert_eq!(p["subtask_name"], "benchy");
        assert_eq!(p["ams_mapping"], serde_json::json!([0, 2]));
        assert_eq!(p["use_ams"], true);
    }
}
