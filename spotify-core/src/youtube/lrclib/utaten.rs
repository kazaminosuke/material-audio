// SPDX-License-Identifier: GPL-3.0-or-later

//! UtaTen (`utaten.com`): opt-in Japanese plain-text lyrics provider.
//! Sends `Referer: https://utaten.com/` on search and song pages and strips
//! inline `<span class="rt">` furigana annotations so kanji words are clean.
//! Off by default; fails silently on HTTP errors or layout changes.

use std::sync::LazyLock;

use regex::Regex;
use reqwest::header::{ACCEPT, REFERER, USER_AGENT};

use super::{
    AGENT, Evidence, Found, Provider, Signature, Transport, YoutubeError, artist_matches,
    extract_balanced_elements, first_artist_name, html_lyrics_to_plain, recording_artist_matches,
    request_lyrics, strip_balanced_elements, strip_html_tags, title_matches_with_variants,
    title_only_matches, title_only_rank, valid_lyrics, version_mismatch,
};

const UTATEN_BASE: &str = "https://utaten.com";
const UTATEN_REFERER: &str = "https://utaten.com/";
const MAX_CANDIDATES: usize = 2;
const MIN_LINES: usize = 3;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct UtaTenHit {
    pub path: String,
    pub title: String,
    pub artist: String,
}

fn valid_lyric_path(href: &str) -> Option<String> {
    let path = href
        .trim()
        .strip_prefix(UTATEN_BASE)
        .unwrap_or_else(|| href.trim());
    let rest = path.strip_prefix("/lyric/")?.strip_suffix('/')?;
    if rest.is_empty()
        || rest.len() > 64
        || !rest
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
    {
        return None;
    }
    Some(format!("/lyric/{rest}/"))
}

pub(super) fn parse_search_html(html: &str) -> Vec<UtaTenHit> {
    static TITLE_RE: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(
            r#"(?is)<p\b[^>]*\bclass="[^"]*\bsearchResult__title\b[^"]*"[^>]*>.*?<a\b[^>]*\bhref="([^"]+)"[^>]*>(.*?)</a>"#,
        )
        .unwrap()
    });
    static ARTIST_RE: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(
            r#"(?is)<(?:p|td)\b[^>]*\bclass="[^"]*\bsearchResult__artist\b[^"]*"[^>]*>(.*?)</(?:p|td)>"#,
        )
        .unwrap()
    });

    let mut hits = Vec::new();
    let mut rest = html;
    while let Some(tr_start) = rest.find("<tr") {
        let after = &rest[tr_start..];
        let Some(tr_end) = after.find("</tr>") else {
            break;
        };
        let row = &after[..tr_end];
        rest = &after[tr_end + 5..];

        let Some(title_cap) = TITLE_RE.captures(row) else {
            continue;
        };
        let Some(path) = valid_lyric_path(&title_cap[1]) else {
            continue;
        };
        let title = strip_html_tags(&title_cap[2])
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ");
        let artist = ARTIST_RE
            .captures(row)
            .map(|cap| {
                strip_html_tags(&cap[1])
                    .split_whitespace()
                    .collect::<Vec<_>>()
                    .join(" ")
            })
            .unwrap_or_default();
        if title.is_empty() || artist.is_empty() {
            continue;
        }
        if !hits.iter().any(|existing: &UtaTenHit| existing.path == path) {
            hits.push(UtaTenHit {
                path,
                title,
                artist,
            });
            if hits.len() >= 25 {
                break;
            }
        }
    }
    hits
}

/// Extracts lyrics from UtaTen's `<div class="hiragana">`, stripping every
/// `<span class="rt">...</span>` furigana element first so readings are never
/// concatenated into the lyric text.
pub(super) fn extract_lyrics(html: &str) -> Option<String> {
    static HIRAGANA_DIV: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"(?is)<div\b[^>]*\bclass\s*=\s*["'][^"']*\bhiragana\b[^"']*["'][^>]*>"#)
            .unwrap()
    });
    static RT_SPAN: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"(?is)<span\b[^>]*\bclass\s*=\s*["'][^"']*\brt\b[^"']*["'][^>]*>"#).unwrap()
    });
    static RT_TAG: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"(?is)<r[tp]\b[^>]*>.*?</r[tp]>"#).unwrap()
    });

    let blocks = extract_balanced_elements(html, "div", &HIRAGANA_DIV);
    let container = blocks.into_iter().next()?;
    let without_rt_span = strip_balanced_elements(container, "span", &RT_SPAN);
    let without_rt = RT_TAG.replace_all(&without_rt_span, "");
    let plain = html_lyrics_to_plain(&without_rt);
    if plain.lines().count() < MIN_LINES {
        return None;
    }
    valid_lyrics(&plain).then_some(plain)
}

async fn search_songs(transport: &Transport, title: &str, artist: Option<&str>) -> Vec<UtaTenHit> {
    let title = title.trim();
    if title.is_empty() {
        return Vec::new();
    }
    let mut params = vec![("title", title), ("sort", "popular_sort_asc")];
    if let Some(artist) = artist.map(str::trim).filter(|s| !s.is_empty()) {
        params.push(("artist_name", artist));
    }
    let Ok(resp) = request_lyrics(
        transport,
        Provider::UtaTen,
        transport
            .client
            .get(format!("{UTATEN_BASE}/lyric/search"))
            .header(USER_AGENT, AGENT)
            .header(REFERER, UTATEN_REFERER)
            .header(ACCEPT, "text/html,application/xhtml+xml")
            .query(&params),
    )
    .await
    else {
        return Vec::new();
    };
    if resp.status().as_u16() != 200 {
        return Vec::new();
    }
    let Ok(bytes) = resp.read().await else {
        return Vec::new();
    };
    let Ok(html) = String::from_utf8(bytes) else {
        return Vec::new();
    };
    parse_search_html(&html)
}

async fn fetch_lyrics(transport: &Transport, path: &str) -> Option<String> {
    let resp = request_lyrics(
        transport,
        Provider::UtaTen,
        transport
            .client
            .get(format!("{UTATEN_BASE}{path}"))
            .header(USER_AGENT, AGENT)
            .header(REFERER, UTATEN_REFERER)
            .header(ACCEPT, "text/html,application/xhtml+xml"),
    )
    .await
    .ok()?;
    if resp.status().as_u16() != 200 {
        return None;
    }
    let bytes = resp.read().await.ok()?;
    let html = String::from_utf8(bytes).ok()?;
    extract_lyrics(&html)
}

pub(super) async fn lookup(
    transport: &Transport,
    signature: &Signature<'_>,
) -> Result<Found, YoutubeError> {
    let clean_title = signature
        .title_variants()
        .pop()
        .unwrap_or_else(|| signature.title.trim().to_owned());
    let credited = signature.credited_artist();
    let first_artist = first_artist_name(&credited);
    let mut hits = search_songs(transport, &clean_title, Some(first_artist)).await;
    if hits.is_empty() {
        hits = search_songs(transport, &clean_title, None).await;
    }
    let matching: Vec<UtaTenHit> = hits
        .into_iter()
        .filter(|hit| {
            !version_mismatch(signature.title, &hit.title)
                && (title_matches_with_variants(signature.title, &hit.title)
                    || title_matches_with_variants(&clean_title, &hit.title))
                && (recording_artist_matches(signature, &hit.artist)
                    || artist_matches(&credited, &hit.artist))
        })
        .collect();

    for hit in matching.into_iter().take(MAX_CANDIDATES) {
        if let Some(plain) = fetch_lyrics(transport, &hit.path).await {
            return Ok(Found {
                plain: Some(plain),
                evidence: Evidence::Recording,
                ..Found::default()
            });
        }
    }
    Ok(Found::default())
}

pub(super) async fn lookup_title_only(
    transport: &Transport,
    target_title: &str,
    expected_artist: Option<&str>,
) -> Result<Found, YoutubeError> {
    let hits = search_songs(transport, target_title, None).await;
    let mut ranked: Vec<(UtaTenHit, (bool, bool, u64))> = hits
        .into_iter()
        .filter(|hit| title_only_matches(target_title, 0, &hit.title, &hit.artist, None))
        .map(|hit| {
            let rank = title_only_rank(&hit.title, &hit.artist, None, expected_artist, 0);
            (hit, rank)
        })
        .collect();
    ranked.sort_by_key(|(_, rank)| *rank);

    for (hit, _) in ranked.into_iter().take(MAX_CANDIDATES) {
        if let Some(plain) = fetch_lyrics(transport, &hit.path).await {
            return Ok(Found {
                plain: Some(plain),
                evidence: Evidence::OriginalWork,
                ..Found::default()
            });
        }
    }
    Ok(Found::default())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_utaten_search_rows() {
        let html = r#"
            <table class="searchResult">
                <tr>
                    <td><p class="searchResult__title"><a href="/lyric/mi21111201/">ロウワー</a></p></td>
                    <td class="searchResult__artist"><p class="searchResult__name"><a href="/artist/123/">ぬゆり</a></p></td>
                </tr>
                <tr>
                    <td><p class="searchResult__title"><a href="/lyric/../../bad/">Bad</a></p></td>
                    <td class="searchResult__artist"><a href="/artist/1/">Bad</a></td>
                </tr>
            </table>
        "#;
        let hits = parse_search_html(html);
        assert_eq!(
            hits,
            vec![UtaTenHit {
                path: "/lyric/mi21111201/".into(),
                title: "ロウワー".into(),
                artist: "ぬゆり".into(),
            }]
        );
    }

    #[test]
    fn strips_furigana_rt_spans_cleanly() {
        let html = r#"
            <div class="lyricBody">
                <div class="hiragana">
                    <span class="ruby"><span class="rb">孤独</span><span class="rt">こどく</span></span>を<span class="ruby"><span class="rb">抱</span><span class="rt">だ</span></span>いて<br />
                    <span class="ruby"><span class="rb">夜</span><span class="rt">よる</span></span>を越えていく<br />
                    ただ<span class="ruby"><span class="rb">手</span><span class="rt">て</span></span>を伸ばして
                </div>
            </div>
        "#;
        let lyrics = extract_lyrics(html).unwrap();
        assert_eq!(
            lyrics,
            "孤独を抱いて\n夜を越えていく\nただ手を伸ばして"
        );
    }
}
