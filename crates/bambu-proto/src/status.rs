//! Folding status deltas into a typed snapshot.

use serde_json::Value;

use crate::command::SpeedLevel;
use crate::hms::{HmsCode, PrintError};
use crate::json::{boolean, float, int, merge, string, uint};

/// `gcode_state` as reported by the printer.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub enum GcodeState {
    Idle,
    Prepare,
    Slicing,
    Running,
    Pause,
    Finish,
    Failed,
    Unknown(String),
}

impl GcodeState {
    pub fn parse(s: &str) -> Self {
        match s {
            "IDLE" => Self::Idle,
            "PREPARE" => Self::Prepare,
            "SLICING" => Self::Slicing,
            "RUNNING" => Self::Running,
            "PAUSE" => Self::Pause,
            "FINISH" => Self::Finish,
            "FAILED" => Self::Failed,
            other => Self::Unknown(other.to_string()),
        }
    }

    pub fn label(&self) -> &str {
        match self {
            Self::Idle => "Idle",
            Self::Prepare => "Preparing",
            Self::Slicing => "Slicing",
            Self::Running => "Printing",
            Self::Pause => "Paused",
            Self::Finish => "Finished",
            Self::Failed => "Failed",
            Self::Unknown(s) => s,
        }
    }

    /// A job is loaded and can be paused or stopped.
    pub fn is_active(&self) -> bool {
        matches!(self, Self::Prepare | Self::Slicing | Self::Running | Self::Pause)
    }
}

/// `stg_cur`, the detailed stage of the current job.
///
/// Values follow the ones Bambu Studio and Home Assistant's ha-bambulab use.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct PrintStage(pub i64);

impl PrintStage {
    pub fn label(self) -> &'static str {
        match self.0 {
            -1 | 255 => "Idle",
            0 => "Printing",
            1 => "Auto bed leveling",
            2 => "Heatbed preheating",
            3 => "Vibration compensation",
            4 => "Changing filament",
            5 => "Paused by G-code (M400)",
            6 => "Paused: filament ran out",
            7 => "Heating hotend",
            8 => "Calibrating extrusion",
            9 => "Scanning bed surface",
            10 => "Inspecting first layer",
            11 => "Identifying build plate type",
            12 => "Calibrating Micro Lidar",
            13 => "Homing toolhead",
            14 => "Cleaning nozzle tip",
            15 => "Checking extruder temperature",
            16 => "Paused by user",
            17 => "Paused: front cover fell off",
            18 => "Calibrating Micro Lidar",
            19 => "Calibrating extrusion flow",
            20 => "Paused: nozzle temperature malfunction",
            21 => "Paused: heatbed temperature malfunction",
            22 => "Filament unloading",
            23 => "Paused: skipped step",
            24 => "Filament loading",
            25 => "Calibrating motor noise",
            26 => "Paused: AMS lost",
            27 => "Paused: low speed of heatbreak fan",
            28 => "Paused: chamber temperature control error",
            29 => "Cooling chamber",
            30 => "Paused by G-code",
            31 => "Motor noise showoff",
            32 => "Paused: nozzle filament covered",
            33 => "Paused: cutter error",
            34 => "Paused: first layer error",
            35 => "Paused: nozzle clog",
            _ => "Unknown stage",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Default)]
pub struct AmsTray {
    /// Slot index inside its AMS unit (0–3), or 254 for the external spool.
    pub id: u32,
    pub material: Option<String>,
    /// Filament name, e.g. "PLA Basic".
    pub name: Option<String>,
    /// `RRGGBBAA` hex.
    pub color: Option<String>,
    /// Percent left, when the AMS can tell (Bambu spools with RFID).
    pub remaining_percent: Option<u8>,
    pub nozzle_temp_min: Option<u16>,
    pub nozzle_temp_max: Option<u16>,
    /// Bambu's filament preset id, e.g. "GFA00".
    pub filament_id: Option<String>,
}

/// AMS settings as the printer reports them.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct AmsSettings {
    pub insert_detect: Option<bool>,
    pub power_on_detect: Option<bool>,
    pub remain_estimate: Option<bool>,
}

impl AmsTray {
    pub fn is_loaded(&self) -> bool {
        self.material.as_deref().is_some_and(|m| !m.is_empty())
    }
}

#[derive(Debug, Clone, PartialEq, Default)]
pub struct AmsUnit {
    pub id: u32,
    /// Humidity level 1 (wet) to 5 (dry), as the AMS reports it.
    pub humidity_level: Option<u8>,
    pub temperature: Option<f32>,
    pub trays: Vec<AmsTray>,
}

/// The printer's camera checks. `None`: the printer hasn't said.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct XcamStatus {
    pub spaghetti: Option<bool>,
    pub print_monitor: Option<bool>,
    pub buildplate_marker: Option<bool>,
    pub pause_print: Option<bool>,
    pub sensitivity: Option<crate::Sensitivity>,
}

/// A typed, lenient view over the merged status.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct PrinterStatus {
    pub state: Option<GcodeState>,
    pub stage: Option<PrintStage>,
    pub percent: Option<u8>,
    pub remaining_minutes: Option<u32>,
    pub layer: Option<u32>,
    pub total_layers: Option<u32>,
    pub job_name: Option<String>,
    pub gcode_file: Option<String>,

    pub nozzle_temp: Option<f32>,
    pub nozzle_target: Option<f32>,
    pub bed_temp: Option<f32>,
    pub bed_target: Option<f32>,
    pub chamber_temp: Option<f32>,

    pub speed_level: Option<SpeedLevel>,
    pub speed_percent: Option<u32>,
    pub part_fan_percent: Option<u8>,
    pub aux_fan_percent: Option<u8>,
    pub chamber_fan_percent: Option<u8>,
    pub heatbreak_fan_percent: Option<u8>,

    pub chamber_light: Option<bool>,
    pub timelapse: Option<bool>,
    pub sd_card: Option<bool>,
    pub wifi_signal: Option<String>,
    pub nozzle_diameter: Option<String>,
    pub nozzle_type: Option<String>,
    /// The camera's own recording (`ipcam.ipcam_record`).
    pub camera_recording: Option<bool>,
    /// The printer's camera checks, as it last reported them.
    pub xcam: XcamStatus,

    /// A firmware update running on the printer, with its percentage when
    /// it gives one (`upgrade_state`). `None` when no update is running.
    pub firmware_update: Option<Option<u8>>,

    pub print_error: Option<PrintError>,
    pub hms: Vec<HmsCode>,
    /// Parts of the running job that were skipped (`s_obj`).
    pub skipped_objects: Vec<u64>,

    pub ams: Vec<AmsUnit>,
    /// Tray currently feeding the toolhead: AMS index × 4 + slot, 254 for the
    /// external spool, `None` when nothing is loaded.
    pub active_tray: Option<u32>,
    pub external_spool: Option<AmsTray>,
    pub ams_settings: AmsSettings,
}

/// `upgrade_state.status` reads `IDLE` when nothing runs; while an update
/// downloads and flashes it reads `UPGRADING` (or a step's name such as
/// `DOWNLOADING` or `FLASHING`), and the result once it ends.
fn firmware_update(u: &Value) -> Option<Option<u8>> {
    let status = string(u, "status")?.to_ascii_uppercase();
    let running = [
        "UPGRADING",
        "DOWNLOADING",
        "FLASHING",
        "UPGRADE_DOWNLOADING",
        "UPGRADE_FLASHING",
    ]
    .iter()
    .any(|s| status == *s);
    if !running {
        return None;
    }
    let progress = string(u, "progress")
        .and_then(|p| p.trim().parse::<f32>().ok())
        .or_else(|| float(u, "progress"))
        .filter(|p| p.is_finite())
        .map(|p| p.clamp(0.0, 100.0) as u8);
    Some(progress)
}

impl PrinterStatus {
    pub fn from_value(v: &Value) -> Self {
        Self {
            state: string(v, "gcode_state")
                .filter(|s| !s.is_empty())
                .map(|s| GcodeState::parse(&s)),
            stage: int(v, "stg_cur").map(PrintStage),
            percent: uint(v, "mc_percent").map(|p| p.min(100) as u8),
            remaining_minutes: uint(v, "mc_remaining_time"),
            layer: uint(v, "layer_num"),
            total_layers: uint(v, "total_layer_num"),
            job_name: string(v, "subtask_name").filter(|s| !s.is_empty()),
            gcode_file: string(v, "gcode_file").filter(|s| !s.is_empty()),

            nozzle_temp: float(v, "nozzle_temper"),
            nozzle_target: float(v, "nozzle_target_temper"),
            bed_temp: float(v, "bed_temper"),
            bed_target: float(v, "bed_target_temper"),
            chamber_temp: float(v, "chamber_temper"),

            speed_level: int(v, "spd_lvl").and_then(SpeedLevel::from_level),
            speed_percent: uint(v, "spd_mag"),
            part_fan_percent: fan(v, "cooling_fan_speed"),
            aux_fan_percent: fan(v, "big_fan1_speed"),
            chamber_fan_percent: fan(v, "big_fan2_speed"),
            heatbreak_fan_percent: fan(v, "heatbreak_fan_speed"),

            chamber_light: v
                .get("lights_report")
                .and_then(Value::as_array)
                .and_then(|ls| {
                    ls.iter()
                        .find(|l| l.get("node").and_then(Value::as_str) == Some("chamber_light"))
                })
                .and_then(|l| boolean(l, "mode")),
            timelapse: v.get("ipcam").and_then(|c| boolean(c, "timelapse")),
            sd_card: boolean(v, "sdcard"),
            wifi_signal: string(v, "wifi_signal"),
            nozzle_diameter: string(v, "nozzle_diameter"),
            nozzle_type: string(v, "nozzle_type"),
            camera_recording: v.get("ipcam").and_then(|c| boolean(c, "ipcam_record")),
            xcam: v
                .get("xcam")
                .map(|x| XcamStatus {
                    spaghetti: boolean(x, "spaghetti_detector"),
                    print_monitor: boolean(x, "printing_monitor"),
                    buildplate_marker: boolean(x, "buildplate_marker_detector"),
                    pause_print: boolean(x, "print_halt"),
                    sensitivity: string(x, "halt_print_sensitivity").and_then(|s| crate::Sensitivity::parse(&s)),
                })
                .unwrap_or_default(),

            firmware_update: v.get("upgrade_state").and_then(firmware_update),
            print_error: uint(v, "print_error").filter(|&e| e != 0).map(PrintError),
            hms: v
                .get("hms")
                .and_then(Value::as_array)
                .map(|a| a.iter().filter_map(HmsCode::from_value).collect())
                .unwrap_or_default(),
            skipped_objects: v
                .get("s_obj")
                .and_then(|a| a.as_array())
                .map(|a| a.iter().filter_map(|x| x.as_u64()).take(4096).collect())
                .unwrap_or_default(),

            ams: v
                .get("ams")
                .and_then(|a| a.get("ams"))
                .and_then(Value::as_array)
                .map(|units| units.iter().filter_map(parse_unit).collect())
                .unwrap_or_default(),
            active_tray: v.get("ams").and_then(|a| uint(a, "tray_now")).filter(|&t| t != 255),
            external_spool: v.get("vt_tray").and_then(parse_tray),
            ams_settings: v
                .get("ams")
                .map(|a| AmsSettings {
                    insert_detect: boolean(a, "insert_flag"),
                    power_on_detect: boolean(a, "power_on_flag"),
                    remain_estimate: boolean(a, "calibrate_remain_flag"),
                })
                .unwrap_or_default(),
        }
    }

    /// Percent of layers done, when the printer reports layers but not percent.
    pub fn progress(&self) -> Option<f32> {
        if let Some(p) = self.percent {
            return Some(f32::from(p) / 100.0);
        }
        match (self.layer, self.total_layers) {
            (Some(l), Some(t)) if t > 0 => Some((l as f32 / t as f32).min(1.0)),
            _ => None,
        }
    }

    /// All loaded trays, AMS first, with their global index for `ams_mapping`.
    pub fn loaded_trays(&self) -> Vec<(u32, &AmsTray)> {
        let mut out: Vec<(u32, &AmsTray)> = self
            .ams
            .iter()
            .flat_map(|u| {
                u.trays
                    .iter()
                    .map(move |t| (u.id.saturating_mul(4).saturating_add(t.id), t))
            })
            .filter(|(_, t)| t.is_loaded())
            .collect();
        if let Some(ext) = self.external_spool.as_ref().filter(|t| t.is_loaded()) {
            out.push((254, ext));
        }
        out
    }
}

/// Fan speeds arrive as 0–15 steps; the apps show them in tens of percent.
fn fan(v: &Value, key: &str) -> Option<u8> {
    let step = uint(v, key)?.min(15);
    Some((((step as f32 / 15.0) * 10.0).round() * 10.0) as u8)
}

fn parse_unit(v: &Value) -> Option<AmsUnit> {
    Some(AmsUnit {
        id: uint(v, "id")?,
        humidity_level: uint(v, "humidity").map(|h| h.min(5) as u8),
        temperature: float(v, "temp"),
        trays: v
            .get("tray")
            .and_then(Value::as_array)
            .map(|t| t.iter().filter_map(parse_tray).collect())
            .unwrap_or_default(),
    })
}

fn parse_tray(v: &Value) -> Option<AmsTray> {
    Some(AmsTray {
        id: uint(v, "id")?,
        material: string(v, "tray_type").filter(|s| !s.is_empty()),
        name: string(v, "tray_sub_brands").filter(|s| !s.is_empty()),
        color: string(v, "tray_color").filter(|s| !s.is_empty()),
        remaining_percent: int(v, "remain")
            .and_then(|r| u8::try_from(r).ok())
            .filter(|r| *r <= 100),
        nozzle_temp_min: uint(v, "nozzle_temp_min").and_then(|t| u16::try_from(t).ok()),
        nozzle_temp_max: uint(v, "nozzle_temp_max").and_then(|t| u16::try_from(t).ok()),
        filament_id: string(v, "tray_info_idx").filter(|s| !s.is_empty()),
    })
}

/// Holds the merged status of one printer.
#[derive(Debug, Clone, Default)]
pub struct StatusStore {
    raw: Value,
    replace_next: bool,
    updates: u64,
}

impl StatusStore {
    pub fn new() -> Self {
        Self {
            raw: Value::Object(Default::default()),
            replace_next: false,
            updates: 0,
        }
    }

    /// Call after sending `pushall`: the next `push_status` is a full
    /// snapshot and replaces stale fields instead of merging into them.
    pub fn expect_snapshot(&mut self) {
        self.replace_next = true;
    }

    /// Fold one `push_status` body into the store.
    pub fn apply(&mut self, body: &Value) {
        if self.replace_next || !self.raw.is_object() {
            self.raw = body.clone();
            self.replace_next = false;
        } else {
            merge(&mut self.raw, body);
        }
        self.updates += 1;
    }

    /// The merged JSON, for logging or a "raw data" screen.
    pub fn raw(&self) -> &Value {
        &self.raw
    }

    /// How many status messages have been applied.
    pub fn update_count(&self) -> u64 {
        self.updates
    }

    pub fn status(&self) -> PrinterStatus {
        PrinterStatus::from_value(&self.raw)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn snapshot() -> Value {
        json!({
            "command": "push_status",
            "msg": 0,
            "gcode_state": "RUNNING",
            "stg_cur": 0,
            "mc_percent": 42,
            "mc_remaining_time": 73,
            "layer_num": 50,
            "total_layer_num": 120,
            "subtask_name": "benchy",
            "nozzle_temper": 219.8,
            "nozzle_target_temper": 220,
            "bed_temper": 54.9,
            "bed_target_temper": 55,
            "chamber_temper": 31,
            "spd_lvl": 2,
            "spd_mag": 100,
            "cooling_fan_speed": "15",
            "big_fan1_speed": "0",
            "big_fan2_speed": "7",
            "heatbreak_fan_speed": "15",
            "lights_report": [{"node": "chamber_light", "mode": "on"}],
            "ipcam": {"timelapse": "disable"},
            "sdcard": true,
            "wifi_signal": "-47dBm",
            "nozzle_diameter": "0.4",
            "print_error": 0,
            "hms": [{"attr": 0x0700_0100, "code": 0x0002_0001}],
            "ams": {
                "tray_now": "1",
                "ams": [{"id": "0", "humidity": "4", "temp": "24.1", "tray": [
                    {"id": "0", "tray_type": "PLA", "tray_sub_brands": "PLA Basic", "tray_color": "FFFFFFFF", "remain": 80},
                    {"id": "1", "tray_type": "PETG", "tray_color": "000000FF", "remain": -1},
                    {"id": "2"},
                    {"id": "3", "tray_type": ""}
                ]}]
            },
            "vt_tray": {"id": "254", "tray_type": "TPU", "tray_color": "FF0000FF"}
        })
    }

    #[test]
    fn typed_view_of_snapshot() {
        let mut store = StatusStore::new();
        store.apply(&snapshot());
        let s = store.status();
        assert_eq!(s.state, Some(GcodeState::Running));
        assert_eq!(s.stage.map(|p| p.label()), Some("Printing"));
        assert_eq!(s.percent, Some(42));
        assert_eq!(s.remaining_minutes, Some(73));
        assert_eq!(s.layer, Some(50));
        assert_eq!(s.job_name.as_deref(), Some("benchy"));
        assert_eq!(s.bed_target, Some(55.0));
        assert_eq!(s.speed_level, Some(SpeedLevel::Standard));
        assert_eq!(s.part_fan_percent, Some(100));
        assert_eq!(s.aux_fan_percent, Some(0));
        assert_eq!(s.chamber_fan_percent, Some(50));
        assert_eq!(s.chamber_light, Some(true));
        assert_eq!(s.timelapse, Some(false));
        assert_eq!(s.print_error, None);
        assert_eq!(s.hms.len(), 1);
        assert_eq!(s.ams[0].humidity_level, Some(4));
        assert_eq!(s.ams[0].trays[0].remaining_percent, Some(80));
        assert_eq!(s.ams[0].trays[1].remaining_percent, None);
        assert_eq!(s.active_tray, Some(1));
        let loaded: Vec<u32> = s.loaded_trays().iter().map(|(i, _)| *i).collect();
        assert_eq!(loaded, vec![0, 1, 254]);
    }

    #[test]
    fn firmware_update_shows_only_while_running() {
        let st = |u: serde_json::Value| PrinterStatus::from_value(&json!({"upgrade_state": u})).firmware_update;
        assert_eq!(st(json!({"status": "IDLE", "progress": ""})), None);
        assert_eq!(st(json!({"status": "UPGRADING", "progress": "40"})), Some(Some(40)));
        assert_eq!(st(json!({"status": "UPGRADING", "progress": ""})), Some(None));
        assert_eq!(st(json!({"status": "UPGRADE_SUCCESS", "progress": "100"})), None);
        assert_eq!(st(json!({"status": "FLASHING", "progress": 250})), Some(Some(100)));
        assert_eq!(PrinterStatus::from_value(&json!({})).firmware_update, None);
    }

    #[test]
    fn deltas_merge_and_snapshot_replaces() {
        let mut store = StatusStore::new();
        store.apply(&snapshot());
        store.apply(&json!({"command": "push_status", "msg": 1, "mc_percent": 43, "gcode_state": "PAUSE"}));
        let s = store.status();
        assert_eq!(s.percent, Some(43));
        assert_eq!(s.state, Some(GcodeState::Pause));
        assert_eq!(
            s.job_name.as_deref(),
            Some("benchy"),
            "unchanged fields survive a delta"
        );

        store.expect_snapshot();
        store.apply(&json!({"command": "push_status", "gcode_state": "IDLE"}));
        let s = store.status();
        assert_eq!(s.state, Some(GcodeState::Idle));
        assert_eq!(s.job_name, None, "a snapshot clears stale fields");
        assert_eq!(store.update_count(), 3);
    }

    #[test]
    fn empty_and_garbage_fields_are_none() {
        let s = PrinterStatus::from_value(&json!({
            "gcode_state": "", "mc_percent": "abc", "ams": {"tray_now": "255"}, "print_error": 50348044
        }));
        assert_eq!(s.state, None);
        assert_eq!(s.percent, None);
        assert_eq!(s.active_tray, None);
        assert!(s.print_error.unwrap().is_cancellation());
        assert_eq!(s.progress(), None);
    }

    #[test]
    fn progress_falls_back_to_layers() {
        let s = PrinterStatus {
            layer: Some(30),
            total_layers: Some(120),
            ..Default::default()
        };
        assert_eq!(s.progress(), Some(0.25));
    }
}
