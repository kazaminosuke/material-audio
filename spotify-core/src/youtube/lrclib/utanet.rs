// SPDX-License-Identifier: GPL-3.0-or-later

//! Uta-Net (`uta-net.com`): opt-in Japanese plain-text lyrics provider.
//! Searches `/search/?Keyword=...&Aselect=2` and extracts `<div id="kashi_area">`
//! from `/song/{id}/`. Off by default; fails silently on errors or HTML changes.

use std::sync::LazyLock;

use regex::Regex;
use reqwest::header::{ACCEPT, REFERER, USER_AGENT};

use super::{
    AGENT, Evidence, Found, Provider, Signature, Transport, YoutubeError, artist_matches,
    extract_balanced_elements, html_lyrics_to_plain, recording_artist_matches, request_lyrics,
    strip_html_tags, title_matches_with_variants, title_only_matches, title_only_rank,
    valid_lyrics, version_mismatch,
};

const UTANET_BASE: &str = "https://www.uta-net.com";
const UTANET_REFERER: &str = "https://www.uta-net.com/";
const MAX_CANDIDATES: usize = 2;
const MIN_LINES: usize = 3;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct UtaNetHit {
    pub id: String,
    pub title: String,
    pub artist: String,
}

pub(super) fn parse_search_html(html: &str) -> Vec<UtaNetHit> {
    static SONG_LINK: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"(?is)<a\b[^>]*\bhref="/song/(\d{1,12})/"[^>]*>(.*?)</a>"#).unwrap()
    });
    static TITLE_SPAN: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"(?is)<span\b[^>]*\bclass="[^"]*\bsonglist-title\b[^"]*"[^>]*>(.*?)</span>"#)
            .unwrap()
    });
    static ARTIST_LINK: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"(?is)<a\b[^>]*\bhref="/artist/\d+/"[^>]*>(.*?)</a>"#).unwrap()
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

        let Some(song_cap) = SONG_LINK.captures(row) else {
            continue;
        };
        let id = &song_cap[1];
        if id.is_empty() || id.len() > 12 || !id.bytes().all(|b| b.is_ascii_digit()) {
            continue;
        }
        let raw_title = TITLE_SPAN
            .captures(&song_cap[2])
            .map(|c| c[1].to_owned())
            .unwrap_or_else(|| song_cap[2].to_owned());
        let title = strip_html_tags(&raw_title)
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ");
        let artist = ARTIST_LINK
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
        if !hits.iter().any(|existing: &UtaNetHit| existing.id == id) {
            hits.push(UtaNetHit {
                id: id.to_owned(),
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

pub(super) fn extract_lyrics(html: &str) -> Option<String> {
    static KASHI_AREA: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"(?is)<div\b[^>]*\bid\s*=\s*["']kashi_area["'][^>]*>"#).unwrap()
    });

    let blocks = extract_balanced_elements(html, "div", &KASHI_AREA);
    let container = blocks.into_iter().next()?;
    let plain = html_lyrics_to_plain(container);
    if plain.lines().count() < MIN_LINES {
        return None;
    }
    valid_lyrics(&plain).then_some(plain)
}

async fn search_songs(transport: &Transport, title: &str) -> Vec<UtaNetHit> {
    let title = title.trim();
    if title.is_empty() {
        return Vec::new();
    }
    let Ok(resp) = request_lyrics(
        transport,
        Provider::UtaNet,
        transport
            .client
            .get(format!("{UTANET_BASE}/search/"))
            .header(USER_AGENT, AGENT)
            .header(ACCEPT, "text/html,application/xhtml+xml")
            .query(&[("Keyword", title), ("Aselect", "2")]),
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

async fn fetch_lyrics(transport: &Transport, id: &str) -> Option<String> {
    let resp = request_lyrics(
        transport,
        Provider::UtaNet,
        transport
            .client
            .get(format!("{UTANET_BASE}/song/{id}/"))
            .header(USER_AGENT, AGENT)
            .header(REFERER, UTANET_REFERER)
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
    let hits = search_songs(transport, &clean_title).await;
    let matching: Vec<UtaNetHit> = hits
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
        if let Some(plain) = fetch_lyrics(transport, &hit.id).await {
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
    let hits = search_songs(transport, target_title).await;
    let mut ranked: Vec<(UtaNetHit, (bool, bool, u64))> = hits
        .into_iter()
        .filter(|hit| title_only_matches(target_title, 0, &hit.title, &hit.artist, None))
        .map(|hit| {
            let rank = title_only_rank(&hit.title, &hit.artist, None, expected_artist, 0);
            (hit, rank)
        })
        .collect();
    ranked.sort_by_key(|(_, rank)| *rank);

    for (hit, _) in ranked.into_iter().take(MAX_CANDIDATES) {
        if let Some(plain) = fetch_lyrics(transport, &hit.id).await {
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
    fn parses_utanet_search_rows_and_kashi_area() {
        let search_html = r#"
            <table>
                <tr>
                    <td>
                        <a href="/song/336058/">
                            <span class="fw-bold songlist-title">ロウワー</span>
                            <span class="badge">NEW</span>
                        </a>
                    </td>
                    <td><a href="/artist/29100/">ぬゆり</a></td>
                </tr>
            </table>
        "#;
        let hits = parse_search_html(search_html);
        assert_eq!(
            hits,
            vec![UtaNetHit {
                id: "336058".into(),
                title: "ロウワー".into(),
                artist: "ぬゆり".into(),
            }]
        );

        let song_html = r#"
            <div id="kashi_area" itemprop="text">
                僕らはいつもここで<br>
                遠回りをして<br />
                ただ手を伸ばして<br>
                夜を越えていく
            </div>
        "#;
        let lyrics = extract_lyrics(song_html).unwrap();
        assert_eq!(
            lyrics,
            "僕らはいつもここで\n遠回りをして\nただ手を伸ばして\n夜を越えていく"
        );
    }
}
