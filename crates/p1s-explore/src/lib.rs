//! Find models on 3D printing sites and make them printable on a P1S.
//!
//! A P1S prints only sliced projects (`.gcode.3mf`). Most sites hand out STL
//! or unsliced 3MF, so this crate:
//! 1. searches sites with an official API ([`sources`], [`thingiverse`]) and
//!    lists the rest for the in-app browser;
//! 2. downloads a model's best file ([`files::pick_best`]) and unpacks ZIPs;
//! 3. sends anything unsliced to the person's own slice server
//!    ([`slicer`], the `p1s-slicer` program) and checks the result is for a
//!    P1S ([`prepare`]).
//!
//! It does no networking itself: the app passes in an [`http::Transport`].

pub mod files;
pub mod http;
pub mod pairing;
pub mod prepare;
pub mod slicer;
pub mod sources;
pub mod thingiverse;

pub use files::FileKind;
pub use prepare::{Prepared, Stage, Warning};
pub use sources::{Source, SourceKind};

use http::{Request, Transport};

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("no connection: {0}")]
    Transport(String),
    #[error("{message}")]
    Http { status: u16, message: String },
    #[error("add your {0} key in Explore settings first")]
    NeedsKey(String),
    #[error("{0} didn't accept the key. Check it in Explore settings")]
    Unauthorized(String),
    #[error("{0} is limiting requests right now. Try again in a minute")]
    RateLimited(String),
    #[error("unexpected answer from {0}")]
    BadResponse(String),
    #[error("{0} has no API here: browse it in the in-app browser and tap its Download button")]
    BrowserOnly(String),
    #[error("{file} is {kind} and needs slicing. Set up the slice server in Explore settings, or download a .gcode.3mf sliced for a P1S")]
    NeedsSlicer { file: String, kind: String },
    #[error("slice server: {0}")]
    Slicer(String),
    #[error("{0}")]
    NotPrintable(String),
    #[error("3MF: {0}")]
    ThreeMf(#[from] threemf::Error),
    #[error("{0}")]
    Invalid(String),
}

pub type Result<T> = std::result::Result<T, Error>;

/// One model in search results.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RemoteModel {
    pub source_id: String,
    /// The site's own id.
    pub id: String,
    pub name: String,
    pub creator: Option<String>,
    pub thumbnail_url: Option<String>,
    pub page_url: String,
    pub likes: Option<u64>,
    pub license: Option<String>,
}

/// One downloadable file of a model.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RemoteFile {
    pub source_id: String,
    pub id: String,
    pub name: String,
    pub size: Option<u64>,
    pub download_url: String,
    pub kind: FileKind,
}

/// The person's keys and slice server. Keep the secrets in the Keychain.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Config {
    pub thingiverse_token: Option<String>,
    pub slicer_url: Option<String>,
    pub slicer_token: Option<String>,
    /// Purge planning for the slice server, as query parameters
    /// (`flush=…&into=…`), or `None` to leave the slicer's defaults.
    pub purge_query: Option<String>,
}

impl Config {
    fn key(&self, source: &str) -> &str {
        match source {
            sources::THINGIVERSE => self.thingiverse_token.as_deref().unwrap_or(""),
            _ => "",
        }
    }
}

/// Largest download we'll take, so a wrong link can't fill the iPad.
pub const MAX_DOWNLOAD: usize = 500 * 1024 * 1024;

pub struct Explore<'a> {
    pub transport: &'a dyn Transport,
    pub config: &'a Config,
    /// Normally [`thingiverse::API`].
    pub thingiverse_base: &'a str,
}

impl<'a> Explore<'a> {
    pub fn new(transport: &'a dyn Transport, config: &'a Config) -> Self {
        Self {
            transport,
            config,
            thingiverse_base: thingiverse::API,
        }
    }

    fn thingiverse(&self) -> thingiverse::Thingiverse<'_> {
        thingiverse::Thingiverse {
            transport: self.transport,
            token: self.config.key(sources::THINGIVERSE),
            base: self.thingiverse_base,
        }
    }

    fn api_source(&self, id: &str) -> Result<&'static Source> {
        let s = sources::get(id).ok_or_else(|| Error::Invalid(format!("unknown site {id}")))?;
        if s.kind != SourceKind::Api {
            return Err(Error::BrowserOnly(s.name.into()));
        }
        Ok(s)
    }

    fn slicer(&self) -> Option<slicer::SliceServer<'_>> {
        let url = self.config.slicer_url.as_deref().filter(|u| !u.trim().is_empty())?;
        Some(slicer::SliceServer {
            transport: self.transport,
            url,
            token: self.config.slicer_token.as_deref().unwrap_or(""),
            extra_query: self.config.purge_query.as_deref().unwrap_or(""),
        })
    }

    /// Search an API site. An empty query gives that site's popular models.
    pub fn search(&self, source_id: &str, query: &str, page: u32) -> Result<Vec<RemoteModel>> {
        let source = self.api_source(source_id)?;
        match source.id {
            sources::THINGIVERSE => self.thingiverse().search(query, page, 30),
            _ => Err(Error::BrowserOnly(source.name.into())),
        }
    }

    pub fn files(&self, model: &RemoteModel) -> Result<Vec<RemoteFile>> {
        let source = self.api_source(&model.source_id)?;
        match source.id {
            sources::THINGIVERSE => self.thingiverse().files(&model.id),
            _ => Err(Error::BrowserOnly(source.name.into())),
        }
    }

    /// Download one file; returns its name (from the server if it sent one).
    pub fn download(&self, file: &RemoteFile) -> Result<(String, Vec<u8>)> {
        let source = self.api_source(&file.source_id)?;
        let r = match source.id {
            sources::THINGIVERSE => self.thingiverse().download(file)?,
            _ => return Err(Error::BrowserOnly(source.name.into())),
        };
        if r.body.len() > MAX_DOWNLOAD {
            return Err(Error::NotPrintable(format!("{} is too big for the iPad", file.name)));
        }
        if r.body.is_empty() {
            return Err(Error::BadResponse(format!("{}: the download was empty", source.name)));
        }
        let name = r
            .file_name()
            .filter(|n| FileKind::from_name(n) != FileKind::Other)
            .or_else(|| http::safe_file_name(&file.name))
            .unwrap_or_else(|| "model.stl".into());
        Ok((name, r.body))
    }

    /// Everything behind the Print button for a search result: pick a file
    /// (or use `file`), download it, unpack, slice if needed, check printer.
    pub fn get_printable(
        &self,
        model: &RemoteModel,
        file: Option<&RemoteFile>,
        stage: &mut dyn FnMut(Stage),
    ) -> Result<Prepared> {
        let chosen;
        let file = match file {
            Some(f) => f,
            None => {
                let files = self.files(model)?;
                chosen = files::pick_best(&files, |f| f.name.as_str())
                    .cloned()
                    .ok_or_else(|| Error::NotPrintable(format!("{} has no STL or 3MF to download", model.name)))?;
                &chosen
            }
        };
        stage(Stage::Downloading);
        let (name, bytes) = self.download(file)?;
        let mut prepared = self.prepare_download(&name, bytes, stage)?;
        if prepared.name == "Model" || prepared.name.len() < 3 {
            prepared.name = model.name.clone();
        }
        Ok(prepared)
    }

    /// A file the person downloaded in the in-app browser.
    pub fn prepare_download(&self, name: &str, bytes: Vec<u8>, stage: &mut dyn FnMut(Stage)) -> Result<Prepared> {
        if bytes.len() > MAX_DOWNLOAD {
            return Err(Error::NotPrintable(format!("{name} is too big for the iPad")));
        }
        let name = http::safe_file_name(name).unwrap_or_else(|| "model".into());
        let slicer = self.slicer();
        prepare::prepare(&name, bytes, slicer.as_ref(), stage)
    }

    /// Is the slice server reachable, and does it take meshes?
    pub fn slicer_health(&self) -> Result<slicer::Health> {
        self.slicer()
            .ok_or_else(|| Error::Invalid("no slice server set up".into()))?
            .health()
    }
}

/// For apps that want to fetch a thumbnail through the same transport.
pub fn get(transport: &dyn Transport, url: &str) -> Result<Vec<u8>> {
    let r = transport.send(&Request::get(url)).map_err(Error::Transport)?;
    if !r.ok() {
        return Err(Error::Http {
            status: r.status,
            message: format!("HTTP {}", r.status),
        });
    }
    Ok(r.body)
}

#[cfg(test)]
mod tests;
