//! The HTTP the crate needs, without an HTTP client.
//!
//! The app hands in a [`Transport`]: on the iPad it is `URLSession`, in tests
//! it is a fake that never touches the network. Everything here is
//! synchronous; call it from a thread that may block.

use std::fmt;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Method {
    Get,
    Post,
}

impl fmt::Display for Method {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Method::Get => "GET",
            Method::Post => "POST",
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Request {
    pub method: Method,
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
    /// Give up after this long. Slicing takes minutes, a search seconds.
    pub timeout_seconds: u32,
}

impl Request {
    pub fn get(url: impl Into<String>) -> Self {
        Self {
            method: Method::Get,
            url: url.into(),
            headers: Vec::new(),
            body: Vec::new(),
            timeout_seconds: 30,
        }
    }

    pub fn post(url: impl Into<String>, body: Vec<u8>) -> Self {
        Self {
            method: Method::Post,
            body,
            ..Self::get(url)
        }
    }

    pub fn header(mut self, name: &str, value: impl Into<String>) -> Self {
        self.headers.push((name.into(), value.into()));
        self
    }

    pub fn timeout(mut self, seconds: u32) -> Self {
        self.timeout_seconds = seconds;
        self
    }

    pub fn bearer(self, token: &str) -> Self {
        self.header("Authorization", format!("Bearer {token}"))
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Response {
    pub status: u16,
    /// Header names in lower case.
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

impl Response {
    pub fn header(&self, name: &str) -> Option<&str> {
        let name = name.to_ascii_lowercase();
        self.headers
            .iter()
            .find(|(k, _)| k.to_ascii_lowercase() == name)
            .map(|(_, v)| v.as_str())
    }

    pub fn ok(&self) -> bool {
        (200..300).contains(&self.status)
    }

    /// File name from `Content-Disposition`, if the server sent one, cut to
    /// its last path part so a server can't name a file `../../x.stl`.
    pub fn file_name(&self) -> Option<String> {
        safe_file_name(&content_disposition_name(self.header("content-disposition")?)?)
    }
}

/// Sends one request and returns the whole response. Redirects are followed.
/// An `Err` means no response at all (offline, DNS, TLS, timeout).
pub trait Transport: Send + Sync {
    fn send(&self, request: &Request) -> Result<Response, String>;
}

/// Query-string escaping (RFC 3986 unreserved characters stay as they are).
pub fn escape(s: &str) -> String {
    use percent_encoding::{utf8_percent_encode, AsciiSet, NON_ALPHANUMERIC};
    const SET: &AsciiSet = &NON_ALPHANUMERIC.remove(b'-').remove(b'.').remove(b'_').remove(b'~');
    utf8_percent_encode(s, SET).to_string()
}

/// The last path part of `name`, without control characters or leading dots,
/// at most 120 characters. `None` if nothing usable is left. A long name is
/// cut in its stem, so the extension that says what the file is survives.
pub fn safe_file_name(name: &str) -> Option<String> {
    const MAX: usize = 120;
    let last = name.rsplit(['/', '\\']).next().unwrap_or(name);
    let clean: String = last.chars().filter(|c| !c.is_control()).collect();
    let clean = clean.trim().trim_start_matches('.').trim();
    if clean.is_empty() {
        return None;
    }
    if clean.chars().count() <= MAX {
        return Some(clean.to_string());
    }
    match clean.rsplit_once('.') {
        Some((stem, ext)) if !stem.is_empty() && (1..=10).contains(&ext.chars().count()) => {
            let keep = MAX - 1 - ext.chars().count();
            Some(format!(
                "{}.{ext}",
                stem.chars().take(keep).collect::<String>().trim_end()
            ))
        }
        _ => Some(clean.chars().take(MAX).collect()),
    }
}

fn content_disposition_name(value: &str) -> Option<String> {
    // Prefer RFC 5987 `filename*=UTF-8''...`, then plain `filename=`.
    let mut plain = None;
    for part in value.split(';').map(str::trim) {
        let Some((key, val)) = part.split_once('=') else {
            continue;
        };
        let key = key.trim().to_ascii_lowercase();
        let val = val.trim().trim_matches('"');
        if key == "filename*" {
            let encoded = val.rsplit("''").next().unwrap_or(val);
            if let Ok(s) = percent_encoding::percent_decode_str(encoded).decode_utf8() {
                if !s.is_empty() {
                    return Some(s.into_owned());
                }
            }
        } else if key == "filename" && !val.is_empty() {
            plain = Some(val.to_string());
        }
    }
    plain
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn escapes_queries() {
        assert_eq!(escape("cable clip & hook"), "cable%20clip%20%26%20hook");
        assert_eq!(escape("v1.2_a-b~"), "v1.2_a-b~");
    }

    #[test]
    fn reads_download_names() {
        let r = |v: &str| Response {
            status: 200,
            headers: vec![("Content-Disposition".into(), v.into())],
            body: vec![],
        };
        assert_eq!(
            r(r#"attachment; filename="clip.stl""#).file_name().as_deref(),
            Some("clip.stl")
        );
        assert_eq!(
            r("attachment; filename=\"x.3mf\"; filename*=UTF-8''W%C3%BCrfel.3mf")
                .file_name()
                .as_deref(),
            Some("Würfel.3mf")
        );
        assert_eq!(r("inline").file_name(), None);
        assert_eq!(
            r(r#"attachment; filename="../../etc/passwd.stl""#)
                .file_name()
                .as_deref(),
            Some("passwd.stl")
        );
        assert_eq!(
            r(r#"attachment; filename="C:\\Users\\x\\part.3mf""#)
                .file_name()
                .as_deref(),
            Some("part.3mf")
        );
        assert_eq!(r(r#"attachment; filename="..""#).file_name(), None);
        assert_eq!(
            r("attachment; filename=\"a\tb.stl\"").file_name().as_deref(),
            Some("ab.stl")
        );
    }

    #[test]
    fn caps_long_names() {
        let long = format!("{}.stl", "x".repeat(300));
        let name = safe_file_name(&long).unwrap();
        assert_eq!(name.chars().count(), 120);
        // The extension says what the file is; cutting it off broke format detection.
        assert!(name.ends_with(".stl"), "{name}");
        let no_ext = "y".repeat(300);
        assert_eq!(safe_file_name(&no_ext).unwrap().chars().count(), 120);
    }
}
