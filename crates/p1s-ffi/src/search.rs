//! One search for every screen: typo-tolerant matching, `key: value`
//! filters typed in the text (`in: Settings`, `type: STL`,
//! `material: PETG`, `date: last week`), and "related to this".
//!
//! The app turns recognised filters into removable chips; this module only
//! parses and ranks, so it's the same everywhere and tested here.

/// A filter typed as `key: value`.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SearchFilter {
    pub key: String,
    pub value: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ParsedSearch {
    /// Plain words, lower-cased.
    pub terms: Vec<String>,
    /// Filters whose key the screen knows, in the order typed.
    pub filters: Vec<SearchFilter>,
}

/// Something a screen can find.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SearchItem {
    pub id: String,
    pub title: String,
    /// Extra words that should find it (synonyms, the setting's
    /// explanation, file type…).
    pub keywords: Vec<String>,
    /// Where it lives, for grouping and `in:` ("Settings > Network").
    pub section: String,
    /// Facets for filters: ("type", "stl"), ("material", "petg"), …
    pub facets: Vec<SearchFilter>,
    /// Seconds since 1970, for `date:`; 0 when it has none.
    pub date_unix: i64,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SearchHit {
    pub id: String,
    pub section: String,
    pub score: f64,
}

/// Split the text into words and the filters this screen understands.
/// `keys` lists the filter keys the screen supports (`in`, `type`, …);
/// anything else stays a plain word, so a colon in a name still searches.
#[uniffi::export]
pub fn parse_search(text: String, keys: Vec<String>) -> ParsedSearch {
    let keys: Vec<String> = keys.iter().map(|k| k.to_lowercase()).collect();
    let mut terms = Vec::new();
    let mut filters: Vec<SearchFilter> = Vec::new();
    let lower = text.to_lowercase();
    let mut rest = lower.as_str();
    while !rest.trim().is_empty() {
        rest = rest.trim_start();
        // key: value, where the value may be "quoted", or run to the next
        // known key.
        let key_here = keys.iter().find(|k| {
            rest.strip_prefix(k.as_str())
                .is_some_and(|after| after.trim_start().starts_with(':'))
        });
        if let Some(k) = key_here {
            let after = rest[k.len()..].trim_start()[1..].trim_start();
            let (value, remainder) = if let Some(q) = after.strip_prefix('"') {
                match q.find('"') {
                    Some(end) => (&q[..end], &q[end + 1..]),
                    None => (q, ""),
                }
            } else {
                // Up to the next "key:" or the end; `in:` values like
                // "settings > network" have spaces.
                let next = keys
                    .iter()
                    .filter_map(|k2| find_key(after, k2))
                    .min()
                    .unwrap_or(after.len());
                let multiword = k == "in" || k == "date";
                if multiword {
                    (&after[..next], &after[next..])
                } else {
                    let end = after.find(char::is_whitespace).unwrap_or(after.len()).min(next);
                    (&after[..end], &after[end..])
                }
            };
            let value = value.trim().to_string();
            if !value.is_empty() {
                filters.push(SearchFilter { key: k.clone(), value });
            }
            rest = remainder;
        } else {
            let end = rest.find(char::is_whitespace).unwrap_or(rest.len());
            let word = rest[..end].trim_matches(|c: char| !c.is_alphanumeric() && c != '.' && c != '-');
            if !word.is_empty() {
                terms.push(word.to_string());
            }
            rest = &rest[end..];
        }
    }
    ParsedSearch { terms, filters }
}

/// Byte offset where `key:` starts as its own word in `s`.
fn find_key(s: &str, key: &str) -> Option<usize> {
    let mut from = 0;
    while let Some(i) = s[from..].find(key) {
        let at = from + i;
        let before_ok = at == 0 || s[..at].ends_with(char::is_whitespace);
        let after_ok = s[at + key.len()..].trim_start().starts_with(':');
        if before_ok && after_ok {
            return Some(at);
        }
        from = at + key.len();
    }
    None
}

/// How well `term` matches `word`: 1.0 for equal, a little less for a
/// prefix, less again for one or two typos. `None` when it doesn't.
fn word_score(term: &str, word: &str) -> Option<f64> {
    if term.is_empty() {
        return None;
    }
    if word == term {
        return Some(1.0);
    }
    if word.starts_with(term) {
        return Some(0.9 - 0.1 * ((word.len() - term.len()) as f64 / word.len().max(1) as f64));
    }
    if term.chars().count() >= 4 && word.contains(term) {
        return Some(0.7);
    }
    // Typos: compare with the start of the word as long as the term.
    let t: Vec<char> = term.chars().collect();
    let w: Vec<char> = word.chars().take(t.len() + 1).collect();
    let allowed = match t.len() {
        0..=3 => 0,
        4..=6 => 1,
        _ => 2,
    };
    if allowed == 0 {
        return None;
    }
    let d = damerau(&t, &w[..w.len().min(t.len())]).min(damerau(&t, &w));
    (d <= allowed).then_some(0.6 - 0.1 * d as f64)
}

/// Optimal string alignment distance (a swap of neighbours counts as one).
fn damerau(a: &[char], b: &[char]) -> usize {
    let (n, m) = (a.len(), b.len());
    let mut d = vec![vec![0usize; m + 1]; n + 1];
    for (i, row) in d.iter_mut().enumerate() {
        row[0] = i;
    }
    for (j, cell) in d[0].iter_mut().enumerate() {
        *cell = j;
    }
    for i in 1..=n {
        for j in 1..=m {
            let cost = usize::from(a[i - 1] != b[j - 1]);
            d[i][j] = (d[i - 1][j] + 1).min(d[i][j - 1] + 1).min(d[i - 1][j - 1] + cost);
            if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                d[i][j] = d[i][j].min(d[i - 2][j - 2] + 1);
            }
        }
    }
    d[n][m]
}

fn words(s: &str) -> impl Iterator<Item = String> + '_ {
    s.split(|c: char| !c.is_alphanumeric() && c != '.')
        .filter(|w| !w.is_empty())
        .map(str::to_lowercase)
}

/// How far back a `date:` value reaches, in seconds. `None` when it isn't a
/// period the search knows.
fn date_window(value: &str) -> Option<i64> {
    const DAY: i64 = 86_400;
    Some(match value.trim() {
        "today" => DAY,
        "yesterday" => 2 * DAY,
        "this week" | "last week" | "week" | "7 days" => 7 * DAY,
        "this month" | "last month" | "month" | "30 days" => 30 * DAY,
        "this year" | "last year" | "year" => 365 * DAY,
        _ => return None,
    })
}

/// Rank items for a search. Every plain word has to match something (the
/// title, a keyword or the section); filters must all hold. Results come
/// back best first.
#[uniffi::export]
pub fn search_items(query: ParsedSearch, items: Vec<SearchItem>, now_unix: i64) -> Vec<SearchHit> {
    let mut hits = Vec::new();
    'items: for item in &items {
        for f in &query.filters {
            let ok = match f.key.as_str() {
                "in" => {
                    let want: Vec<String> = f.value.split('>').map(|p| p.trim().to_lowercase()).collect();
                    let have: Vec<String> = item.section.split('>').map(|p| p.trim().to_lowercase()).collect();
                    want.iter().enumerate().all(|(i, w)| {
                        have.get(i)
                            .is_some_and(|h| h.starts_with(w.as_str()) || word_score(w, h).is_some())
                    })
                }
                "date" => match date_window(&f.value) {
                    Some(window) => item.date_unix > 0 && now_unix - item.date_unix <= window,
                    None => true,
                },
                key => item.facets.iter().any(|fa| {
                    fa.key == key
                        && (fa.value.eq_ignore_ascii_case(&f.value)
                            || word_score(&f.value, &fa.value.to_lowercase()).is_some())
                }),
            };
            if !ok {
                continue 'items;
            }
        }
        if query.terms.is_empty() {
            hits.push(SearchHit {
                id: item.id.clone(),
                section: item.section.clone(),
                score: 0.0,
            });
            continue;
        }
        let title: Vec<String> = words(&item.title).collect();
        let extra: Vec<String> = item
            .keywords
            .iter()
            .flat_map(|k| words(k).collect::<Vec<_>>())
            .chain(words(&item.section))
            .collect();
        let mut total = 0.0;
        for term in &query.terms {
            let in_title = title
                .iter()
                .filter_map(|w| word_score(term, w))
                .fold(None, |a: Option<f64>, s| Some(a.map_or(s, |a| a.max(s))));
            let in_extra = extra
                .iter()
                .filter_map(|w| word_score(term, w))
                .fold(None, |a: Option<f64>, s| Some(a.map_or(s, |a| a.max(s))));
            match (in_title, in_extra) {
                (Some(t), _) => total += 1.0 + t,
                (None, Some(e)) => total += e * 0.8,
                (None, None) => continue 'items,
            }
        }
        // A title that starts with the first word reads as the best match.
        if title.first().is_some_and(|w| w.starts_with(query.terms[0].as_str())) {
            total += 0.5;
        }
        hits.push(SearchHit {
            id: item.id.clone(),
            section: item.section.clone(),
            score: total,
        });
    }
    hits.sort_by(|a, b| {
        b.score
            .partial_cmp(&a.score)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then_with(|| a.id.cmp(&b.id))
    });
    hits
}

/// Items like this one: same section or facets, shared title and keyword
/// words. The item itself is left out.
#[uniffi::export]
pub fn related_items(to: SearchItem, items: Vec<SearchItem>, limit: u32) -> Vec<SearchHit> {
    let mine: std::collections::HashSet<String> = words(&to.title)
        .chain(to.keywords.iter().flat_map(|k| words(k).collect::<Vec<_>>()))
        .filter(|w| w.len() > 2)
        .collect();
    let mut hits: Vec<SearchHit> = items
        .iter()
        .filter(|i| i.id != to.id)
        .filter_map(|i| {
            let theirs: std::collections::HashSet<String> = words(&i.title)
                .chain(i.keywords.iter().flat_map(|k| words(k).collect::<Vec<_>>()))
                .filter(|w| w.len() > 2)
                .collect();
            let shared = mine.intersection(&theirs).count() as f64;
            let facets = i.facets.iter().filter(|f| to.facets.contains(f)).count() as f64;
            let section = if i.section == to.section { 0.5 } else { 0.0 };
            let score = shared + facets * 0.75 + section;
            (score >= 1.0).then(|| SearchHit {
                id: i.id.clone(),
                section: i.section.clone(),
                score,
            })
        })
        .collect();
    hits.sort_by(|a, b| {
        b.score
            .partial_cmp(&a.score)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then_with(|| a.id.cmp(&b.id))
    });
    hits.truncate(limit as usize);
    hits
}

#[cfg(test)]
mod tests {
    use super::*;

    fn keys() -> Vec<String> {
        ["in", "type", "material", "date"]
            .iter()
            .map(|s| s.to_string())
            .collect()
    }

    fn item(id: &str, title: &str, section: &str, facets: &[(&str, &str)], keywords: &[&str]) -> SearchItem {
        SearchItem {
            id: id.into(),
            title: title.into(),
            keywords: keywords.iter().map(|s| s.to_string()).collect(),
            section: section.into(),
            facets: facets
                .iter()
                .map(|(k, v)| SearchFilter {
                    key: k.to_string(),
                    value: v.to_string(),
                })
                .collect(),
            date_unix: 0,
        }
    }

    #[test]
    fn parses_filters_and_words() {
        let p = parse_search(
            "benchy type: STL material:\"PETG HF\" in: Settings > Network date: last week".into(),
            keys(),
        );
        assert_eq!(p.terms, vec!["benchy"]);
        assert_eq!(
            p.filters,
            vec![
                SearchFilter {
                    key: "type".into(),
                    value: "stl".into()
                },
                SearchFilter {
                    key: "material".into(),
                    value: "petg hf".into()
                },
                SearchFilter {
                    key: "in".into(),
                    value: "settings > network".into()
                },
                SearchFilter {
                    key: "date".into(),
                    value: "last week".into()
                },
            ]
        );
        // Unknown keys and colons in names stay plain words.
        let p = parse_search("color: red 12:30".into(), keys());
        assert!(p.filters.is_empty());
        // Empty filter values are dropped, junk doesn't panic.
        let p = parse_search("type:   ".into(), keys());
        assert!(p.filters.is_empty() && p.terms.is_empty());
        for junk in [
            "\"",
            "in:",
            "::::",
            "in: \"unterminated",
            "ü in: ö > ä",
            "   ",
            "type:\"\"",
        ] {
            let _ = parse_search(junk.into(), keys());
        }
    }

    #[test]
    fn typos_and_prefixes_still_find() {
        let items = vec![
            item(
                "a",
                "Nozzle temperature",
                "Settings > Printing",
                &[],
                &["hotend", "heat"],
            ),
            item("b", "Bed temperature", "Settings > Printing", &[], &[]),
            item("c", "Theme", "Settings > Appearance", &[], &["dark mode"]),
        ];
        let q = |t: &str| search_items(parse_search(t.into(), keys()), items.clone(), 0);
        assert_eq!(q("nozle")[0].id, "a", "one typo");
        assert_eq!(q("tempreature").len(), 2, "a swap");
        assert_eq!(q("noz")[0].id, "a", "prefix");
        assert_eq!(q("dark")[0].id, "c", "keyword");
        assert_eq!(q("hotend temp")[0].id, "a", "every word has to match");
        assert!(q("xyzzy").is_empty());
        assert_eq!(q("temp in: settings > print").len(), 2);
        assert!(q("temp in: appearance").is_empty());
    }

    #[test]
    fn facets_and_dates_filter() {
        let mut a = item("a", "Benchy", "Library", &[("type", "3mf"), ("material", "PLA")], &[]);
        a.date_unix = 1_000_000;
        let mut b = item("b", "Bracket", "Library", &[("type", "stl"), ("material", "PETG")], &[]);
        b.date_unix = 1_000_000 - 40 * 86_400;
        let items = vec![a, b];
        let q = |t: &str| search_items(parse_search(t.into(), keys()), items.clone(), 1_000_000);
        assert_eq!(
            q("type: stl").iter().map(|h| h.id.clone()).collect::<Vec<_>>(),
            vec!["b"]
        );
        assert_eq!(q("material: petg").len(), 1);
        assert_eq!(q("material: pla").len(), 1);
        assert_eq!(
            q("date: this week").iter().map(|h| h.id.clone()).collect::<Vec<_>>(),
            vec!["a"]
        );
        assert_eq!(
            q("date: sometime").len(),
            2,
            "an unknown period doesn't hide everything"
        );
    }

    #[test]
    fn related_shares_words_and_facets() {
        let base = item("a", "Cable clip", "Library", &[("material", "PETG")], &["desk"]);
        let items = vec![
            base.clone(),
            item("b", "Cable organiser", "Library", &[], &[]),
            item("c", "Desk hook", "Library", &[("material", "PETG")], &[]),
            item("d", "Vase", "Explore", &[], &[]),
        ];
        let r = related_items(base, items, 5);
        let ids: Vec<String> = r.iter().map(|h| h.id.clone()).collect();
        assert!(ids.contains(&"b".into()) && ids.contains(&"c".into()));
        assert!(!ids.contains(&"a".into()) && !ids.contains(&"d".into()));
    }

    #[test]
    fn search_is_fast_enough_for_big_lists() {
        let items: Vec<SearchItem> = (0..5000)
            .map(|i| {
                item(
                    &i.to_string(),
                    &format!("Model number {i} bracket"),
                    "Library",
                    &[("type", "stl")],
                    &["part"],
                )
            })
            .collect();
        let start = std::time::Instant::now();
        let hits = search_items(parse_search("brakcet type: stl".into(), keys()), items, 0);
        assert_eq!(hits.len(), 5000);
        // Generous: this runs on a laptop; an A14 is slower.
        assert!(start.elapsed().as_millis() < 500, "{:?}", start.elapsed());
    }
}
