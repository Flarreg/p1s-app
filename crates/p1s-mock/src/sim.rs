//! The simulated printer's state machine.

use std::collections::BTreeMap;
use std::sync::Arc;

use serde_json::{json, Value};

use crate::Shared;

const AMBIENT: f32 = 25.0;
const CANCELLED: u32 = 0x0300_400C;

/// Stages the P1S reports (`stg_cur`). Same numbers as `bambu_proto`'s labels.
mod stage {
    pub const IDLE: i64 = -1;
    pub const PRINTING: i64 = 0;
    pub const BED_LEVELING: i64 = 1;
    pub const HEATBED_PREHEATING: i64 = 2;
    pub const FILAMENT_RUNOUT: i64 = 6;
    pub const HEATING_HOTEND: i64 = 7;
    pub const HOMING: i64 = 13;
    pub const CLEANING_NOZZLE: i64 = 14;
    pub const PAUSED_BY_USER: i64 = 16;
    pub const NOZZLE_TEMP_FAULT: i64 = 20;
    pub const HEATBREAK_FAN_SLOW: i64 = 27;
}

/// One AMS slot.
#[derive(Debug, Clone, PartialEq)]
pub struct SimTray {
    pub material: String,
    pub name: String,
    /// `RRGGBBAA`.
    pub color: String,
    /// Percent left; `None` for a spool the AMS can't measure.
    pub remain: Option<f32>,
    pub nozzle_min: u32,
    pub nozzle_max: u32,
    /// Bambu filament preset id (`tray_info_idx`), e.g. `GFA00`.
    pub filament_id: String,
}

impl SimTray {
    fn new(material: &str, name: &str, color: &str, remain: Option<f32>, nozzle: (u32, u32)) -> Self {
        Self {
            material: material.into(),
            name: name.into(),
            color: color.into(),
            remain,
            nozzle_min: nozzle.0,
            nozzle_max: nozzle.1,
            filament_id: preset_for(material, name).0.into(),
        }
    }
}

/// Bambu preset id and name for a material, as the AMS reports them.
fn preset_for(material: &str, name: &str) -> (&'static str, &'static str) {
    const PRESETS: [(&str, &str, &str); 10] = [
        ("GFA00", "PLA", "PLA Basic"),
        ("GFA01", "PLA", "PLA Matte"),
        ("GFG02", "PETG", "PETG HF"),
        ("GFL99", "PLA", "Generic PLA"),
        ("GFG99", "PETG", "Generic PETG"),
        ("GFB99", "ABS", "Generic ABS"),
        ("GFB98", "ASA", "Generic ASA"),
        ("GFU99", "TPU", "Generic TPU"),
        ("GFC99", "PC", "Generic PC"),
        ("GFN99", "PA", "Generic PA"),
    ];
    PRESETS
        .iter()
        .find(|p| p.2 == name)
        .or_else(|| PRESETS.iter().find(|p| p.1 == material && p.2.starts_with("Generic")))
        .map_or(("GFL99", "Generic PLA"), |p| (p.0, p.2))
}

fn preset_name(id: &str) -> Option<&'static str> {
    [
        "GFA00", "GFA01", "GFG02", "GFL99", "GFG99", "GFB99", "GFB98", "GFU99", "GFC99", "GFN99",
    ]
    .iter()
    .position(|p| *p == id)
    .map(|i| {
        [
            "PLA Basic",
            "PLA Matte",
            "PETG HF",
            "Generic PLA",
            "Generic PETG",
            "Generic ABS",
            "Generic ASA",
            "Generic TPU",
            "Generic PC",
            "Generic PA",
        ][i]
    })
}

/// A failure the demo camera shows while the job goes on, as a real
/// printer would: it can't see its own print.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum VisualFailure {
    /// The part stopped sticking and filament piles up in loose strands.
    /// `since` is the job progress in percent when it started.
    Spaghetti { since: f64 },
    /// The part broke loose and was pushed across the plate.
    PartLoose { since: f64 },
}

/// Faults the demo printer can be asked to show.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Fault {
    /// The active AMS slot runs dry: the print pauses until it's resumed,
    /// which counts as a new spool loaded.
    FilamentRunout,
    /// The hotend can't hold its temperature: pause.
    NozzleTemperature,
    /// The heatbreak fan spins too slowly: pause.
    HeatbreakFan,
    /// The print turns to spaghetti. Nothing pauses: only the camera shows it.
    Spaghetti,
    /// The part breaks loose and moves. Only the camera shows it.
    PartLoose,
}

/// What a demo-only action needs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DemoRefusal {
    NoJob,
}

impl std::fmt::Display for DemoRefusal {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::NoJob => f.write_str("start a print first"),
        }
    }
}

#[derive(Debug, Clone)]
pub struct SimState {
    pub gcode_state: String,
    pub stage: i64,
    pub percent: u32,
    pub total_layers: u32,
    pub job: String,
    pub file: String,
    pub nozzle: f32,
    pub nozzle_target: f32,
    pub bed: f32,
    pub bed_target: f32,
    pub chamber: f32,
    pub speed_level: u32,
    /// Part, aux, chamber fan in 0–15 steps.
    pub fans: [u32; 3],
    pub chamber_light: bool,
    pub print_error: u32,
    pub hms: Vec<(u32, u32)>,
    /// Off: like a printer with Developer Mode off (or on but not yet
    /// restarted). Status still flows, but commands are acknowledged and
    /// ignored, and HMS 0500_0500_0001_0007 ("MQTT command verification
    /// failed") appears, as other LAN apps saw on current firmware.
    pub developer_mode: bool,
    /// Parts of the running job skipped with `skip_objects`.
    pub skipped: Vec<u64>,
    /// Files on the simulated SD card.
    pub files: BTreeMap<String, Vec<u8>>,
    /// Every command received, for tests.
    pub received: Vec<Value>,
    /// AMS slots; `None` is an empty slot.
    pub trays: Vec<Option<SimTray>>,
    /// Slot feeding the nozzle while printing.
    pub tray_now: Option<u32>,
    /// Slot loaded between jobs (`ams_change_filament`); 254 is the external spool.
    pub loaded: Option<u32>,
    /// The external spool's filament, set with `ams_filament_setting`.
    pub external: Option<SimTray>,
    /// AMS options: read the RFID when a spool goes in, read all at power on,
    /// estimate what's left.
    pub ams_flags: [bool; 3],
    /// Print options: recover from step loss, switch to a matching spool when one runs out.
    pub auto_recovery: bool,
    pub auto_switch_filament: bool,
    /// The toolhead's position and whether the axes were homed. The demo
    /// puts the toolhead at the bed centre, 10 mm up, after `G28`; a real
    /// P1S doesn't report its position at all.
    pub homed: bool,
    pub pos: [f32; 3],
    /// `G91` relative moves on; `M1002 push_ref_mode` saves it.
    relative: bool,
    saved_relative: Vec<bool>,
    /// Moves cut short at the edge of travel (soft limits), for tests.
    pub clamped_moves: u32,
    pub nozzle_diameter: f32,
    pub nozzle_type: String,
    pub camera_recording: bool,
    pub camera_timelapse: bool,
    /// Spaghetti check on, pause on trigger, sensitivity.
    pub xcam_spaghetti: bool,
    pub xcam_pause: bool,
    pub xcam_sensitivity: String,
    /// Times the chamber light was asked to flash.
    pub light_flashes: u32,
    /// Conditions the demo can be put in to try the app's alerts, with no
    /// print running: SD card out, AMS humidity (1 wet to 5 dry), hotend
    /// fan stopped while the nozzle is hot, a fatal printer error.
    pub sd_card: bool,
    pub ams_humidity: u8,
    pub hotend_fan_stopped: bool,
    pub fatal_error: bool,
    /// What the demo camera shows going wrong.
    pub visual: Option<VisualFailure>,
    /// Timelapse frames of the running demo job, one per percent.
    timelapse: Vec<Vec<u8>>,

    // Realistic behaviour for the demo printer. Off in tests, which want
    // jobs to finish in a few ticks.
    pub demo: bool,
    /// Simulated seconds per real second (1 = real time).
    pub pace: f64,
    /// Exact progress in percent; `percent` is this rounded down.
    pub progress: f64,
    /// Seconds the job takes at 100% speed.
    pub job_seconds: f64,
    /// Preparation steps left: stage and seconds (`None`: until the heaters
    /// reach their targets).
    prepare: Vec<(i64, Option<f64>)>,
}

impl SimState {
    pub fn new() -> Self {
        Self {
            gcode_state: "IDLE".into(),
            stage: -1,
            percent: 0,
            total_layers: 0,
            job: String::new(),
            file: String::new(),
            nozzle: AMBIENT,
            nozzle_target: 0.0,
            bed: AMBIENT,
            bed_target: 0.0,
            chamber: AMBIENT,
            speed_level: 2,
            fans: [0, 0, 0],
            chamber_light: true,
            print_error: 0,
            hms: Vec::new(),
            developer_mode: true,
            skipped: Vec::new(),
            files: BTreeMap::new(),
            received: Vec::new(),
            trays: vec![
                Some(SimTray::new("PLA", "PLA Basic", "FFFFFFFF", Some(85.0), (190, 240))),
                Some(SimTray::new("PLA", "PLA Matte", "000000FF", Some(40.0), (190, 240))),
                Some(SimTray::new("PETG", "PETG HF", "F95D73FF", None, (220, 270))),
                None,
            ],
            tray_now: None,
            loaded: None,
            external: None,
            ams_flags: [true, false, true],
            auto_recovery: true,
            auto_switch_filament: false,
            homed: false,
            pos: [0.0, 0.0, 0.0],
            relative: false,
            saved_relative: Vec::new(),
            clamped_moves: 0,
            nozzle_diameter: 0.4,
            nozzle_type: "stainless_steel".into(),
            camera_recording: true,
            camera_timelapse: false,
            xcam_spaghetti: true,
            xcam_pause: true,
            xcam_sensitivity: "medium".into(),
            light_flashes: 0,
            sd_card: true,
            ams_humidity: 4,
            hotend_fan_stopped: false,
            fatal_error: false,
            visual: None,
            timelapse: Vec::new(),
            demo: false,
            pace: 1.0,
            progress: 0.0,
            job_seconds: 1800.0,
            prepare: Vec::new(),
        }
    }

    /// The demo printer: real-looking preparation, heating rates, filament
    /// use and timing. `pace` speeds it up.
    pub fn demo(pace: f64) -> Self {
        Self {
            demo: true,
            pace,
            ..Self::new()
        }
    }

    fn is_active(&self) -> bool {
        matches!(self.gcode_state.as_str(), "PREPARE" | "RUNNING" | "PAUSE")
    }

    fn remaining_minutes(&self) -> u32 {
        if !self.is_active() {
            return 0;
        }
        if !self.demo {
            return (100 - self.percent.min(100)) * 2;
        }
        // What the user will actually wait at the current pace and speed.
        let left = (100.0 - self.progress).max(0.0) / 100.0 * self.job_seconds;
        let rate = self.pace * self.speed_factor();
        ((left / rate) / 60.0).ceil() as u32
    }

    fn speed_magnitude(&self) -> u32 {
        [50, 100, 124, 166][(self.speed_level.clamp(1, 4) - 1) as usize]
    }

    fn speed_factor(&self) -> f64 {
        f64::from(self.speed_magnitude()) / 100.0
    }

    fn layer(&self) -> u32 {
        if !self.demo {
            return self.percent * self.total_layers / 100;
        }
        if self.gcode_state == "PREPARE" || self.total_layers == 0 {
            return 0;
        }
        ((self.progress / 100.0 * f64::from(self.total_layers)).ceil() as u32).clamp(1, self.total_layers)
    }

    fn ams_json(&self) -> Value {
        let mut exist = 0u32;
        let trays: Vec<Value> = self
            .trays
            .iter()
            .enumerate()
            .map(|(i, t)| match t {
                Some(t) => {
                    exist |= 1 << i;
                    json!({
                        "id": i.to_string(),
                        "tray_type": t.material,
                        "tray_sub_brands": t.name,
                        "tray_color": t.color,
                        "remain": t.remain.map_or(-1, |r| r.round() as i64),
                        "nozzle_temp_min": t.nozzle_min.to_string(),
                        "nozzle_temp_max": t.nozzle_max.to_string(),
                        "tray_info_idx": t.filament_id,
                    })
                }
                None => json!({"id": i.to_string()}),
            })
            .collect();
        let tray_now = match (self.tray_now, self.loaded) {
            (Some(t), _) if self.is_active() => t.to_string(),
            (_, Some(t)) if !self.is_active() => t.to_string(),
            _ => "255".into(),
        };
        json!({
            "insert_flag": self.ams_flags[0],
            "power_on_flag": self.ams_flags[1],
            "calibrate_remain_flag": self.ams_flags[2],
            "ams_exist_bits": "1",
            "tray_exist_bits": format!("{exist:x}"),
            "tray_now": tray_now,
            "ams": [{"id": "0", "humidity": self.ams_humidity.clamp(1, 5).to_string(), "temp": "24.3", "tray": trays}]
        })
    }

    /// The fields that change while printing.
    fn delta(&self) -> Value {
        let speed_mag = self.speed_magnitude();
        let mut v = json!({
            "command": "push_status",
            "msg": 1,
            "gcode_state": self.gcode_state,
            "stg_cur": self.stage,
            "mc_percent": self.percent,
            "mc_remaining_time": self.remaining_minutes(),
            "layer_num": self.layer(),
            "total_layer_num": self.total_layers,
            "nozzle_temper": round1(self.nozzle),
            "nozzle_target_temper": self.nozzle_target,
            "bed_temper": round1(self.bed),
            "bed_target_temper": self.bed_target,
            "chamber_temper": round1(self.chamber),
            "spd_lvl": self.speed_level,
            "spd_mag": speed_mag,
            "cooling_fan_speed": self.fans[0].to_string(),
            "big_fan1_speed": self.fans[1].to_string(),
            "big_fan2_speed": self.fans[2].to_string(),
            "heatbreak_fan_speed": if self.nozzle > 50.0 && !self.hotend_fan_stopped { "15" } else { "0" },
            "sdcard": self.sd_card,
            "subtask_name": self.job,
            "gcode_file": self.file,
            "print_error": self.print_error,
            "lights_report": [{"node": "chamber_light", "mode": if self.chamber_light { "on" } else { "off" }}],
            "hms": self
                .hms
                .iter()
                .copied()
                .chain(self.fatal_error.then_some(DEMO_FATAL_HMS))
                .map(|(a, c)| json!({"attr": a, "code": c}))
                .collect::<Vec<_>>(),
            "s_obj": self.skipped,
        });
        // The demo's AMS changes while printing (active slot, filament left),
        // so its state goes out with every update.
        if self.demo {
            v["ams"] = self.ams_json();
        }
        v
    }

    fn ipcam_json(&self) -> Value {
        let on = |b: bool| if b { "enable" } else { "disable" };
        json!({"ipcam_record": on(self.camera_recording), "timelapse": on(self.camera_timelapse), "resolution": "720p"})
    }

    fn xcam_json(&self) -> Value {
        json!({
            "spaghetti_detector": self.xcam_spaghetti,
            "printing_monitor": self.xcam_spaghetti,
            "print_halt": self.xcam_pause,
            "halt_print_sensitivity": self.xcam_sensitivity,
            "buildplate_marker_detector": false,
        })
    }

    fn external_json(&self) -> Value {
        match &self.external {
            Some(t) => json!({
                "id": "254",
                "tray_type": t.material,
                "tray_sub_brands": t.name,
                "tray_color": t.color,
                "tray_info_idx": t.filament_id,
                "nozzle_temp_min": t.nozzle_min.to_string(),
                "nozzle_temp_max": t.nozzle_max.to_string(),
                "remain": -1,
            }),
            None => json!({"id": "254", "tray_type": "", "tray_color": "00000000"}),
        }
    }

    /// A full snapshot, as sent after `pushall`.
    pub fn snapshot(&self) -> Value {
        let mut v = self.delta();
        let extra = json!({
            "msg": 0,
            "sequence_id": "0",
            "wifi_signal": "-48dBm",
            "nozzle_diameter": format!("{:.1}", self.nozzle_diameter),
            "nozzle_type": self.nozzle_type,
            "ipcam": self.ipcam_json(),
            "xcam": self.xcam_json(),
            "ams": self.ams_json(),
            "vt_tray": self.external_json()
        });
        if let (Value::Object(m), Value::Object(e)) = (&mut v, extra) {
            m.extend(e);
        }
        v
    }

    fn step(&mut self, progress: u32, dt: f64) {
        if self.demo {
            self.demo_step(dt);
            return;
        }
        approach(
            &mut self.nozzle,
            if self.nozzle_target > 0.0 {
                self.nozzle_target
            } else {
                AMBIENT
            },
        );
        approach(
            &mut self.bed,
            if self.bed_target > 0.0 {
                self.bed_target
            } else {
                AMBIENT
            },
        );
        approach(&mut self.chamber, if self.bed > 40.0 { 35.0 } else { AMBIENT });
        match self.gcode_state.as_str() {
            "PREPARE" => {
                if self.nozzle >= self.nozzle_target - 5.0 && self.bed >= self.bed_target - 3.0 {
                    self.gcode_state = "RUNNING".into();
                    self.stage = 0;
                }
            }
            "RUNNING" => {
                self.percent = (self.percent + progress).min(100);
                if self.percent >= 100 {
                    self.finish();
                }
            }
            _ => {}
        }
    }

    fn finish(&mut self) {
        self.save_timelapse();
        self.gcode_state = "FINISH".into();
        self.stage = stage::IDLE;
        self.percent = 100;
        self.progress = 100.0;
        self.nozzle_target = 0.0;
        self.bed_target = 0.0;
        self.fans = [0, 0, 0];
    }

    /// `dt` real seconds of the demo printer.
    fn demo_step(&mut self, dt: f64) {
        let sim_dt = (dt * self.pace) as f32;
        // Heating and cooling rates close to a P1S: the bed is slow both ways,
        // the hotend heats in well under a minute.
        let nozzle_goal = if self.nozzle_target > 0.0 {
            self.nozzle_target
        } else {
            AMBIENT
        };
        let bed_goal = if self.bed_target > 0.0 {
            self.bed_target
        } else {
            AMBIENT
        };
        ramp(&mut self.nozzle, nozzle_goal, 5.0 * sim_dt, 2.5 * sim_dt);
        ramp(&mut self.bed, bed_goal, 0.6 * sim_dt, 0.15 * sim_dt);
        let chamber_goal = if self.bed > 40.0 {
            AMBIENT + (self.bed - AMBIENT) * 0.3
        } else {
            AMBIENT
        };
        ramp(&mut self.chamber, chamber_goal, 0.05 * sim_dt, 0.03 * sim_dt);

        match self.gcode_state.as_str() {
            "PREPARE" => self.demo_prepare(f64::from(sim_dt)),
            "RUNNING" => {
                let before = self.progress;
                let rate = 100.0 / self.job_seconds.max(1.0) * self.speed_factor();
                self.progress = (self.progress + rate * f64::from(sim_dt)).min(100.0);
                self.percent = self.progress.floor() as u32;
                if self.percent as usize >= self.timelapse.len() && self.timelapse.len() < 101 {
                    let n = self.timelapse.len() as u32;
                    self.timelapse.push(crate::frame::render(self, 10_000 + n));
                }
                self.use_filament(self.progress - before);
                if self.progress >= 100.0 {
                    self.finish();
                }
            }
            _ => {}
        }
    }

    fn demo_prepare(&mut self, sim_dt: f64) {
        let Some((current, left)) = self.prepare.first_mut() else {
            self.gcode_state = "RUNNING".into();
            self.stage = stage::PRINTING;
            self.fans = [15, 0, 7];
            return;
        };
        self.stage = *current;
        let done = match left {
            Some(secs) => {
                *secs -= sim_dt;
                *secs <= 0.0
            }
            None => match *current {
                stage::HEATBED_PREHEATING => self.bed >= self.bed_target - 1.0,
                _ => self.nozzle >= self.nozzle_target - 2.0,
            },
        };
        if done {
            self.prepare.remove(0);
            if let Some((next, _)) = self.prepare.first() {
                self.stage = *next;
            }
        }
    }

    /// A job uses about a tenth of a spool; the active slot runs out at zero.
    fn use_filament(&mut self, percent_of_job: f64) {
        let Some(slot) = self.tray_now else { return };
        let Some(Some(tray)) = self.trays.get_mut(slot as usize) else {
            return;
        };
        let Some(remain) = tray.remain.as_mut() else { return };
        *remain = (*remain - (percent_of_job * 0.1) as f32).max(0.0);
        if *remain <= 0.0 {
            self.pause_for(stage::FILAMENT_RUNOUT);
            self.hms.push(runout_hms(slot));
        }
    }

    fn pause_for(&mut self, why: i64) {
        self.gcode_state = "PAUSE".into();
        self.stage = why;
    }

    /// Show a fault on the running job.
    pub fn inject(&mut self, fault: Fault) -> Result<(), DemoRefusal> {
        if !self.is_active() {
            return Err(DemoRefusal::NoJob);
        }
        match fault {
            Fault::FilamentRunout => {
                let slot = self.tray_now.unwrap_or(0);
                if let Some(Some(t)) = self.trays.get_mut(slot as usize) {
                    t.remain = t.remain.map(|_| 0.0);
                }
                self.pause_for(stage::FILAMENT_RUNOUT);
                let code = runout_hms(slot);
                if !self.hms.contains(&code) {
                    self.hms.push(code);
                }
            }
            Fault::NozzleTemperature => self.pause_for(stage::NOZZLE_TEMP_FAULT),
            Fault::HeatbreakFan => self.pause_for(stage::HEATBREAK_FAN_SLOW),
            Fault::Spaghetti => {
                self.visual = Some(VisualFailure::Spaghetti {
                    since: self.progress.max(f64::from(self.percent)),
                })
            }
            Fault::PartLoose => {
                self.visual = Some(VisualFailure::PartLoose {
                    since: self.progress.max(f64::from(self.percent)),
                })
            }
        }
        Ok(())
    }

    /// Jump to the end of the running job.
    pub fn finish_now(&mut self) -> Result<(), DemoRefusal> {
        if !self.is_active() {
            return Err(DemoRefusal::NoJob);
        }
        self.finish();
        Ok(())
    }

    /// Apply a request; returns the report messages it produces.
    pub(crate) fn handle(&mut self, req: &Value) -> Vec<Value> {
        self.received.push(req.clone());
        let mut out = Vec::new();
        if let Some(p) = req.get("pushing") {
            if p.get("command").and_then(Value::as_str) == Some("pushall") {
                out.push(json!({"print": self.snapshot()}));
            }
        }
        if let Some(info) = req.get("info") {
            if info.get("command").and_then(Value::as_str) == Some("get_version") {
                out.push(json!({"info": {
                    "command": "get_version",
                    "sequence_id": info.get("sequence_id").cloned().unwrap_or(json!("0")),
                    "module": [
                        {"name": "ota", "sw_ver": "01.08.02.00", "hw_ver": "", "sn": "01P00A000000001"},
                        {"name": "mc", "sw_ver": "00.00.30.11", "hw_ver": "MC07", "sn": "mock"},
                        {"name": "ams/0", "sw_ver": "00.00.06.49", "hw_ver": "AMS08", "sn": "mock"}
                    ]
                }}));
            }
        }
        if !self.developer_mode {
            if let Some((_, body)) = req
                .as_object()
                .and_then(|o| o.iter().find(|(k, _)| matches!(k.as_str(), "print" | "system")))
            {
                const VERIFY_FAILED: (u32, u32) = (0x0500_0500, 0x0001_0007);
                if !self.hms.contains(&VERIFY_FAILED) {
                    self.hms.push(VERIFY_FAILED);
                }
                let mut ack = body.clone();
                if let Some(o) = ack.as_object_mut() {
                    o.insert("result".into(), json!("success"));
                }
                let key = if req.get("print").is_some() { "print" } else { "system" };
                out.push(json!({ key: ack }));
                return out;
            }
        }
        if let Some(sys) = req.get("system") {
            let command = sys.get("command").and_then(Value::as_str).unwrap_or("");
            let mut result: Result<(), String> = Ok(());
            match command {
                "ledctrl" => {
                    if sys.get("led_node").and_then(Value::as_str) == Some("chamber_light") {
                        match sys.get("led_mode").and_then(Value::as_str) {
                            Some("flashing") => self.light_flashes += 1,
                            mode => self.chamber_light = mode == Some("on"),
                        }
                    }
                }
                "set_accessories" => {
                    let d = sys.get("nozzle_diameter").and_then(Value::as_f64).unwrap_or(0.0) as f32;
                    let t = sys.get("nozzle_type").and_then(Value::as_str).unwrap_or("");
                    if ![0.2, 0.4, 0.6, 0.8].iter().any(|x: &f32| (x - d).abs() < 0.01) {
                        result = Err("unsupported nozzle diameter".into());
                    } else if !matches!(t, "stainless_steel" | "hardened_steel") {
                        result = Err("unsupported nozzle type".into());
                    } else {
                        self.nozzle_diameter = d;
                        self.nozzle_type = t.into();
                    }
                }
                _ => result = Err(format!("unknown command {command}")),
            }
            let mut ack = sys.clone();
            ack["result"] = json!(if result.is_ok() { "success" } else { "fail" });
            if let Err(reason) = result {
                ack["reason"] = json!(reason);
            }
            out.push(json!({"system": ack}));
            let mut d = self.delta();
            d["nozzle_diameter"] = json!(format!("{:.1}", self.nozzle_diameter));
            d["nozzle_type"] = json!(self.nozzle_type);
            out.push(json!({"print": d}));
        }
        if let Some(cam) = req.get("camera") {
            let command = cam.get("command").and_then(Value::as_str).unwrap_or("");
            let on = cam.get("control").and_then(Value::as_str) == Some("enable");
            let ok = match command {
                "ipcam_record_set" => {
                    self.camera_recording = on;
                    true
                }
                "ipcam_timelapse" => {
                    self.camera_timelapse = on;
                    true
                }
                _ => false,
            };
            let mut ack = cam.clone();
            ack["result"] = json!(if ok { "success" } else { "fail" });
            out.push(json!({"camera": ack}));
            let mut d = self.delta();
            d["ipcam"] = self.ipcam_json();
            out.push(json!({"print": d}));
        }
        if let Some(x) = req.get("xcam") {
            let ok = x.get("command").and_then(Value::as_str) == Some("xcam_control_set");
            if ok && x.get("module_name").and_then(Value::as_str) == Some("spaghetti_detector") {
                if let Some(on) = x.get("enable").and_then(Value::as_bool) {
                    self.xcam_spaghetti = on;
                }
                if let Some(p) = x.get("print_halt").and_then(Value::as_bool) {
                    self.xcam_pause = p;
                }
                if let Some(s) = x.get("halt_print_sensitivity").and_then(Value::as_str) {
                    self.xcam_sensitivity = s.into();
                }
            }
            let mut ack = x.clone();
            ack["result"] = json!(if ok { "success" } else { "fail" });
            out.push(json!({"xcam": ack}));
            let mut d = self.delta();
            d["xcam"] = self.xcam_json();
            out.push(json!({"print": d}));
        }
        if let Some(print) = req.get("print") {
            let command = print.get("command").and_then(Value::as_str).unwrap_or("");
            let seq = print.get("sequence_id").cloned().unwrap_or(json!("0"));
            let result = self.print_command(command, print);
            let mut ack = json!({"command": command, "sequence_id": seq, "result": "success", "reason": ""});
            if command == "gcode_line" {
                ack["param"] = print.get("param").cloned().unwrap_or(json!(""));
            }
            if let Err(reason) = result {
                ack["result"] = json!("fail");
                ack["reason"] = json!(reason);
            }
            out.push(json!({"print": ack}));
            out.push(json!({"print": self.delta()}));
        }
        out
    }

    fn print_command(&mut self, command: &str, p: &Value) -> Result<(), String> {
        let param = p.get("param").and_then(Value::as_str).unwrap_or("");
        match command {
            "pause" => {
                if self.gcode_state == "RUNNING" || self.gcode_state == "PREPARE" {
                    self.gcode_state = "PAUSE".into();
                    self.stage = stage::PAUSED_BY_USER;
                }
                Ok(())
            }
            "resume" => {
                if self.gcode_state == "PAUSE" {
                    if self.stage == stage::FILAMENT_RUNOUT {
                        // Resuming after a runout means a new spool went in.
                        if let Some(Some(t)) = self.tray_now.and_then(|s| self.trays.get_mut(s as usize)) {
                            t.remain = t.remain.map(|_| 100.0);
                        }
                        self.hms.retain(|&(attr, _)| attr >> 16 != 0x0700);
                    }
                    self.gcode_state = "RUNNING".into();
                    self.stage = stage::PRINTING;
                }
                Ok(())
            }
            "stop" => {
                if self.is_active() {
                    self.gcode_state = "FAILED".into();
                    self.stage = -1;
                    self.print_error = CANCELLED;
                    self.nozzle_target = 0.0;
                    self.bed_target = 0.0;
                    self.fans = [0, 0, 0];
                    self.hms.clear();
                }
                Ok(())
            }
            "ams_change_filament" => {
                if self.is_active() {
                    return Err("printer is busy".into());
                }
                let target = p.get("target").and_then(Value::as_i64).unwrap_or(-1);
                self.loaded = match target {
                    255 => None,
                    254 => Some(254),
                    t @ 0..=3 if matches!(self.trays.get(t as usize), Some(Some(_))) => Some(t as u32),
                    _ => return Err("no filament in that slot".into()),
                };
                Ok(())
            }
            "ams_filament_setting" => {
                let num = |k: &str| p.get(k).and_then(Value::as_i64).unwrap_or(-1);
                let text = |k: &str| p.get(k).and_then(Value::as_str).unwrap_or("").to_string();
                let (ams, slot) = (num("ams_id"), num("tray_id"));
                let id = text("tray_info_idx");
                let material = text("tray_type");
                let mut tray = SimTray::new(
                    &material,
                    preset_name(&id).unwrap_or(&material),
                    &text("tray_color"),
                    None,
                    (
                        num("nozzle_temp_min").max(0) as u32,
                        num("nozzle_temp_max").max(0) as u32,
                    ),
                );
                tray.filament_id = id;
                match (ams, slot) {
                    (255, 254) => self.external = Some(tray),
                    (0, s @ 0..=3) => {
                        let entry = &mut self.trays[s as usize];
                        tray.remain = entry.as_ref().and_then(|t| t.remain).or(Some(100.0));
                        *entry = Some(tray);
                    }
                    _ => return Err("no such slot".into()),
                }
                Ok(())
            }
            "ams_user_setting" => {
                for (i, key) in ["tray_read_option", "startup_read_option", "calibrate_remain_flag"]
                    .iter()
                    .enumerate()
                {
                    if let Some(v) = p.get(*key).and_then(Value::as_bool) {
                        self.ams_flags[i] = v;
                    }
                }
                Ok(())
            }
            "print_option" => {
                if let Some(v) = p.get("auto_recovery").and_then(Value::as_bool) {
                    self.auto_recovery = v;
                }
                if let Some(v) = p.get("auto_switch_filament").and_then(Value::as_bool) {
                    self.auto_switch_filament = v;
                }
                Ok(())
            }
            "calibration" => {
                if self.is_active() {
                    return Err("printer is busy".into());
                }
                Ok(())
            }
            "skip_objects" => {
                if !self.is_active() {
                    return Err("no print is running".into());
                }
                let ids: Vec<u64> = p
                    .get("obj_list")
                    .and_then(Value::as_array)
                    .map(|a| a.iter().filter_map(Value::as_u64).collect())
                    .unwrap_or_default();
                if ids.is_empty() {
                    return Err("no parts given".into());
                }
                for id in ids {
                    if !self.skipped.contains(&id) {
                        self.skipped.push(id);
                    }
                }
                Ok(())
            }
            "print_speed" => {
                let lvl: u32 = param.parse().map_err(|_| "bad speed level".to_string())?;
                if !(1..=4).contains(&lvl) {
                    return Err("bad speed level".into());
                }
                self.speed_level = lvl;
                Ok(())
            }
            "gcode_line" => {
                for line in param.lines() {
                    self.gcode(line.trim());
                }
                Ok(())
            }
            "project_file" => {
                if self.is_active() {
                    return Err("printer is busy".into());
                }
                let url = p.get("url").and_then(Value::as_str).unwrap_or("");
                let name = url
                    .strip_prefix("file:///sdcard/")
                    .or_else(|| url.strip_prefix("ftp:///"))
                    .or_else(|| url.strip_prefix("ftp://"))
                    .unwrap_or(url)
                    .to_string();
                if !self.files.contains_key(&name) {
                    return Err(format!("file not found: {name}"));
                }
                self.file = name;
                self.visual = None;
                self.timelapse.clear();
                self.job = p
                    .get("subtask_name")
                    .and_then(Value::as_str)
                    .unwrap_or("job")
                    .to_string();
                self.gcode_state = "PREPARE".into();
                self.stage = stage::HEATBED_PREHEATING;
                self.percent = 0;
                self.progress = 0.0;
                self.total_layers = 120;
                self.print_error = 0;
                self.hms.clear();
                self.skipped.clear();
                self.nozzle_target = 220.0;
                self.bed_target = 55.0;
                self.fans = [15, 0, 7];
                let use_ams = p.get("use_ams").and_then(Value::as_bool).unwrap_or(true);
                let first = p
                    .get("ams_mapping")
                    .and_then(Value::as_array)
                    .and_then(|m| m.iter().filter_map(Value::as_i64).find(|&t| t >= 0));
                self.tray_now = if use_ams {
                    Some(first.unwrap_or(0) as u32)
                } else {
                    Some(254)
                };
                if self.demo {
                    let plate = p
                        .get("param")
                        .and_then(Value::as_str)
                        .unwrap_or("Metadata/plate_1.gcode");
                    let job = self.files.get(&self.file).map(|f| crate::demo::job_info(f, plate));
                    let job = job.unwrap_or_default();
                    self.job_seconds = job.seconds;
                    self.total_layers = job.layers;
                    if let Some(t) = job.nozzle {
                        self.nozzle_target = t;
                    }
                    if let Some(t) = job.bed {
                        self.bed_target = t;
                    }
                    // Fans stay off until the first layer.
                    self.fans = [0, 0, 0];
                    self.prepare = vec![
                        (stage::HEATBED_PREHEATING, None),
                        (stage::HOMING, Some(8.0)),
                        (stage::CLEANING_NOZZLE, Some(12.0)),
                        (stage::BED_LEVELING, Some(45.0)),
                        (stage::HEATING_HOTEND, None),
                    ];
                }
                Ok(())
            }
            _ => Ok(()),
        }
    }

    fn gcode(&mut self, line: &str) {
        let line = line.split(';').next().unwrap_or("").trim();
        let mut words = line.split_whitespace();
        let Some(cmd) = words.next() else { return };
        let arg = |prefix: char, line: &str| -> Option<f32> {
            line.split_whitespace()
                .skip(1)
                .find_map(|w| w.strip_prefix(prefix)?.parse().ok())
        };
        match cmd {
            "M104" => self.nozzle_target = arg('S', line).unwrap_or(0.0),
            "M140" => self.bed_target = arg('S', line).unwrap_or(0.0),
            "M106" => {
                let fan = arg('P', line).unwrap_or(1.0) as usize;
                let s = arg('S', line).unwrap_or(0.0);
                if (1..=3).contains(&fan) {
                    self.fans[fan - 1] = ((s / 255.0) * 15.0).round().clamp(0.0, 15.0) as u32;
                }
            }
            "G28" => {
                self.homed = true;
                self.pos = [128.0, 128.0, 10.0];
            }
            "G90" => self.relative = false,
            "G91" => self.relative = true,
            "M1002" => match words.next() {
                Some("push_ref_mode") => self.saved_relative.push(self.relative),
                Some("pop_ref_mode") => self.relative = self.saved_relative.pop().unwrap_or(false),
                _ => {}
            },
            "G0" | "G1" if self.homed => {
                let max = [256.0, 256.0, 250.0];
                for (i, axis) in ['X', 'Y', 'Z'].into_iter().enumerate() {
                    if let Some(v) = arg(axis, line) {
                        let want = if self.relative { self.pos[i] + v } else { v };
                        // Soft limits: the printer stops at the edge of travel.
                        let got = want.clamp(0.0, max[i]);
                        if (got - want).abs() > 1e-3 {
                            self.clamped_moves += 1;
                        }
                        self.pos[i] = got;
                    }
                }
            }
            _ => {}
        }
    }
}

impl Default for SimState {
    fn default() -> Self {
        Self::new()
    }
}

fn approach(v: &mut f32, target: f32) {
    let diff = target - *v;
    *v += if diff.abs() < 0.5 { diff } else { diff * 0.25 };
}

/// Move toward `goal` at most `up` per step when heating, `down` when cooling.
fn ramp(v: &mut f32, goal: f32, up: f32, down: f32) {
    let diff = goal - *v;
    *v += if diff > 0.0 { diff.min(up) } else { diff.max(-down) };
}

/// A fatal printer error for the demo's alert test (`0300_0100_0001_0001`,
/// a heatbed fault family).
pub const DEMO_FATAL_HMS: (u32, u32) = (0x0300_0100, 0x0001_0001);

/// HMS code for "AMS A slot N filament has run out" (`0700_2N00_0002_0001`).
fn runout_hms(slot: u32) -> (u32, u32) {
    (0x0700_2000 | ((slot.min(3)) << 8), 0x0002_0001)
}

fn round1(v: f32) -> f32 {
    (v * 10.0).round() / 10.0
}

/// Advance the simulation and publish a delta each tick.
pub(crate) async fn run(shared: Arc<Shared>) {
    let mut interval = tokio::time::interval(shared.cfg.tick);
    loop {
        interval.tick().await;
        let payload = {
            let mut sim = shared.sim.lock().unwrap_or_else(|e| e.into_inner());
            sim.step(shared.cfg.progress_per_tick, shared.cfg.tick.as_secs_f64());
            serde_json::to_vec(&json!({"print": sim.delta()})).expect("serializes")
        };
        let _ = shared.reports.send(payload);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn job_lifecycle() {
        let mut s = SimState::new();
        s.files.insert("cube.3mf".into(), vec![1, 2, 3]);
        let out = s.handle(&json!({"print": {"command": "project_file", "sequence_id": "1", "url": "file:///sdcard/cube.3mf", "subtask_name": "cube"}}));
        assert_eq!(out[0]["print"]["result"], "success");
        assert_eq!(s.gcode_state, "PREPARE");
        for _ in 0..60 {
            s.step(5, 0.02);
        }
        assert_eq!(s.gcode_state, "FINISH");
        let out = s.handle(
            &json!({"print": {"command": "project_file", "sequence_id": "2", "url": "file:///sdcard/missing.3mf"}}),
        );
        assert_eq!(out[0]["print"]["result"], "fail");
    }

    #[test]
    fn developer_mode_off_acks_but_ignores_commands() {
        let mut s = SimState::new();
        s.developer_mode = false;
        s.files.insert("cube.3mf".into(), vec![1, 2, 3]);
        let out = s.handle(&json!({"print": {"command": "project_file", "sequence_id": "1", "url": "ftp://cube.3mf", "subtask_name": "cube"}}));
        assert_eq!(out[0]["print"]["result"], "success");
        assert_ne!(s.gcode_state, "PREPARE");
        assert!(s.hms.contains(&(0x0500_0500, 0x0001_0007)));
        let out = s.handle(&json!({"pushing": {"command": "pushall", "sequence_id": "2"}}));
        assert!(
            out[0]["print"]["hms"].as_array().is_some_and(|h| !h.is_empty()),
            "status still flows"
        );
    }

    #[test]
    fn gcode_targets_and_fans() {
        let mut s = SimState::new();
        s.handle(&json!({"print": {"command": "gcode_line", "param": "M140 S60\nM104 S200\nM106 P3 S255\n"}}));
        assert_eq!(s.bed_target, 60.0);
        assert_eq!(s.nozzle_target, 200.0);
        assert_eq!(s.fans[2], 15);
    }
}

impl SimState {
    /// Write the finished demo job's frames to `timelapse/` as an MJPEG AVI,
    /// the format a P1S records.
    fn save_timelapse(&mut self) {
        if !self.demo || self.timelapse.len() < 2 {
            self.timelapse.clear();
            return;
        }
        let frames = std::mem::take(&mut self.timelapse);
        let name = format!("timelapse/video_{}.avi", crate::avi::timestamp_now());
        let avi = crate::avi::write_mjpeg(&frames, crate::frame::WIDTH as u32, crate::frame::HEIGHT as u32, 30);
        self.files.insert(name, avi);
    }

    /// A timelapse of an earlier print, so the list isn't empty at first.
    pub fn add_sample_timelapse(&mut self) {
        let mut s = SimState::demo(1.0);
        s.gcode_state = "RUNNING".into();
        s.tray_now = Some(2);
        s.total_layers = 80;
        let frames: Vec<Vec<u8>> = (0..=40)
            .map(|i| {
                s.progress = f64::from(i) * 2.5;
                crate::frame::render(&s, 20_000 + i)
            })
            .collect();
        let avi = crate::avi::write_mjpeg(&frames, crate::frame::WIDTH as u32, crate::frame::HEIGHT as u32, 30);
        self.files.insert("timelapse/video_2026-12-15_18-42-07.avi".into(), avi);
    }
}

#[cfg(test)]
mod handy_tests {
    use super::*;

    #[test]
    fn ams_and_option_commands() {
        let mut s = SimState::new();
        let snap = |s: &SimState| s.snapshot();
        s.handle(&json!({"print": {"command": "ams_change_filament", "sequence_id": "1", "target": 1, "curr_temp": 220, "tar_temp": 220}}));
        assert_eq!(snap(&s)["ams"]["tray_now"], "1");
        let out = s.handle(&json!({"print": {"command": "ams_change_filament", "sequence_id": "2", "target": 3}}));
        assert_eq!(out[0]["print"]["result"], "fail", "slot 4 is empty");
        s.handle(&json!({"print": {"command": "ams_change_filament", "sequence_id": "3", "target": 255}}));
        assert_eq!(snap(&s)["ams"]["tray_now"], "255");

        s.handle(&json!({"print": {"command": "ams_filament_setting", "sequence_id": "4", "ams_id": 0, "tray_id": 3,
            "tray_info_idx": "GFG99", "tray_color": "2850E0FF", "nozzle_temp_min": 220, "nozzle_temp_max": 260, "tray_type": "PETG"}}));
        let tray = &snap(&s)["ams"]["ams"][0]["tray"][3];
        assert_eq!(tray["tray_sub_brands"], "Generic PETG");
        assert_eq!(tray["tray_info_idx"], "GFG99");
        assert_eq!(tray["tray_color"], "2850E0FF");
        s.handle(&json!({"print": {"command": "ams_filament_setting", "sequence_id": "5", "ams_id": 255, "tray_id": 254,
            "tray_info_idx": "GFU99", "tray_color": "000000FF", "nozzle_temp_min": 200, "nozzle_temp_max": 250, "tray_type": "TPU"}}));
        assert_eq!(snap(&s)["vt_tray"]["tray_type"], "TPU");

        s.handle(
            &json!({"print": {"command": "ams_user_setting", "sequence_id": "6", "ams_id": 0,
            "tray_read_option": false, "startup_read_option": true, "calibrate_remain_flag": false}}),
        );
        let ams = snap(&s)["ams"].clone();
        assert_eq!(
            (
                ams["insert_flag"].clone(),
                ams["power_on_flag"].clone(),
                ams["calibrate_remain_flag"].clone()
            ),
            (json!(false), json!(true), json!(false))
        );

        s.handle(&json!({"print": {"command": "print_option", "sequence_id": "7", "auto_switch_filament": true}}));
        assert!(s.auto_switch_filament && s.auto_recovery);
        s.files.insert("cube.3mf".into(), vec![1]);
        s.handle(&json!({"print": {"command": "project_file", "sequence_id": "8", "url": "file:///sdcard/cube.3mf"}}));
        let out = s.handle(&json!({"print": {"command": "calibration", "sequence_id": "9", "option": 2}}));
        assert_eq!(out[0]["print"]["result"], "fail", "busy while printing");
        let out = s.handle(&json!({"print": {"command": "skip_objects", "sequence_id": "10", "obj_list": [7, 9, 7]}}));
        assert_eq!(out[0]["print"]["result"], "success");
        assert_eq!(s.skipped, vec![7, 9]);
        assert_eq!(s.delta()["s_obj"], json!([7, 9]));
    }

    #[test]
    fn demo_job_records_a_timelapse() {
        let mut s = SimState::demo(1.0);
        s.files.insert("cube.3mf".into(), vec![1]);
        s.handle(&json!({"print": {"command": "project_file", "sequence_id": "1", "url": "file:///sdcard/cube.3mf"}}));
        s.gcode_state = "RUNNING".into();
        s.prepare.clear();
        s.job_seconds = 100.0;
        for _ in 0..200 {
            s.step(0, 1.0);
            if s.gcode_state == "FINISH" {
                break;
            }
        }
        assert_eq!(s.gcode_state, "FINISH");
        let (name, avi) = s.files.iter().find(|(k, _)| k.starts_with("timelapse/")).unwrap();
        assert!(name.ends_with(".avi"));
        let frames = crate::avi::read(avi).unwrap();
        assert!(frames.frames.len() >= 90, "{} frames", frames.frames.len());
    }
}

#[cfg(test)]
mod motion_tests {
    use super::*;

    fn send(s: &mut SimState, v: Value) -> Vec<Value> {
        s.handle(&v)
    }

    #[test]
    fn moves_need_homing_and_stay_inside_travel() {
        let mut s = SimState::new();
        let jog = |x: f32| {
            bambu_proto::Command::Move {
                x,
                y: 0.0,
                z: 0.0,
                feed_mm_min: 3000,
            }
            .to_json(1)
        };
        send(&mut s, jog(10.0));
        assert_eq!(s.pos, [0.0, 0.0, 0.0], "no move before homing");
        send(&mut s, bambu_proto::Command::Home.to_json(2));
        assert!(s.homed);
        for _ in 0..40 {
            send(&mut s, jog(10.0));
        }
        assert_eq!(s.pos[0], 256.0, "stopped at the edge");
        assert!(s.clamped_moves > 0);
        // Relative mode doesn't leak into later absolute moves.
        send(
            &mut s,
            bambu_proto::Command::MoveTo {
                x: Some(20.0),
                y: Some(30.0),
                z: None,
                feed_mm_min: 6000,
            }
            .to_json(3),
        );
        assert_eq!(s.pos, [20.0, 30.0, 10.0]);
    }

    #[test]
    fn trace_path_lifts_then_visits_points() {
        let mut s = SimState::new();
        send(&mut s, bambu_proto::Command::Home.to_json(1));
        let t = bambu_proto::Command::TracePath {
            points: vec![(10.0, 10.0), (60.0, 10.0), (60.0, 40.0)],
            lift_mm: 5.0,
            feed_mm_min: 3000,
        };
        send(&mut s, t.to_json(2));
        assert_eq!(s.pos, [60.0, 40.0, 15.0]);
    }

    #[test]
    fn printer_settings_round_trip() {
        let mut s = SimState::new();
        let out = send(
            &mut s,
            bambu_proto::Command::SetNozzle {
                diameter: 0.6,
                kind: bambu_proto::NozzleKind::HardenedSteel,
            }
            .to_json(1),
        );
        assert_eq!(s.nozzle_type, "hardened_steel");
        assert!(out.iter().any(|m| m["system"]["result"] == "success"));
        let status = bambu_proto::PrinterStatus::from_value(&out.last().unwrap()["print"]);
        assert_eq!(status.nozzle_diameter.as_deref(), Some("0.6"));

        let bad = send(
            &mut s,
            json!({"system": {"command": "set_accessories", "nozzle_diameter": 0.5, "nozzle_type": "brass"}}),
        );
        assert!(bad.iter().any(|m| m["system"]["result"] == "fail"));
        assert_eq!(s.nozzle_diameter, 0.6, "refused change leaves it as it was");

        let out = send(&mut s, bambu_proto::Command::CameraTimelapse(true).to_json(2));
        let status = bambu_proto::PrinterStatus::from_value(&out.last().unwrap()["print"]);
        assert_eq!(status.timelapse, Some(true));

        let out = send(
            &mut s,
            bambu_proto::Command::Xcam {
                module: bambu_proto::XcamModule::Spaghetti,
                enabled: false,
                pause_print: Some(false),
                sensitivity: Some(bambu_proto::Sensitivity::Low),
            }
            .to_json(3),
        );
        let status = bambu_proto::PrinterStatus::from_value(&out.last().unwrap()["print"]);
        assert_eq!(status.xcam.spaghetti, Some(false));
        assert_eq!(status.xcam.sensitivity, Some(bambu_proto::Sensitivity::Low));

        send(&mut s, bambu_proto::Command::BlinkLight.to_json(4));
        assert_eq!(s.light_flashes, 1);
        assert!(s.chamber_light, "flashing doesn't switch the light off");
    }
}
