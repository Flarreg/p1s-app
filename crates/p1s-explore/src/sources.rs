//! The sites the Explore tab knows about.
//!
//! Two kinds:
//! - [`SourceKind::Api`]: an official, documented API. The app searches it
//!   directly and downloads files itself. Needs a key the person creates on
//!   that site and types into the app.
//! - [`SourceKind::Browser`]: no public API, or terms that forbid automated
//!   access (MakerWorld, Printables, …). The app opens the site in a browser
//!   inside the app; the person browses and taps the site's own Download
//!   button, and the app takes the file from there. The app never scrapes
//!   these sites and never sees the person's password for them.

use crate::http::escape;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SourceKind {
    Api,
    Browser,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Source {
    /// Stable id, stored with saved models.
    pub id: &'static str,
    pub name: &'static str,
    pub kind: SourceKind,
    pub home_url: &'static str,
    /// Search page, with `{q}` for the escaped query. `None`: open the home page.
    pub search_url: Option<&'static str>,
    /// What the site's downloads usually are, for the app to say up front.
    pub usual_files: &'static str,
    /// The site needs the person's own key for the API.
    pub needs_key: bool,
    /// Where to get that key, in a sentence.
    pub key_help: Option<&'static str>,
}

impl Source {
    /// The page to open for `query` (the home page when the query is empty
    /// or the site has no search URL).
    pub fn browse_url(&self, query: &str) -> String {
        let q = query.trim();
        match self.search_url {
            Some(t) if !q.is_empty() => t.replace("{q}", &escape(q)),
            _ => self.home_url.to_string(),
        }
    }

    /// Whether a page address belongs to this site (for labelling downloads).
    pub fn owns_url(&self, url: &str) -> bool {
        let host = host_of(url);
        let home = host_of(self.home_url);
        let bare = |h: &str| h.strip_prefix("www.").unwrap_or(h).to_string();
        let (host, home) = (bare(&host), bare(&home));
        !host.is_empty() && (host == home || host.ends_with(&format!(".{home}")))
    }
}

fn host_of(url: &str) -> String {
    let rest = url.split_once("://").map_or(url, |(_, r)| r);
    let host = rest.split(['/', '?', '#']).next().unwrap_or("");
    let host = host.rsplit('@').next().unwrap_or(host);
    host.split(':').next().unwrap_or("").to_ascii_lowercase()
}

pub const THINGIVERSE: &str = "thingiverse";

/// Every site, API sources first. Search URLs follow each site's own search
/// page as of December 2026; a site that changes its URLs just opens on a
/// different page.
pub fn all() -> &'static [Source] {
    use SourceKind::*;
    const SOURCES: &[Source] = &[
        Source {
            id: THINGIVERSE,
            name: "Thingiverse",
            kind: Api,
            home_url: "https://www.thingiverse.com/",
            search_url: Some("https://www.thingiverse.com/search?q={q}&type=things"),
            usual_files: "STL, sometimes 3MF",
            needs_key: true,
            key_help: Some("Sign in at thingiverse.com, open Developers, create a Web App, and copy its App Token."),
        },
        Source {
            id: "makerworld",
            name: "MakerWorld",
            kind: Browser,
            home_url: "https://makerworld.com/en",
            search_url: Some("https://makerworld.com/en/search/models?keyword={q}"),
            usual_files: "3MF projects with Bambu print profiles",
            needs_key: false,
            key_help: None,
        },
        Source {
            id: "printables",
            name: "Printables",
            kind: Browser,
            home_url: "https://www.printables.com/",
            search_url: Some("https://www.printables.com/search/models?q={q}"),
            usual_files: "STL and 3MF",
            needs_key: false,
            key_help: None,
        },
        Source {
            id: "thangs",
            name: "Thangs",
            kind: Browser,
            home_url: "https://thangs.com/",
            search_url: Some("https://thangs.com/search/{q}?scope=all"),
            usual_files: "STL and 3MF",
            needs_key: false,
            key_help: None,
        },
        Source {
            id: "cults3d",
            name: "Cults3D",
            kind: Browser,
            home_url: "https://cults3d.com/en",
            search_url: Some("https://cults3d.com/en/search?q={q}"),
            usual_files: "STL, often in a ZIP",
            needs_key: false,
            key_help: None,
        },
        Source {
            id: "myminifactory",
            name: "MyMiniFactory",
            kind: Browser,
            home_url: "https://www.myminifactory.com/",
            search_url: Some("https://www.myminifactory.com/search/?query={q}"),
            usual_files: "STL, often in a ZIP",
            needs_key: false,
            key_help: None,
        },
        Source {
            id: "crealitycloud",
            name: "Creality Cloud",
            kind: Browser,
            home_url: "https://www.crealitycloud.com/",
            search_url: None,
            usual_files: "STL and 3MF",
            needs_key: false,
            key_help: None,
        },
        Source {
            id: "grabcad",
            name: "GrabCAD",
            kind: Browser,
            home_url: "https://grabcad.com/library",
            search_url: Some("https://grabcad.com/library?query={q}"),
            usual_files: "STEP and STL, often in a ZIP",
            needs_key: false,
            key_help: None,
        },
        Source {
            id: "cgtrader",
            name: "CGTrader",
            kind: Browser,
            home_url: "https://www.cgtrader.com/3d-print-models",
            search_url: Some("https://www.cgtrader.com/3d-print-models?keywords={q}"),
            usual_files: "STL, often in a ZIP",
            needs_key: false,
            key_help: None,
        },
        Source {
            id: "sketchfab",
            name: "Sketchfab",
            kind: Browser,
            home_url: "https://sketchfab.com/3d-models/categories/3d-printable",
            search_url: Some("https://sketchfab.com/search?q={q}&type=models&features=downloadable"),
            usual_files: "glTF and OBJ; only the STL or OBJ downloads can be sliced",
            needs_key: false,
            key_help: None,
        },
        Source {
            id: "yeggi",
            name: "Yeggi",
            kind: Browser,
            home_url: "https://www.yeggi.com/",
            search_url: Some("https://www.yeggi.com/q/{q}/"),
            usual_files: "a search across other sites; downloads happen on those sites",
            needs_key: false,
            key_help: None,
        },
        Source {
            id: "stlfinder",
            name: "STLFinder",
            kind: Browser,
            home_url: "https://www.stlfinder.com/",
            search_url: Some("https://www.stlfinder.com/3dmodels/{q}/"),
            usual_files: "a search across other sites; downloads happen on those sites",
            needs_key: false,
            key_help: None,
        },
    ];
    SOURCES
}

pub fn get(id: &str) -> Option<&'static Source> {
    all().iter().find(|s| s.id == id)
}

/// The site a page address belongs to, for downloads from the in-app browser.
pub fn for_url(url: &str) -> Option<&'static Source> {
    all().iter().find(|s| s.owns_url(url))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn twelve_sites_with_unique_ids() {
        let ids: std::collections::HashSet<_> = all().iter().map(|s| s.id).collect();
        assert_eq!(ids.len(), all().len());
        assert!(all().len() >= 12);
        for s in all() {
            assert!(s.home_url.starts_with("https://"), "{}", s.id);
            if let Some(t) = s.search_url {
                assert!(t.starts_with("https://") && t.contains("{q}"), "{}", s.id);
            }
            assert_eq!(s.needs_key, s.key_help.is_some(), "{}", s.id);
        }
    }

    #[test]
    fn search_urls() {
        let mw = get("makerworld").unwrap();
        assert_eq!(
            mw.browse_url("cable clip"),
            "https://makerworld.com/en/search/models?keyword=cable%20clip"
        );
        assert_eq!(mw.browse_url("  "), "https://makerworld.com/en");
        assert_eq!(
            get("crealitycloud").unwrap().browse_url("x"),
            "https://www.crealitycloud.com/"
        );
    }

    #[test]
    fn labels_pages_by_site() {
        assert_eq!(
            for_url("https://makerworld.com/en/models/123").unwrap().id,
            "makerworld"
        );
        assert_eq!(for_url("https://media.printables.com/x.stl").unwrap().id, "printables");
        assert_eq!(for_url("https://www.thingiverse.com/thing:1").unwrap().id, THINGIVERSE);
        assert!(for_url("https://evil-makerworld.com/x").is_none());
        assert!(for_url("https://makerworld.com.evil.net/x").is_none());
        assert!(for_url("https://user@makerworld.com.evil.net/").is_none());
    }
}
