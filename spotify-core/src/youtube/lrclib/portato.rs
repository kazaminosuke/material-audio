// SPDX-License-Identifier: GPL-3.0-or-later

//! Portato (BetterLyrics QQ Music Karaoke endpoint at `lyrics-api.boidu.dev/qq/getLyrics`):
//! returns word/character-synced QQ Music QRC lyrics converted to TTML.

use std::{borrow::Cow, sync::LazyLock};

use regex::Regex;
use reqwest::header::USER_AGENT;
use serde_json::Value;

use super::{
    AGENT, Found, Provider, Signature, TimedLine, Transport, YoutubeError, build_ttml,
    clean_lrc_credits, first_artist_name, inspect_lrc, is_credit_line, normalize, request_lyrics,
    ttml, ttml_has_word_times, unescape_xml, valid_lyrics,
};

const PORTATO_URL: &str = "https://lyrics-api.boidu.dev/qq/getLyrics";

/// Extracts the XML-escaped `LyricContent` attribute from a QRC XML envelope,
/// or returns the input as-is if it already looks like raw QRC text.
fn extract_qrc_content(raw: &str) -> Cow<'_, str> {
    let trimmed = raw.trim().trim_start_matches('\u{FEFF}');
    for quote in ['"', '\''] {
        let needle = format!("LyricContent={quote}");
        if let Some(pos) = trimmed.find(&needle) {
            let after = &trimmed[pos + needle.len()..];
            if let Some(end) = after.find(quote) {
                return Cow::Owned(unescape_xml(&after[..end]));
            }
        }
    }
    Cow::Borrowed(trimmed)
}

fn parse_qrc_offset_ms(content: &str) -> i64 {
    content
        .lines()
        .filter_map(|line| {
            let (key, value) = line
                .trim()
                .strip_prefix('[')?
                .strip_suffix(']')?
                .split_once(':')?;
            key.eq_ignore_ascii_case("offset")
                .then(|| value.trim().parse::<i32>().ok())
                .flatten()
        })
        .next_back()
        .map_or(0, i64::from)
}

/// Converts QQ Music QRC format (`[lineStart,lineDur]tok(absStart,dur)...`)
/// into TTML with word-level `<span>` timings.
pub(super) fn parse_qrc_to_ttml(
    raw: &str,
    title: &str,
    artist: &str,
    max_duration_ms: u64,
) -> Option<String> {
    static WORD_TAG: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"\((\d+),(\d+)(?:,\d+)?\)").unwrap());

    let content = extract_qrc_content(raw);
    let offset = parse_qrc_offset_ms(&content);
    let norm_title = normalize(title);
    let norm_artist = normalize(first_artist_name(artist));

    let mut lines: Vec<TimedLine> = Vec::new();
    for (idx, raw_line) in content.lines().enumerate() {
        let trimmed = raw_line.trim().trim_start_matches('\u{FEFF}');
        if !trimmed.starts_with('[') {
            continue;
        }
        let Some(bracket_end) = trimmed.find(']') else {
            continue;
        };
        let header = &trimmed[1..bracket_end];
        let Some((start_s, dur_s)) = header.split_once(',') else {
            continue;
        };
        let (Ok(raw_line_start), Ok(line_dur)) = (start_s.parse::<u64>(), dur_s.parse::<u64>())
        else {
            continue;
        };
        let body = &trimmed[bracket_end + 1..];
        let mut line_start = (raw_line_start as i64 - offset).max(0) as u64;
        let line_end = line_start.saturating_add(line_dur);

        let mut words = Vec::new();
        let mut plain = String::new();
        let mut cursor = 0usize;
        let mut prev_start = 0u64;
        for cap in WORD_TAG.captures_iter(body) {
            let full = cap.get(0).unwrap();
            let token = &body[cursor..full.start()];
            cursor = full.end();
            if token.is_empty() {
                continue;
            }
            let (Ok(raw_ws), Ok(wd)) = (cap[1].parse::<u64>(), cap[2].parse::<u64>()) else {
                continue;
            };
            let adjusted_ws = (raw_ws as i64 - offset).max(0) as u64;
            let ws = if words.is_empty() {
                adjusted_ws
            } else {
                adjusted_ws.max(prev_start)
            };
            let we = if token.trim().is_empty() {
                ws.saturating_add(wd)
            } else {
                ws.saturating_add(wd.max(1))
            };
            prev_start = ws;
            plain.push_str(token);
            let trail = token.ends_with(char::is_whitespace);
            words.push((ws, we, token.to_owned(), trail));
        }

        // Handle lines that carry text without per-word tags as line-synced cues.
        if words.is_empty() {
            let text = body.trim();
            if text.is_empty() || is_credit_line(text) {
                continue;
            }
            if idx < 4
                && !norm_title.is_empty()
                && !norm_artist.is_empty()
                && text.contains(" - ")
            {
                let norm_text = normalize(text);
                if norm_text.contains(&norm_title) && norm_text.contains(&norm_artist) {
                    continue;
                }
            }
            lines.push((line_start, line_end, text.to_owned(), Vec::new()));
            continue;
        }

        let trimmed_plain = plain.trim();
        if trimmed_plain.is_empty() || is_credit_line(trimmed_plain) {
            continue;
        }
        if idx < 4
            && !norm_title.is_empty()
            && !norm_artist.is_empty()
            && trimmed_plain.contains(" - ")
        {
            let norm_text = normalize(trimmed_plain);
            if norm_text.contains(&norm_title) && norm_text.contains(&norm_artist) {
                continue;
            }
        }
        if let Some((first_start, _, _, _)) = words.first() {
            line_start = line_start.min(*first_start);
        }
        let effective_end = words
            .iter()
            .map(|(_, stop, _, _)| *stop)
            .fold(line_end, u64::max);
        lines.push((line_start, effective_end, plain, words));
    }

    build_ttml(&lines, max_duration_ms)
}

pub(super) async fn lookup(
    transport: &Transport,
    signature: &Signature<'_>,
) -> Result<Found, YoutubeError> {
    let clean_title = signature
        .title_variants()
        .pop()
        .unwrap_or_else(|| signature.title.trim().to_owned());
    let artist = signature.credited_artist();
    let first_artist = first_artist_name(&artist);
    let mut query: Vec<(&str, String)> = vec![("s", clean_title), ("a", first_artist.to_owned())];
    if signature.duration_ms > 0 {
        query.push(("d", ((signature.duration_ms + 500) / 1000).to_string()));
    }
    if !signature.album.trim().is_empty() {
        query.push(("al", signature.album.trim().to_owned()));
    }
    let resp = request_lyrics(
        transport,
        Provider::Portato,
        transport
            .client
            .get(PORTATO_URL)
            .header(USER_AGENT, AGENT)
            .query(&query),
    )
    .await?;
    match resp.status().as_u16() {
        200 => {
            let body = resp.read().await?;
            let Ok(text) = String::from_utf8(body) else {
                return Ok(Found::default());
            };
            let raw_lyrics = if text.trim_start().starts_with('{') {
                let Ok(val) = serde_json::from_str::<Value>(&text) else {
                    return Ok(Found::default());
                };
                match val
                    .get("lyrics")
                    .or_else(|| val.get("content"))
                    .and_then(Value::as_str)
                {
                    Some(s) => s.to_owned(),
                    None => return Ok(Found::default()),
                }
            } else {
                text
            };
            if let Some(ttml_doc) = parse_qrc_to_ttml(
                &raw_lyrics,
                signature.title,
                signature.artist,
                u64::from(signature.duration_ms),
            ) && let Some(word_synced) = ttml::inspect(&ttml_doc, signature.duration_ms)
            {
                return Ok(Found {
                    word_synced: word_synced || ttml_has_word_times(&ttml_doc),
                    synced: Some(ttml_doc),
                    plain: None,
                    ..Found::default()
                });
            }
            // Fallback if the endpoint ever returns standard line-synced LRC.
            let content = extract_qrc_content(&raw_lyrics);
            let cleaned = clean_lrc_credits(&content, Some((signature.title, signature.artist)));
            if valid_lyrics(&cleaned)
                && let Some(word_synced) = inspect_lrc(&cleaned, signature.duration_ms)
            {
                return Ok(Found {
                    synced: Some(cleaned),
                    plain: None,
                    word_synced,
                    ..Found::default()
                });
            }
            Ok(Found::default())
        }
        // Uncached tracks return 401 ("API key required") or 404: treat as normal cache miss.
        401 | 404 | 429 | 503 => Ok(Found::default()),
        code => Err(YoutubeError::HttpStatus(code)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_qrc_xml_word_timings_and_handles_literal_parentheses() {
        let qrc = concat!(
            r#"<?xml version="1.0" encoding="utf-8"?><QrcInfos><QrcHeadInfo SaveTime="213" Version="100"/>"#,
            r#"<LyricInfo LyricCount="1"><Lyric_1 LyricType="1" LyricContent=""#,
            "[ti:Test Song]&#10;[ar:Test Artist]&#10;",
            "[0,1000]Test Song - Test Artist(0,1000)&#10;",
            "[1000,1000]作词：Someone(1000,1000)&#10;",
            "[2000,1000]((2000,100)Explicit(2100,400))(2500,100)&#10;",
            "[3000,1000]Hello (3000,400)world(3400,600)&#10;",
            "[5000,1000]大(5000,400)胆(5400,600)",
            r#"" /></LyricInfo></QrcInfos>"#,
        );
        let ttml_doc = parse_qrc_to_ttml(qrc, "Test Song", "Test Artist", 30_000).unwrap();
        assert!(!ttml_doc.contains("Test Song - Test Artist"));
        assert!(!ttml_doc.contains("作词"));
        assert!(
            ttml_doc.contains(
                r#"<p begin="2000ms" end="3000ms"><span begin="0ms" end="100ms">(</span><span begin="100ms" end="500ms">Explicit</span><span begin="500ms" end="600ms">)</span></p>"#
            ),
            "{ttml_doc}"
        );
        assert!(
            ttml_doc.contains(
                r#"<p begin="3000ms" end="4000ms"><span begin="0ms" end="400ms">Hello</span> <span begin="400ms" end="1000ms">world</span></p>"#
            ),
            "{ttml_doc}"
        );
        assert!(
            ttml_doc.contains(
                r#"<p begin="5000ms" end="6000ms"><span begin="0ms" end="400ms">大</span><span begin="400ms" end="1000ms">胆</span></p>"#
            ),
            "{ttml_doc}"
        );
        assert_eq!(ttml::inspect(&ttml_doc, 30_000), Some(true));
    }

    #[test]
    fn tolerates_zero_duration_punctuation_and_earlier_first_syllable() {
        let qrc = concat!(
            "[1000,800]行(990,300)く(1290,300)、(1590,0)\n",
            "[2000,800]風(2000,400)に(2400,400)\n",
            "[3000,800]乗(3000,400)る(3400,400)"
        );
        let ttml_doc = parse_qrc_to_ttml(qrc, "Song", "Artist", 20_000).unwrap();
        assert_eq!(ttml::inspect(&ttml_doc, 20_000), Some(true));
        assert!(ttml_doc.contains(r#"<p begin="990ms""#), "{ttml_doc}");
    }
}
