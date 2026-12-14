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
}

#[derive(Debug, Clone, PartialEq, thiserror::Error)]
pub enum ValidationError {
    #[error("nozzle temperature {0} °C is above the P1S maximum of {max} °C", max = limits::NOZZLE_MAX_C)]
    NozzleTooHot(u16),
    #[error("bed temperature {0} °C is above the P1S maximum of {max} °C", max = limits::BED_MAX_C)]
    BedTooHot(u16),
    #[error("fan speed {0}% is above 100%")]
    FanOutOfRange(u8),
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
            layer_inspect: true,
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
}

impl Command {
    /// Check values against the P1S's limits.
    pub fn validate(&self) -> Result<(), ValidationError> {
        match self {
            Self::SetNozzleTemp(t) if *t > limits::NOZZLE_MAX_C => {
                Err(ValidationError::NozzleTooHot(*t))
            }
            Self::SetBedTemp(t) if *t > limits::BED_MAX_C => Err(ValidationError::BedTooHot(*t)),
            Self::SetFan(_, p) if *p > 100 => Err(ValidationError::FanOutOfRange(*p)),
            Self::Move {
                x,
                y,
                z,
                feed_mm_min,
            } => {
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
            | Self::Gcode(_) => "gcode_line",
            Self::SetLight(..) => "ledctrl",
            Self::StartPrint(_) => "project_file",
        }
    }

    /// Build the JSON payload. `sequence_id` lets acknowledgements be matched
    /// to requests.
    pub fn to_json(&self, sequence_id: u64) -> Value {
        let seq = sequence_id.to_string();
        let print = |command: &str, param: String| json!({"print": {"sequence_id": seq, "command": command, "param": param}});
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
            Self::Move {
                x,
                y,
                z,
                feed_mm_min,
            } => {
                let mut axes = String::new();
                for (name, d) in [("X", x), ("Y", y), ("Z", z)] {
                    if *d != 0.0 {
                        axes.push_str(&format!(" {name}{}", fmt_mm(*d)));
                    }
                }
                gcode(format!("M211 S\nM211 X1 Y1 Z1\nM1002 push_ref_mode\nG91\nG1{axes} F{feed_mm_min}\nM1002 pop_ref_mode\nM211 R"))
            }
            Self::Gcode(g) => gcode(g.clone()),
            Self::StartPrint(o) => {
                let job = o.job_name.clone().unwrap_or_else(|| file_stem(&o.file));
                let url = o.url.clone().unwrap_or_else(|| {
                    format!("file:///sdcard/{}", o.file.trim_start_matches('/'))
                });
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
        && !path
            .chars()
            .any(|c| c.is_control() || matches!(c, '"' | '\\'))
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
        assert_eq!(
            Command::SetBedTemp(60).to_json(1)["print"]["param"],
            "M140 S60\n"
        );
        assert_eq!(
            Command::SetNozzleTemp(220).to_json(1)["print"]["param"],
            "M104 S220\n"
        );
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
