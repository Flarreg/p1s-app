//! Thingiverse, through its official REST API at `api.thingiverse.com`.
//!
//! Auth is an App Token the person makes in Thingiverse's developer portal
//! and types into the app, sent as `Authorization: Bearer <token>`.
//! Endpoints used:
//! - `GET /search/{term}/?type=things&sort=relevant&page=&per_page=` →
//!   `{"total": n, "hits": [thing, …]}`
//! - `GET /popular?page=&per_page=` → `[thing, …]`
//! - `GET /things/{id}/files` → `[file, …]`
//! - `GET {file.download_url}` (redirects to the file itself)
//!
//! The JSON is read loosely: a missing or renamed field leaves that field
//! empty instead of failing the search.

use serde::Deserialize;
use serde_json::Value;

use crate::http::{escape, Request, Response, Transport};
use crate::{Error, RemoteFile, RemoteModel, Result};

pub const API: &str = "https://api.thingiverse.com";
/// A big model on a slow connection can take minutes; searches take seconds.
pub const DOWNLOAD_TIMEOUT_SECONDS: u32 = 10 * 60;
const SOURCE: &str = crate::sources::THINGIVERSE;

pub struct Thingiverse<'a> {
    pub transport: &'a dyn Transport,
    pub token: &'a str,
    /// Normally [`API`]; tests point it elsewhere.
    pub base: &'a str,
}

#[derive(Deserialize)]
struct Creator {
    #[serde(default)]
    name: Option<String>,
}

#[derive(Deserialize)]
struct Thing {
    id: u64,
    #[serde(default)]
    name: Option<String>,
    #[serde(default)]
    public_url: Option<String>,
    #[serde(default)]
    thumbnail: Option<String>,
    #[serde(default)]
    preview_image: Option<String>,
    #[serde(default)]
    creator: Option<Creator>,
    #[serde(default)]
    like_count: Option<u64>,
    #[serde(default)]
    license: Option<String>,
}

#[derive(Deserialize)]
struct File {
    id: u64,
    #[serde(default)]
    name: Option<String>,
    #[serde(default)]
    size: Option<u64>,
    #[serde(default)]
    download_url: Option<String>,
}

impl Thingiverse<'_> {
    fn get(&self, url: String) -> Result<Response> {
        self.get_with_timeout(url, Request::get("").timeout_seconds)
    }

    fn get_with_timeout(&self, url: String, timeout_seconds: u32) -> Result<Response> {
        if self.token.trim().is_empty() {
            return Err(Error::NeedsKey(SOURCE.into()));
        }
        let response = self
            .transport
            .send(&Request::get(url).bearer(self.token.trim()).timeout(timeout_seconds))
            .map_err(Error::Transport)?;
        match response.status {
            200..=299 => Ok(response),
            401 | 403 => Err(Error::Unauthorized(SOURCE.into())),
            429 => Err(Error::RateLimited(SOURCE.into())),
            404 => Err(Error::Http {
                status: 404,
                message: "Thingiverse has no such thing any more".into(),
            }),
            status => Err(Error::Http {
                status,
                message: format!("Thingiverse answered HTTP {status}"),
            }),
        }
    }

    fn json(&self, url: String) -> Result<Value> {
        let r = self.get(url)?;
        serde_json::from_slice(&r.body).map_err(|e| Error::BadResponse(format!("Thingiverse: {e}")))
    }

    /// Search things. `page` starts at 1.
    pub fn search(&self, query: &str, page: u32, per_page: u32) -> Result<Vec<RemoteModel>> {
        let q = query.trim();
        if q.is_empty() {
            return self.popular(page, per_page);
        }
        let v = self.json(format!(
            "{}/search/{}/?type=things&sort=relevant&page={}&per_page={}",
            self.base,
            escape(q),
            page.max(1),
            per_page.clamp(1, 100)
        ))?;
        Ok(things(v))
    }

    /// Popular things, for the feed before anyone searches.
    pub fn popular(&self, page: u32, per_page: u32) -> Result<Vec<RemoteModel>> {
        let v = self.json(format!(
            "{}/popular?page={}&per_page={}",
            self.base,
            page.max(1),
            per_page.clamp(1, 100)
        ))?;
        Ok(things(v))
    }

    pub fn files(&self, thing_id: &str) -> Result<Vec<RemoteFile>> {
        if thing_id.is_empty() || !thing_id.bytes().all(|b| b.is_ascii_digit()) {
            return Err(Error::Invalid(format!("not a Thingiverse id: {thing_id}")));
        }
        let v = self.json(format!("{}/things/{thing_id}/files", self.base))?;
        let list = match v {
            Value::Array(a) => a,
            _ => return Err(Error::BadResponse("Thingiverse: expected a list of files".into())),
        };
        Ok(list
            .into_iter()
            .filter_map(|f| serde_json::from_value::<File>(f).ok())
            .filter_map(|f| {
                let url = f.download_url.filter(|u| u.starts_with("https://"))?;
                let name = f.name.unwrap_or_else(|| format!("file-{}", f.id));
                Some(RemoteFile {
                    source_id: SOURCE.into(),
                    id: f.id.to_string(),
                    kind: crate::FileKind::from_name(&name),
                    name,
                    size: f.size,
                    download_url: url,
                })
            })
            .collect())
    }

    /// Download one file. Only Thingiverse's own API addresses get the token.
    pub fn download(&self, file: &RemoteFile) -> Result<Response> {
        if !file.download_url.starts_with(&format!("{}/", self.base)) {
            return Err(Error::Invalid("that file isn't on Thingiverse's API".into()));
        }
        let mut r = self.get_with_timeout(file.download_url.clone(), DOWNLOAD_TIMEOUT_SECONDS)?;
        r.headers.retain(|(k, _)| !k.eq_ignore_ascii_case("set-cookie"));
        Ok(r)
    }
}

fn things(v: Value) -> Vec<RemoteModel> {
    let list = match v {
        Value::Array(a) => a,
        Value::Object(mut o) => match o.remove("hits") {
            Some(Value::Array(a)) => a,
            _ => Vec::new(),
        },
        _ => Vec::new(),
    };
    list.into_iter()
        .filter_map(|t| serde_json::from_value::<Thing>(t).ok())
        .map(|t| RemoteModel {
            source_id: SOURCE.into(),
            id: t.id.to_string(),
            name: t.name.unwrap_or_else(|| format!("Thing {}", t.id)),
            creator: t.creator.and_then(|c| c.name),
            thumbnail_url: t.preview_image.or(t.thumbnail).filter(|u| u.starts_with("https://")),
            page_url: t
                .public_url
                .filter(|u| u.starts_with("https://"))
                .unwrap_or_else(|| format!("https://www.thingiverse.com/thing:{}", t.id)),
            likes: t.like_count,
            license: t.license,
        })
        .collect()
}
