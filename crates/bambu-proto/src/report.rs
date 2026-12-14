//! Classifying messages from `device/{serial}/report`.

use serde_json::Value;

use crate::json;

/// The printer's answer to a request.
#[derive(Debug, Clone, PartialEq)]
pub struct Ack {
    pub command: String,
    pub sequence_id: Option<u64>,
    /// `true` when the printer reported `result: "success"` (or no result,
    /// which some commands omit).
    pub success: bool,
    pub reason: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ModuleVersion {
    pub name: String,
    pub sw_ver: Option<String>,
    pub hw_ver: Option<String>,
    pub serial: Option<String>,
}

/// A message from the printer, sorted by what it carries.
#[derive(Debug, Clone, PartialEq)]
pub enum Report {
    /// A `push_status` delta or snapshot (the `print` object).
    Status(Value),
    /// An acknowledgement of a command.
    Ack(Ack),
    Version(Vec<ModuleVersion>),
    /// Anything else, kept so callers can log unknown traffic.
    Other(Value),
}

impl Report {
    /// Split one MQTT payload into the reports it contains. A single message
    /// can carry several top-level sections.
    pub fn parse(payload: &[u8]) -> Result<Vec<Report>, serde_json::Error> {
        let v: Value = serde_json::from_slice(payload)?;
        Ok(Self::from_value(v))
    }

    pub fn from_value(v: Value) -> Vec<Report> {
        let Value::Object(map) = v else {
            return vec![Report::Other(v)];
        };
        let mut out = Vec::new();
        for (section, body) in map {
            let command = json::string(&body, "command").unwrap_or_default();
            match (section.as_str(), command.as_str()) {
                ("print", "push_status") => out.push(Report::Status(body)),
                ("info", "get_version") => out.push(Report::Version(parse_modules(&body))),
                (_, c)
                    if !c.is_empty() && body.get("result").is_some() || matches!(c, "ledctrl") =>
                {
                    let result = json::string(&body, "result");
                    out.push(Report::Ack(Ack {
                        command: c.to_string(),
                        sequence_id: json::string(&body, "sequence_id")
                            .and_then(|s| s.parse().ok()),
                        success: result
                            .as_deref()
                            .map_or(true, |r| r.eq_ignore_ascii_case("success")),
                        reason: json::string(&body, "reason")
                            .filter(|r| !r.is_empty() && r != "success"),
                    }));
                }
                _ => {
                    let mut m = serde_json::Map::new();
                    m.insert(section, body);
                    out.push(Report::Other(Value::Object(m)));
                }
            }
        }
        out
    }
}

fn parse_modules(body: &Value) -> Vec<ModuleVersion> {
    body.get("module")
        .and_then(Value::as_array)
        .map(|mods| {
            mods.iter()
                .filter_map(|m| {
                    Some(ModuleVersion {
                        name: json::string(m, "name")?,
                        sw_ver: json::string(m, "sw_ver"),
                        hw_ver: json::string(m, "hw_ver"),
                        serial: json::string(m, "sn"),
                    })
                })
                .collect()
        })
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn classifies_status_ack_version() {
        let r = Report::from_value(json!({"print": {"command": "push_status", "bed_temper": 30}}));
        assert!(matches!(&r[0], Report::Status(v) if v["bed_temper"] == 30));

        let r = Report::from_value(
            json!({"print": {"command": "pause", "sequence_id": "12", "result": "success", "reason": ""}}),
        );
        assert_eq!(
            r[0],
            Report::Ack(Ack {
                command: "pause".into(),
                sequence_id: Some(12),
                success: true,
                reason: None
            })
        );

        let r = Report::from_value(
            json!({"print": {"command": "project_file", "sequence_id": "3", "result": "fail", "reason": "file not found"}}),
        );
        assert!(
            matches!(&r[0], Report::Ack(a) if !a.success && a.reason.as_deref() == Some("file not found"))
        );

        let r = Report::from_value(
            json!({"info": {"command": "get_version", "module": [{"name": "ota", "sw_ver": "01.08.02.00", "sn": "01P00A000000000"}]}}),
        );
        assert!(
            matches!(&r[0], Report::Version(m) if m[0].sw_ver.as_deref() == Some("01.08.02.00"))
        );

        let r = Report::from_value(json!({"mc_print": {"param": "x"}}));
        assert!(matches!(&r[0], Report::Other(_)));
    }
}
