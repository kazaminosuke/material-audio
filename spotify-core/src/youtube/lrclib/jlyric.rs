// SPDX-License-Identifier: GPL-3.0-or-later

//! J-Lyric (`j-lyric.net`): opt-in Japanese plain-text lyrics provider.
//! Searches `https://j-lyric.net/search.php` and extracts `<p id="Lyric">`
//! from `/artist/a<hex>/l<hex>.html`. Off by default; fails silently on errors.

use std::sync::LazyLock;

use regex::Regex;
use reqwest::header::{ACCEPT, REFERER, USER_AGENT};

use super::{
    AGENT, Evidence, Found, Provider, Signature, Transport, YoutubeError, artist_matches,
    extract_balanced_elements, first_artist_name, html_lyrics_to_plain, recording_artist_matches,
    request_lyrics, strip_html_tags, title_matches_with_variants, title_only_matches,
    title_only_rank, valid_lyrics, version_mismatch,
};

const JLYRIC_BASE: &str = "https://j-lyric.net";
const JLYRIC_REFERER: &str = "https://j-lyric.net/";
const MAX_CANDIDATES: usize = 2;
const MIN_LINES: usize = 3;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct JLyricHit {
    pub path: String,
    pub title: String,
    pub artist: String,
}

fn valid_song_path(href: &str) -> Option<String> {
    static SONG_PATH: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"^/artist/a[0-9a-fA-F]{1,16}/l[0-9a-fA-F]{1,16}\.html$"#).unwrap()
    });
    let path = href
        .trim()
        .strip_prefix(JLYRIC_BASE)
        .unwrap_or_else(|| href.trim());
    SONG_PATH.is_match(path).then(|| path.to_owned())
}

pub(super) fn parse_search_html(html: &str) -> Vec<JLyricHit> {
    static BDY_DIV: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"(?is)<div\b[^>]*\bclass\s*=\s*["'][^"']*\bbdy\b[^"']*["'][^>]*>"#).unwrap()
    });
    static TITLE_LINK: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(
            r#"(?is)<p\b[^>]*\bclass="[^"]*\bmid\b[^"]*"[^>]*>.*?<a\b[^>]*\bhref="([^"]+)"[^>]*>(.*?)</a>"#,
        )
        .unwrap()
    });
    static ARTIST_LINK: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"(?is)歌[：:]\s*<a\b[^>]*>(.*?)</a>"#).unwrap()
    });
    static SML_P: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"(?is)<p\b[^>]*\bclass="[^"]*\bsml\b[^"]*"[^>]*>(.*?)</p>"#).unwrap()
    });

    let mut hits = Vec::new();
    for card in extract_balanced_elements(html, "div", &BDY_DIV) {
        let Some(title_cap) = TITLE_LINK.captures(card) else {
            continue;
        };
        let Some(path) = valid_song_path(&title_cap[1]) else {
            continue;
        };
        let title = strip_html_tags(&title_cap[2])
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ");
        let artist = ARTIST_LINK
            .captures(card)
            .map(|cap| strip_html_tags(&cap[1]))
            .or_else(|| {
                SML_P.captures(card).and_then(|cap| {
                    let plain = strip_html_tags(&cap[1]);
                    plain
                        .split_once('：')
                        .or_else(|| plain.split_once(':'))
                        .map(|(_, right)| right.to_owned())
                })
            })
            .map(|s| s.split_whitespace().collect::<Vec<_>>().join(" "))
            .unwrap_or_default();
        if title.is_empty() || artist.is_empty() {
            continue;
        }
        if !hits.iter().any(|existing: &JLyricHit| existing.path == path) {
            hits.push(JLyricHit {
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

pub(super) fn extract_lyrics(html: &str) -> Option<String> {
    static LYRIC_P: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"(?is)<p\b[^>]*\bid\s*=\s*["']Lyric["'][^>]*>(.*?)</p>"#).unwrap()
    });
    let cap = LYRIC_P.captures(html)?;
    let plain = html_lyrics_to_plain(&cap[1]);
    if plain.lines().count() < MIN_LINES {
        return None;
    }
    valid_lyrics(&plain).then_some(plain)
}

async fn search_songs(transport: &Transport, title: &str, artist: Option<&str>) -> Vec<JLyricHit> {
    let title = title.trim();
    if title.is_empty() {
        return Vec::new();
    }
    let mut params = vec![("kt", title), ("ct", "2")];
    if let Some(artist) = artist.map(str::trim).filter(|s| !s.is_empty()) {
        params.push(("ka", artist));
        params.push(("ca", "2"));
    }
    let Ok(resp) = request_lyrics(
        transport,
        Provider::JLyric,
        transport
            .client
            .get(format!("{JLYRIC_BASE}/search.php"))
            .header(USER_AGENT, AGENT)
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
        Provider::JLyric,
        transport
            .client
            .get(format!("{JLYRIC_BASE}{path}"))
            .header(USER_AGENT, AGENT)
            .header(REFERER, JLYRIC_REFERER)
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
    let matching: Vec<JLyricHit> = hits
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
    let mut ranked: Vec<(JLyricHit, (bool, bool, u64))> = hits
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
    fn parses_jlyric_search_cards_ignoring_nav_links_and_extracts_lyrics() {
        let search_html = r#"
            <div class="bdy">
                <p class="mid"><a href="/artist/p1.html">一覧</a></p>
            </div>
            <div class="bdy">
                <p class="mid"><a href="/artist/a056e85/l02b8e2.html">千本桜</a></p>
                <p class="sml">歌：<a href="/artist/a056e85/">黒うさP feat. 初音ミク</a></p>
            </div>
        "#;
        let hits = parse_search_html(search_html);
        assert_eq!(
            hits,
            vec![JLyricHit {
                path: "/artist/a056e85/l02b8e2.html".into(),
                title: "千本桜".into(),
                artist: "黒うさP feat. 初音ミク".into(),
            }]
        );

        let song_html = r#"
            <div id="mnb">
                <p id="Lyric">大胆不敵にハイカラ革命<br>磊々落々反戦国家<br />日の丸印の二輪車転がし</p>
            </div>
        "#;
        let lyrics = extract_lyrics(song_html).unwrap();
        assert_eq!(
            lyrics,
            "大胆不敵にハイカラ革命\n磊々落々反戦国家\n日の丸印の二輪車転がし"
        );
    }
}
