//! Spoolman sync: tell a Spoolman server how much filament a print used.
//!
//! Spoolman is optional and off by default. The app does the HTTP (it has
//! the network stack); this module builds the requests, reads the replies
//! and decides what happens to each report, so the rules are tested here:
//!
//! - `PUT /api/v1/spool/{id}/use` with `use_weight` in grams (Spoolman
//!   refuses a body with both weight and length, or neither).
//! - A report is only marked sent on a 2xx reply that reads as a spool.
//! - Offline, a timeout, a 5xx or a page that isn't Spoolman's JSON (a
//!   captive portal, a proxy) keeps the report for later.
//! - 400 and 404 drop it with a message: retrying can't fix them.
//! - Before a retry, the spool is read again; if its used weight already
//!   includes this report, the reply was lost after Spoolman applied it,
//!   so the report is marked sent instead of counted twice.

use serde::Deserialize;

/// One spool as listed by Spoolman, with only what the app shows.
#[derive(Debug, Clone, PartialEq)]
pub struct Spool {
    pub id: u32,
    /// "Vendor Name Material", built from what's there.
    pub label: String,
    pub used_weight: f64,
    pub remaining_weight: Option<f64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SpoolmanError {
    /// Not JSON, or not the shape Spoolman sends.
    NotSpoolman(String),
    /// A spool entry with impossible values.
    BadSpool(String),
}

impl std::fmt::Display for SpoolmanError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::NotSpoolman(why) => write!(f, "That address didn't answer like a Spoolman server ({why})."),
            Self::BadSpool(why) => write!(f, "Spoolman sent a spool that doesn't add up ({why})."),
        }
    }
}

#[derive(Deserialize)]
struct RawVendor {
    name: Option<String>,
}

#[derive(Deserialize)]
struct RawFilament {
    name: Option<String>,
    material: Option<String>,
    vendor: Option<RawVendor>,
}

#[derive(Deserialize)]
struct RawSpool {
    id: i64,
    filament: Option<RawFilament>,
    used_weight: Option<f64>,
    remaining_weight: Option<f64>,
}

fn spool_from(raw: RawSpool) -> Result<Spool, SpoolmanError> {
    let id = u32::try_from(raw.id).map_err(|_| SpoolmanError::BadSpool(format!("id {}", raw.id)))?;
    let used = raw.used_weight.unwrap_or(0.0);
    if !used.is_finite() || used < 0.0 {
        return Err(SpoolmanError::BadSpool(format!("spool {id} used weight {used}")));
    }
    let remaining = match raw.remaining_weight {
        Some(r) if !r.is_finite() || r < 0.0 => {
            return Err(SpoolmanError::BadSpool(format!("spool {id} remaining weight {r}")))
        }
        other => other,
    };
    let mut parts: Vec<String> = Vec::new();
    if let Some(f) = raw.filament {
        if let Some(v) = f.vendor.and_then(|v| v.name) {
            parts.push(v);
        }
        if let Some(n) = f.name {
            parts.push(n);
        }
        if let Some(m) = f.material {
            if !parts.iter().any(|p| p.contains(&m)) {
                parts.push(m);
            }
        }
    }
    let label = if parts.is_empty() {
        format!("Spool {id}")
    } else {
        parts.join(" ")
    };
    Ok(Spool {
        id,
        label,
        used_weight: used,
        remaining_weight: remaining,
    })
}

/// Reads `GET /api/v1/spool`.
pub fn parse_spool_list(body: &str) -> Result<Vec<Spool>, SpoolmanError> {
    let raw: Vec<RawSpool> = serde_json::from_str(body).map_err(|e| SpoolmanError::NotSpoolman(format!("{e}")))?;
    raw.into_iter().map(spool_from).collect()
}

/// Reads `GET /api/v1/spool/{id}` or the reply to a use request.
pub fn parse_spool(body: &str) -> Result<Spool, SpoolmanError> {
    let raw: RawSpool = serde_json::from_str(body).map_err(|e| SpoolmanError::NotSpoolman(format!("{e}")))?;
    spool_from(raw)
}

/// Most a single print can sensibly use from one spool.
pub const MAX_GRAMS: f64 = 5000.0;

/// A use request ready to send.
#[derive(Debug, Clone, PartialEq)]
pub struct UseRequest {
    pub method: &'static str,
    pub path: String,
    pub body: String,
}

/// The request for `grams` used from spool `id`, or `None` for an amount
/// that can't be right (zero, negative, not a number, over 5 kg).
pub fn use_request(id: u32, grams: f64) -> Option<UseRequest> {
    if !grams.is_finite() || grams <= 0.0 || grams > MAX_GRAMS {
        return None;
    }
    let grams = (grams * 100.0).round() / 100.0;
    Some(UseRequest {
        method: "PUT",
        path: format!("/api/v1/spool/{id}/use"),
        body: serde_json::json!({ "use_weight": grams }).to_string(),
    })
}

/// What happened when a report was sent.
#[derive(Debug, Clone, PartialEq)]
pub enum Outcome {
    Sent,
    /// Keep it and try later; the text says why, for Settings.
    Retry(String),
    /// Drop it; retrying can't help.
    Drop(String),
}

/// `status` is `None` when there was no reply at all (offline, timeout).
pub fn outcome(status: Option<u16>, body: &str) -> Outcome {
    match status {
        None => Outcome::Retry("Spoolman didn't answer. It'll be sent when it's reachable.".into()),
        Some(200..=299) => match parse_spool(body) {
            Ok(_) => Outcome::Sent,
            Err(e) => Outcome::Retry(e.to_string()),
        },
        Some(400) => Outcome::Drop("Spoolman refused the amount, so it wasn't recorded.".into()),
        Some(404) => Outcome::Drop("That spool is no longer in Spoolman. Link the slot to another spool.".into()),
        Some(s @ 500..=599) => Outcome::Retry(format!("Spoolman had a problem (error {s}). It'll try again later.")),
        Some(s) => Outcome::Retry(format!("Spoolman answered with code {s}. It'll try again later.")),
    }
}

/// True when the spool's used weight already includes this report: the
/// reply was lost after Spoolman applied it. `used_before` is the spool's
/// used weight read just before the first send.
pub fn already_applied(used_before: f64, grams: f64, used_now: f64) -> bool {
    if !(used_before.is_finite() && grams.is_finite() && used_now.is_finite()) {
        return false;
    }
    used_now + 0.05 >= used_before + grams
}

/// Reports older than this are dropped rather than sent weeks late.
pub const MAX_AGE_SECS: f64 = 14.0 * 24.0 * 3600.0;

#[cfg(test)]
mod tests {
    use super::*;

    const ONE: &str = r#"{"id":3,"filament":{"name":"PLA Basic","material":"PLA","vendor":{"name":"Bambu Lab"}},
        "used_weight":120.5,"remaining_weight":879.5,"archived":false}"#;

    #[test]
    fn reads_a_spool_list() {
        let list = parse_spool_list(&format!("[{ONE}, {{\"id\": 4}}]")).unwrap();
        assert_eq!(list.len(), 2);
        assert_eq!(list[0].label, "Bambu Lab PLA Basic");
        assert_eq!(list[0].used_weight, 120.5);
        assert_eq!(list[0].remaining_weight, Some(879.5));
        assert_eq!(list[1].label, "Spool 4");
        assert_eq!(list[1].used_weight, 0.0);
    }

    #[test]
    fn refuses_what_isnt_spoolman() {
        assert!(matches!(
            parse_spool_list("<html>Sign in to the Wi-Fi</html>"),
            Err(SpoolmanError::NotSpoolman(_))
        ));
        assert!(matches!(
            parse_spool_list("{\"detail\":\"Not Found\"}"),
            Err(SpoolmanError::NotSpoolman(_))
        ));
        assert!(matches!(parse_spool_list(""), Err(SpoolmanError::NotSpoolman(_))));
    }

    #[test]
    fn refuses_impossible_spools() {
        assert!(matches!(parse_spool(r#"{"id":-1}"#), Err(SpoolmanError::BadSpool(_))));
        assert!(matches!(
            parse_spool(r#"{"id":1,"used_weight":-5}"#),
            Err(SpoolmanError::BadSpool(_))
        ));
        assert!(matches!(
            parse_spool(r#"{"id":1,"remaining_weight":-0.1}"#),
            Err(SpoolmanError::BadSpool(_))
        ));
    }

    #[test]
    fn builds_the_use_request_with_weight_only() {
        let r = use_request(3, 12.345).unwrap();
        assert_eq!(r.method, "PUT");
        assert_eq!(r.path, "/api/v1/spool/3/use");
        let v: serde_json::Value = serde_json::from_str(&r.body).unwrap();
        assert_eq!(v["use_weight"], 12.35);
        assert!(v.get("use_length").is_none());
    }

    #[test]
    fn refuses_amounts_that_cant_be_right() {
        for g in [0.0, -3.0, f64::NAN, f64::INFINITY, 5000.5] {
            assert!(use_request(1, g).is_none(), "{g}");
        }
    }

    #[test]
    fn only_a_spool_reply_counts_as_sent() {
        assert_eq!(outcome(Some(200), ONE), Outcome::Sent);
        assert!(matches!(outcome(Some(200), "<html>portal</html>"), Outcome::Retry(_)));
        assert!(matches!(outcome(Some(204), ""), Outcome::Retry(_)));
    }

    #[test]
    fn offline_and_server_errors_are_kept() {
        assert!(matches!(outcome(None, ""), Outcome::Retry(_)));
        assert!(matches!(outcome(Some(502), "Bad gateway"), Outcome::Retry(_)));
        assert!(matches!(outcome(Some(503), ""), Outcome::Retry(_)));
        assert!(matches!(outcome(Some(301), ""), Outcome::Retry(_)));
    }

    #[test]
    fn refusals_are_dropped() {
        assert!(matches!(
            outcome(
                Some(400),
                r#"{"message":"Only specify either use_weight or use_length."}"#
            ),
            Outcome::Drop(_)
        ));
        assert!(matches!(outcome(Some(404), "{}"), Outcome::Drop(_)));
    }

    #[test]
    fn a_lost_reply_is_not_counted_twice() {
        // Used 120 g before; this report is 15 g.
        assert!(already_applied(120.0, 15.0, 135.0));
        assert!(already_applied(120.0, 15.0, 140.0), "a later print also applied");
        assert!(!already_applied(120.0, 15.0, 120.0), "never reached Spoolman");
        assert!(!already_applied(120.0, 15.0, f64::NAN));
        // Rounding to 2 places on the way out.
        assert!(already_applied(120.0, 12.345, 132.35));
    }
}
