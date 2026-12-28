// SPDX-License-Identifier: GPL-3.0-or-later

//! Genius (`genius.com`): opt-in plain-text lyrics provider using the public
//! `/api/search/song` endpoint and `<div data-lyrics-container="true">` blocks
//! from song pages. Off by default; fails silently on anti-bot / layout changes.

use std::sync::LazyLock;

use regex::Regex;
use reqwest::{
    Url,
    header::{ACCEPT, USER_AGENT},
};
use serde_json::Value;

use super::{
    AGENT, Evidence, Found, Provider, Signature, Transport, YoutubeError, artist_matches,
    extract_balanced_elements, first_artist_name, html_lyrics_to_plain, https_service_url,
    recording_artist_matches, request_lyrics, strip_balanced_elements,
    title_matches_with_variants, title_only_matches, title_only_rank, valid_lyrics,
    version_mismatch,
};

const GENIUS_SEARCH: &str = "https://genius.com/api/search/song";
const MAX_CANDIDATES: usize = 2;
const MIN_LINES: usize = 3;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct GeniusHit {
    pub title: String,
    pub artist: String,
    pub url: String,
}

fn valid_genius_song_url(raw: &str) -> Option<String> {
    let url = Url::parse(raw.trim()).ok()?;
    if !https_service_url(&url) {
        return None;
    }
    let host = url.host_str()?;
    if host != "genius.com" {
        return None;
    }
    let path = url.path();
    if path.len() < 3 || path.len() > 256 || !path.starts_with('/') {
        return None;
    }
    Some(url.to_string())
}

pub(super) fn parse_search_json(body: &[u8]) -> Vec<GeniusHit> {
    let Ok(root) = serde_json::from_slice::<Value>(body) else {
        return Vec::new();
    };
    let Some(sections) = root
        .pointer("/response/sections")
        .and_then(Value::as_array)
    else {
        return Vec::new();
    };
    let mut hits = Vec::new();
    for section in sections {
        let section_type = section.get("type").and_then(Value::as_str).unwrap_or("");
        if !section_type.is_empty() && section_type != "song" {
            continue;
        }
        let Some(items) = section.get("hits").and_then(Value::as_array) else {
            continue;
        };
        for item in items.iter().take(10) {
            let Some(result) = item.get("result") else {
                continue;
            };
            let title = result
                .get("title")
                .and_then(Value::as_str)
                .map(str::trim)
                .unwrap_or_default();
            let artist = result
                .get("artist_names")
                .and_then(Value::as_str)
                .or_else(|| {
                    result
                        .pointer("/primary_artist/name")
                        .and_then(Value::as_str)
                })
                .map(str::trim)
                .unwrap_or_default();
            let Some(url) = result
                .get("url")
                .and_then(Value::as_str)
                .and_then(valid_genius_song_url)
            else {
                continue;
            };
            if title.is_empty() || artist.is_empty() {
                continue;
            }
            if !hits.iter().any(|existing: &GeniusHit| existing.url == url) {
                hits.push(GeniusHit {
                    title: title.to_owned(),
                    artist: artist.to_owned(),
                    url,
                });
            }
        }
    }
    hits
}

fn is_section_marker(line: &str) -> bool {
    let trimmed = line.trim();
    trimmed.len() >= 3
        && trimmed.len() <= 80
        && trimmed.starts_with('[')
        && trimmed.ends_with(']')
        && !trimmed[1..trimmed.len() - 1].contains(['[', ']'])
}

/// Extracts plain lyrics from Genius `<div data-lyrics-container="true">`
/// blocks, removing nested `<div data-exclude-from-selection="true">` header
/// and annotation UI fragments before stripping HTML tags.
pub(super) fn extract_lyrics(html: &str) -> Option<String> {
    static LYRICS_CONTAINER: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"(?is)<div\b[^>]*\bdata-lyrics-container\s*=\s*["']true["'][^>]*>"#).unwrap()
    });
    static EXCLUDE_DIV: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"(?is)<div\b[^>]*\bdata-exclude-from-selection\s*=\s*["']true["'][^>]*>"#)
            .unwrap()
    });

    let containers = extract_balanced_elements(html, "div", &LYRICS_CONTAINER);
    if containers.is_empty() {
        return None;
    }
    let mut raw_lines = Vec::new();
    for container in containers {
        let cleaned_html = strip_balanced_elements(container, "div", &EXCLUDE_DIV);
        let text = html_lyrics_to_plain(&cleaned_html);
        for line in text.lines() {
            let trimmed = line.trim();
            if !trimmed.is_empty() {
                raw_lines.push(trimmed.to_owned());
            }
        }
    }
    if raw_lines.len() < MIN_LINES {
        return None;
    }
    let without_sections: Vec<String> = raw_lines
        .iter()
        .filter(|line| !is_section_marker(line))
        .cloned()
        .collect();
    let final_lines = if without_sections.len() >= MIN_LINES {
        without_sections
    } else {
        raw_lines
    };
    let joined = final_lines.join("\n");
    valid_lyrics(&joined).then_some(joined)
}

async fn search_songs(transport: &Transport, query: &str) -> Vec<GeniusHit> {
    let trimmed = query.trim();
    if trimmed.is_empty() {
        return Vec::new();
    }
    let Ok(resp) = request_lyrics(
        transport,
        Provider::Genius,
        transport
            .client
            .get(GENIUS_SEARCH)
            .header(USER_AGENT, AGENT)
            .header(ACCEPT, "application/json")
            .query(&[("per_page", "5"), ("q", trimmed)]),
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
    parse_search_json(&bytes)
}

async fn fetch_lyrics(transport: &Transport, url: &str) -> Option<String> {
    let resp = request_lyrics(
        transport,
        Provider::Genius,
        transport
            .client
            .get(url)
            .header(USER_AGENT, AGENT)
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
    let combined = format!("{clean_title} {first_artist}");
    let mut hits = search_songs(transport, &combined).await;
    if hits.is_empty() && !clean_title.eq_ignore_ascii_case(&combined) {
        hits = search_songs(transport, &clean_title).await;
    }
    let matching: Vec<GeniusHit> = hits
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
        if let Some(plain) = fetch_lyrics(transport, &hit.url).await {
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
    let mut ranked: Vec<(GeniusHit, (bool, bool, u64))> = hits
        .into_iter()
        .filter(|hit| title_only_matches(target_title, 0, &hit.title, &hit.artist, None))
        .map(|hit| {
            let rank = title_only_rank(&hit.title, &hit.artist, None, expected_artist, 0);
            (hit, rank)
        })
        .collect();
    ranked.sort_by_key(|(_, rank)| *rank);

    for (hit, _) in ranked.into_iter().take(MAX_CANDIDATES) {
        if let Some(plain) = fetch_lyrics(transport, &hit.url).await {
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
    fn parses_search_json_and_filters_unsafe_urls() {
        let body = r#"{
            "response": {
                "sections": [
                    {
                        "type": "song",
                        "hits": [
                            {
                                "result": {
                                    "title": "Shape of You",
                                    "artist_names": "Ed Sheeran",
                                    "url": "https://genius.com/Ed-sheeran-shape-of-you-lyrics"
                                }
                            },
                            {
                                "result": {
                                    "title": "Bad Host",
                                    "artist_names": "Evil",
                                    "url": "https://evil.example/song"
                                }
                            }
                        ]
                    }
                ]
            }
        }"#
        .as_bytes();
        let hits = parse_search_json(body);
        assert_eq!(
            hits,
            vec![GeniusHit {
                title: "Shape of You".into(),
                artist: "Ed Sheeran".into(),
                url: "https://genius.com/Ed-sheeran-shape-of-you-lyrics".into(),
            }]
        );
    }

    #[test]
    fn extracts_lyrics_excluding_header_divs_and_section_markers() {
        let html = r#"
            <html><body>
            <div data-lyrics-container="true" class="Lyrics__Container">
                <div data-exclude-from-selection="true" class="LyricsHeader">
                    <div>42 Contributors</div>
                    <h2>Shape of You Lyrics</h2>
                </div>
                [Verse 1]<br/>
                The club isn&#x27;t the best place to find a lover<br/>
                So the <i>bar</i> is where I go<br/>
            </div>
            <div data-lyrics-container="true" class="Lyrics__Container">
                [Chorus]<br/>
                I&rsquo;m in love with the shape of you<br/>
                We push and pull like a magnet do
            </div>
            </body></html>
        "#;
        let lyrics = extract_lyrics(html).unwrap();
        assert_eq!(
            lyrics,
            "The club isn't the best place to find a lover\nSo the bar is where I go\nI’m in love with the shape of you\nWe push and pull like a magnet do"
        );
    }
}
