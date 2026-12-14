//! The simulated printer's state machine.

use std::collections::BTreeMap;
use std::sync::Arc;

use serde_json::{json, Value};

use crate::Shared;

const AMBIENT: f32 = 25.0;
const CANCELLED: u32 = 0x0300_400C;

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
    /// Files on the simulated SD card.
    pub files: BTreeMap<String, Vec<u8>>,
    /// Every command received, for tests.
    pub received: Vec<Value>,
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
            files: BTreeMap::new(),
            received: Vec::new(),
        }
    }

    fn is_active(&self) -> bool {
        matches!(self.gcode_state.as_str(), "PREPARE" | "RUNNING" | "PAUSE")
    }

    fn remaining_minutes(&self) -> u32 {
        if self.is_active() {
            (100 - self.percent.min(100)) * 2
        } else {
            0
        }
    }

    /// The fields that change while printing.
    fn delta(&self) -> Value {
        let speed_mag = [50, 100, 124, 166][(self.speed_level.clamp(1, 4) - 1) as usize];
        json!({
            "command": "push_status",
            "msg": 1,
            "gcode_state": self.gcode_state,
            "stg_cur": self.stage,
            "mc_percent": self.percent,
            "mc_remaining_time": self.remaining_minutes(),
            "layer_num": self.percent * self.total_layers / 100,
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
            "heatbreak_fan_speed": if self.nozzle > 50.0 { "15" } else { "0" },
            "subtask_name": self.job,
            "gcode_file": self.file,
            "print_error": self.print_error,
            "lights_report": [{"node": "chamber_light", "mode": if self.chamber_light { "on" } else { "off" }}],
            "hms": self.hms.iter().map(|(a, c)| json!({"attr": a, "code": c})).collect::<Vec<_>>(),
        })
    }

    /// A full snapshot, as sent after `pushall`.
    pub fn snapshot(&self) -> Value {
        let mut v = self.delta();
        let extra = json!({
            "msg": 0,
            "sequence_id": "0",
            "sdcard": true,
            "wifi_signal": "-48dBm",
            "nozzle_diameter": "0.4",
            "nozzle_type": "stainless_steel",
            "ipcam": {"ipcam_record": "enable", "timelapse": "disable", "resolution": "720p"},
            "ams": {
                "ams_exist_bits": "1",
                "tray_exist_bits": "7",
                "tray_now": if self.is_active() { "0" } else { "255" },
                "ams": [{
                    "id": "0", "humidity": "4", "temp": "24.3",
                    "tray": [
                        {"id": "0", "tray_type": "PLA", "tray_sub_brands": "PLA Basic", "tray_color": "FFFFFFFF", "remain": 85, "nozzle_temp_min": "190", "nozzle_temp_max": "240"},
                        {"id": "1", "tray_type": "PLA", "tray_sub_brands": "PLA Matte", "tray_color": "000000FF", "remain": 40, "nozzle_temp_min": "190", "nozzle_temp_max": "240"},
                        {"id": "2", "tray_type": "PETG", "tray_sub_brands": "PETG HF", "tray_color": "F95D73FF", "remain": -1, "nozzle_temp_min": "220", "nozzle_temp_max": "270"},
                        {"id": "3"}
                    ]
                }]
            },
            "vt_tray": {"id": "254", "tray_type": "", "tray_color": "00000000"}
        });
        if let (Value::Object(m), Value::Object(e)) = (&mut v, extra) {
            m.extend(e);
        }
        v
    }

    fn step(&mut self, progress: u32) {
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
        approach(
            &mut self.chamber,
            if self.bed > 40.0 { 35.0 } else { AMBIENT },
        );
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
                    self.gcode_state = "FINISH".into();
                    self.stage = -1;
                    self.nozzle_target = 0.0;
                    self.bed_target = 0.0;
                    self.fans = [0, 0, 0];
                }
            }
            _ => {}
        }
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
        if let Some(sys) = req.get("system") {
            if sys.get("command").and_then(Value::as_str) == Some("ledctrl") {
                if sys.get("led_node").and_then(Value::as_str) == Some("chamber_light") {
                    self.chamber_light = sys.get("led_mode").and_then(Value::as_str) == Some("on");
                }
                let mut ack = sys.clone();
                ack["result"] = json!("success");
                out.push(json!({"system": ack}));
                out.push(json!({"print": self.delta()}));
            }
        }
        if let Some(print) = req.get("print") {
            let command = print.get("command").and_then(Value::as_str).unwrap_or("");
            let seq = print.get("sequence_id").cloned().unwrap_or(json!("0"));
            let result = self.print_command(command, print);
            let mut ack =
                json!({"command": command, "sequence_id": seq, "result": "success", "reason": ""});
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
                    self.stage = 16;
                }
                Ok(())
            }
            "resume" => {
                if self.gcode_state == "PAUSE" {
                    self.gcode_state = "RUNNING".into();
                    self.stage = 0;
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
                self.job = p
                    .get("subtask_name")
                    .and_then(Value::as_str)
                    .unwrap_or("job")
                    .to_string();
                self.gcode_state = "PREPARE".into();
                self.stage = 2;
                self.percent = 0;
                self.total_layers = 120;
                self.print_error = 0;
                self.nozzle_target = 220.0;
                self.bed_target = 55.0;
                self.fans = [15, 0, 7];
                Ok(())
            }
            _ => Ok(()),
        }
    }

    fn gcode(&mut self, line: &str) {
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
            sim.step(shared.cfg.progress_per_tick);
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
            s.step(5);
        }
        assert_eq!(s.gcode_state, "FINISH");
        let out = s.handle(&json!({"print": {"command": "project_file", "sequence_id": "2", "url": "file:///sdcard/missing.3mf"}}));
        assert_eq!(out[0]["print"]["result"], "fail");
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
