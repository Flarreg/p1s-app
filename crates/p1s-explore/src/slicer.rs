//! Client for `p1s-slicer`, the slice server that runs on the person's own
//! computer and turns STL / unsliced 3MF files into P1S-ready `.gcode.3mf`.
//!
//! Protocol (HTTP/1.1 on the local network; every request carries
//! `Authorization: Bearer <token>`, the token the server prints at start):
//! - `GET  /v1/health` → `200 {"ok":true,"slicer":"…","mesh_profiles":bool,"version":"…"}`
//! - `POST /v1/slice?name=<file name>` with the file as the body →
//!   `200` and the sliced `.gcode.3mf` as the body, or an error status with
//!   `{"error":"…"}`.

use serde::{Deserialize, Serialize};

use crate::http::{escape, Request, Transport};
use crate::{Error, Result};

pub const HEALTH_PATH: &str = "/v1/health";
pub const SLICE_PATH: &str = "/v1/slice";
/// The default port, picked to be unlikely to clash with anything common.
pub const DEFAULT_PORT: u16 = 8765;
/// Slicing a big model can take minutes on a slow computer.
pub const SLICE_TIMEOUT_SECONDS: u32 = 15 * 60;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Health {
    pub ok: bool,
    /// The slicer program, e.g. "OrcaSlicer".
    pub slicer: String,
    /// The server has printer, process and filament profiles for meshes.
    /// Without them it can only slice 3MF projects that carry their own.
    pub mesh_profiles: bool,
    pub version: String,
    /// `p1s-server` 2 and later: the computer's name.
    #[serde(default)]
    pub name: String,
    /// `p1s-server` 2 and later: it analyses camera frames for failure
    /// detection.
    #[serde(default)]
    pub detect: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ErrorBody {
    pub error: String,
}

pub struct SliceServer<'a> {
    pub transport: &'a dyn Transport,
    /// e.g. `http://192.168.1.20:8765`
    pub url: &'a str,
    pub token: &'a str,
    /// Added to every slice request (purge planning), already escaped;
    /// empty for none.
    pub extra_query: &'a str,
}

/// Check and normalise a server address the person typed. Accepts
/// `host`, `host:port`, or a full `http(s)://host:port` URL.
pub fn normalize_url(input: &str) -> Result<String> {
    let s = input.trim().trim_end_matches('/');
    if s.is_empty() {
        return Err(Error::Invalid("type the slice server's address".into()));
    }
    let with_scheme = if s.contains("://") {
        s.to_string()
    } else {
        format!("http://{s}")
    };
    let (scheme, rest) = with_scheme.split_once("://").unwrap();
    if scheme != "http" && scheme != "https" {
        return Err(Error::Invalid("the address must start with http:// or https://".into()));
    }
    if rest.is_empty() || rest.contains(['/', '?', '#', '@', ' ']) {
        return Err(Error::Invalid(
            "type just the computer's address and port, like 192.168.1.20:8765".into(),
        ));
    }
    let has_port = rest.rsplit_once(':').is_some_and(|(_, p)| p.parse::<u16>().is_ok());
    Ok(if has_port {
        format!("{scheme}://{rest}")
    } else {
        format!("{scheme}://{rest}:{DEFAULT_PORT}")
    })
}

impl SliceServer<'_> {
    fn check(&self, r: &crate::http::Response) -> Result<()> {
        match r.status {
            200..=299 => Ok(()),
            401 | 403 => Err(Error::Slicer(
                "the slice server refused the token. Copy it again from the computer running p1s-slicer".into(),
            )),
            status => {
                let message = serde_json::from_slice::<ErrorBody>(&r.body)
                    .map(|b| b.error)
                    .unwrap_or_else(|_| format!("HTTP {status}"));
                Err(Error::Slicer(message))
            }
        }
    }

    pub fn health(&self) -> Result<Health> {
        let url = format!("{}{HEALTH_PATH}", normalize_url(self.url)?);
        let r = self
            .transport
            .send(&Request::get(url).bearer(self.token.trim()).timeout(10))
            .map_err(|e| Error::Slicer(format!("can't reach the slice server: {e}")))?;
        self.check(&r)?;
        serde_json::from_slice(&r.body).map_err(|e| Error::BadResponse(format!("slice server: {e}")))
    }

    /// Slice one file. Returns the `.gcode.3mf`.
    pub fn slice(&self, name: &str, bytes: Vec<u8>) -> Result<Vec<u8>> {
        self.slice_with(name, bytes, self.extra_query)
    }

    /// Slice with extra query parameters (purge planning: `flush`, `into`),
    /// already escaped and joined with `&`, or empty.
    pub fn slice_with(&self, name: &str, bytes: Vec<u8>, extra_query: &str) -> Result<Vec<u8>> {
        let mut url = format!("{}{SLICE_PATH}?name={}", normalize_url(self.url)?, escape(name));
        if !extra_query.is_empty() {
            url.push('&');
            url.push_str(extra_query);
        }
        let r = self
            .transport
            .send(
                &Request::post(url, bytes)
                    .bearer(self.token.trim())
                    .header("Content-Type", "application/octet-stream")
                    .timeout(SLICE_TIMEOUT_SECONDS),
            )
            .map_err(|e| Error::Slicer(format!("can't reach the slice server: {e}")))?;
        self.check(&r)?;
        Ok(r.body)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalises_addresses() {
        assert_eq!(normalize_url("192.168.1.20").unwrap(), "http://192.168.1.20:8765");
        assert_eq!(normalize_url("pc.local:9000/").unwrap(), "http://pc.local:9000");
        assert_eq!(
            normalize_url("https://deck.local:8765").unwrap(),
            "https://deck.local:8765"
        );
        assert!(normalize_url("ftp://x").is_err());
        assert!(normalize_url("http://x/y").is_err());
        assert!(normalize_url("http://a@b").is_err());
        assert!(normalize_url(" ").is_err());
    }
}
