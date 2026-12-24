//! Lenient accessors: the printer mixes numbers and numeric strings freely.

use serde_json::Value;

pub(crate) fn num(v: &Value, key: &str) -> Option<f64> {
    as_num(v.get(key)?)
}

pub(crate) fn as_num(v: &Value) -> Option<f64> {
    let n = match v {
        Value::Number(n) => n.as_f64(),
        Value::String(s) => s.trim().parse().ok(),
        Value::Bool(b) => Some(if *b { 1.0 } else { 0.0 }),
        _ => None,
    }?;
    // "nan" and "inf" parse as numbers; a reading like that is no reading.
    n.is_finite().then_some(n)
}

pub(crate) fn int(v: &Value, key: &str) -> Option<i64> {
    let n = num(v, key)?;
    n.is_finite().then_some(n.round() as i64)
}

pub(crate) fn uint(v: &Value, key: &str) -> Option<u32> {
    let n = int(v, key)?;
    u32::try_from(n).ok()
}

pub(crate) fn float(v: &Value, key: &str) -> Option<f32> {
    num(v, key).map(|n| n as f32).filter(|n| n.is_finite())
}

#[cfg(test)]
mod finite_tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn readings_that_arent_numbers_are_dropped() {
        let v = json!({"a": "nan", "b": "inf", "c": "-infinity", "d": 1e300, "e": " 220.5 ", "f": 210});
        assert_eq!(float(&v, "a"), None);
        assert_eq!(float(&v, "b"), None);
        assert_eq!(num(&v, "c"), None);
        assert_eq!(float(&v, "d"), None, "too big for f32 is infinity");
        assert_eq!(float(&v, "e"), Some(220.5));
        assert_eq!(uint(&v, "f"), Some(210));
        assert_eq!(int(&v, "a"), None);
    }
}

pub(crate) fn string(v: &Value, key: &str) -> Option<String> {
    match v.get(key)? {
        Value::String(s) => Some(s.clone()),
        Value::Number(n) => Some(n.to_string()),
        _ => None,
    }
}

pub(crate) fn boolean(v: &Value, key: &str) -> Option<bool> {
    match v.get(key)? {
        Value::Bool(b) => Some(*b),
        Value::Number(n) => n.as_i64().map(|i| i != 0),
        Value::String(s) => match s.as_str() {
            "true" | "enable" | "on" | "1" => Some(true),
            "false" | "disable" | "off" | "0" => Some(false),
            _ => None,
        },
        _ => None,
    }
}

/// Deep-merge `patch` into `base`.
///
/// Objects merge key by key. Arrays whose elements are all objects carrying an
/// identity key (`id` for AMS units and trays, `node` for lights) merge element
/// by element, because the printer sends only the changed tray or light. Any
/// other value replaces what was there.
pub(crate) fn merge(base: &mut Value, patch: &Value) {
    match (base, patch) {
        (Value::Object(b), Value::Object(p)) => {
            for (k, pv) in p {
                match b.get_mut(k) {
                    Some(bv) => merge(bv, pv),
                    None => {
                        b.insert(k.clone(), pv.clone());
                    }
                }
            }
        }
        (Value::Array(b), Value::Array(p)) => {
            if let Some(key) = identity_key(b).filter(|k| identity_key_matches(p, k)) {
                for pv in p {
                    let id = pv.get(key);
                    match b.iter_mut().find(|bv| bv.get(key) == id) {
                        Some(bv) => merge(bv, pv),
                        None => b.push(pv.clone()),
                    }
                }
            } else {
                *b = p.clone();
            }
        }
        (b, p) => *b = p.clone(),
    }
}

fn identity_key(arr: &[Value]) -> Option<&'static str> {
    ["id", "node"]
        .into_iter()
        .find(|k| !arr.is_empty() && identity_key_matches(arr, k))
}

fn identity_key_matches(arr: &[Value], key: &str) -> bool {
    arr.iter().all(|v| v.get(key).is_some())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn lenient_numbers() {
        let v = json!({"a": "12.5", "b": 3, "c": "x", "d": true});
        assert_eq!(num(&v, "a"), Some(12.5));
        assert_eq!(uint(&v, "b"), Some(3));
        assert_eq!(num(&v, "c"), None);
        assert_eq!(num(&v, "d"), Some(1.0));
        assert_eq!(uint(&json!({"n": -1}), "n"), None);
    }

    #[test]
    fn merge_objects_and_identity_arrays() {
        let mut base = json!({
            "bed_temper": 20,
            "ams": {"ams": [{"id": "0", "tray": [{"id": "0", "tray_type": "PLA"}, {"id": "1", "tray_type": "PETG"}]}]},
            "lights_report": [{"node": "chamber_light", "mode": "off"}],
            "hms": [{"attr": 1, "code": 2}]
        });
        merge(
            &mut base,
            &json!({
                "bed_temper": 55.5,
                "ams": {"ams": [{"id": "0", "tray": [{"id": "1", "remain": 40}]}]},
                "lights_report": [{"node": "chamber_light", "mode": "on"}],
                "hms": []
            }),
        );
        assert_eq!(base["bed_temper"], json!(55.5));
        assert_eq!(base["ams"]["ams"][0]["tray"][0]["tray_type"], "PLA");
        assert_eq!(base["ams"]["ams"][0]["tray"][1]["tray_type"], "PETG");
        assert_eq!(base["ams"]["ams"][0]["tray"][1]["remain"], 40);
        assert_eq!(base["lights_report"][0]["mode"], "on");
        assert_eq!(base["hms"], json!([]));
    }
}
