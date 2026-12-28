// SPDX-License-Identifier: GPL-3.0-or-later

//! Opt-in online lyrics translation shared by PC (fallback when no local
//! translation model is installed) and iPad.
//!
//! Primary endpoint: `clients5.google.com/translate_a/t?client=dict-chrome-ex`
//! (batched chunks with line-by-line fallback when line count mismatches).
//! Secondary backup: `api.mymemory.translated.net/get` when the source
//! language is known. Uses the app's honest `Swiftify/<version>` User-Agent.

use std::{collections::HashMap, time::Duration};

use reqwest::header::{ACCEPT, USER_AGENT};
use serde::Deserialize;
use serde_json::{Value, json};

use super::{
    YoutubeError,
    transport::{Transport, read_bounded},
};

const GOOGLE_TRANSLATE_URL: &str = "https://clients5.google.com/translate_a/t";
const MYMEMORY_URL: &str = "https://api.mymemory.translated.net/get";
const REQUEST_TIMEOUT: Duration = Duration::from_secs(8);
const MAX_RESPONSE_BYTES: usize = 512 * 1024;
const MAX_LINES: usize = 400;
const MAX_LINE_BYTES: usize = 1024;
const MAX_TOTAL_BYTES: usize = 28_000;
/// Cap the URL-encoded query payload so GET requests stay well below 2 KiB.
const MAX_GOOGLE_ENCODED_QUERY: usize = 1500;
const MAX_GOOGLE_BATCH_LINES: usize = 24;
/// MyMemory enforces a 500-byte query limit per request.
const MAX_MYMEMORY_BYTES: usize = 420;
const MAX_MYMEMORY_BATCH_LINES: usize = 10;

#[cfg(test)]
const AGENT: &str = "lyrics-probe/1.0";
#[cfg(not(test))]
const AGENT: &str = concat!(
    "Swiftify/",
    env!("CARGO_PKG_VERSION"),
    " (https://github.com/kazaminosuke/material-audio)"
);

const SUPPORTED_LANGUAGES: &[&str] = &[
    "ja", "en", "de", "ru", "ko", "zh", "es", "fr", "it", "pt", "id",
];

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct TranslateRequest {
    lines: Vec<String>,
    to: String,
    #[serde(default)]
    from: String,
}

fn api_language_code(code: &str) -> Option<&'static str> {
    let trimmed = code.trim();
    match trimmed {
        "ja" => Some("ja"),
        "en" => Some("en"),
        "de" => Some("de"),
        "ru" => Some("ru"),
        "ko" => Some("ko"),
        "zh" => Some("zh-CN"),
        "es" => Some("es"),
        "fr" => Some("fr"),
        "it" => Some("it"),
        "pt" => Some("pt"),
        "id" => Some("id"),
        _ => None,
    }
}

fn is_supported_language(code: &str) -> bool {
    SUPPORTED_LANGUAGES.contains(&code.trim())
}

fn is_sung_line(line: &str) -> bool {
    line.chars().any(char::is_alphanumeric)
}

fn encoded_query_len(text: &str) -> usize {
    text.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' | b' ' => 1,
            _ => 3,
        })
        .sum()
}

/// Splits unique lines into query-size-safe batches while preserving order.
fn chunk_lines(lines: &[String], max_encoded: usize, max_raw: usize, max_count: usize) -> Vec<&[String]> {
    let mut batches = Vec::new();
    let mut start = 0;
    while start < lines.len() {
        let mut end = start;
        let mut enc_total = 0usize;
        let mut raw_total = 0usize;
        while end < lines.len() && end - start < max_count {
            let line = &lines[end];
            let sep_enc = if end > start { 3 } else { 0 }; // "%0A"
            let sep_raw = usize::from(end > start);
            let next_enc = enc_total + sep_enc + encoded_query_len(line);
            let next_raw = raw_total + sep_raw + line.len();
            if end > start && (next_enc > max_encoded || next_raw > max_raw) {
                break;
            }
            enc_total = next_enc;
            raw_total = next_raw;
            end += 1;
        }
        batches.push(&lines[start..end]);
        start = end;
    }
    batches
}

/// Parses `clients5.google.com/translate_a/t?client=dict-chrome-ex` replies:
/// - `sl=auto`: `[["translated text", "detected_lang"]]`
/// - `sl=<lang>`: `["translated text"]`
/// - multi-segment arrays of either shape
pub(super) fn parse_google_response(body: &[u8]) -> Option<String> {
    let root: Value = serde_json::from_slice(body).ok()?;
    let array = root.as_array()?;
    if array.is_empty() {
        return None;
    }
    let mut parts = Vec::with_capacity(array.len());
    for item in array {
        if let Some(text) = item.as_str() {
            parts.push(text);
        } else if let Some(pair) = item.as_array()
            && let Some(text) = pair.first().and_then(Value::as_str)
        {
            parts.push(text);
        } else {
            return None;
        }
    }
    let joined = parts.join("\n");
    (!joined.trim().is_empty()).then_some(joined)
}

/// Parses `api.mymemory.translated.net/get` replies and rejects quota warnings.
pub(super) fn parse_mymemory_response(body: &[u8]) -> Option<String> {
    let root: Value = serde_json::from_slice(body).ok()?;
    let status = root
        .get("responseStatus")
        .and_then(|v| {
            v.as_u64()
                .or_else(|| v.as_str().and_then(|s| s.parse().ok()))
        })?;
    if status != 200 {
        return None;
    }
    let text = root
        .pointer("/responseData/translatedText")
        .and_then(Value::as_str)?
        .trim();
    if text.is_empty() || text.to_ascii_uppercase().starts_with("MYMEMORY WARNING:") {
        return None;
    }
    Some(text.to_owned())
}

async fn google_translate_text(
    transport: &Transport,
    text: &str,
    from: Option<&str>,
    to: &str,
) -> Option<String> {
    let sl = from.unwrap_or("auto");
    let resp = transport
        .client
        .get(GOOGLE_TRANSLATE_URL)
        .timeout(REQUEST_TIMEOUT)
        .header(USER_AGENT, AGENT)
        .header(ACCEPT, "application/json")
        .query(&[
            ("client", "dict-chrome-ex"),
            ("sl", sl),
            ("tl", to),
            ("q", text),
        ])
        .send()
        .await
        .ok()?;
    if resp.status().as_u16() != 200 {
        return None;
    }
    let bytes = read_bounded(resp, MAX_RESPONSE_BYTES).await.ok()?;
    parse_google_response(&bytes)
}

async fn mymemory_translate_text(
    transport: &Transport,
    text: &str,
    from: &str,
    to: &str,
) -> Option<String> {
    let langpair = format!("{from}|{to}");
    let resp = transport
        .client
        .get(MYMEMORY_URL)
        .timeout(REQUEST_TIMEOUT)
        .header(USER_AGENT, AGENT)
        .header(ACCEPT, "application/json")
        .query(&[("q", text), ("langpair", langpair.as_str())])
        .send()
        .await
        .ok()?;
    if resp.status().as_u16() != 200 {
        return None;
    }
    let bytes = read_bounded(resp, MAX_RESPONSE_BYTES).await.ok()?;
    parse_mymemory_response(&bytes)
}

async fn translate_batch_google(
    transport: &Transport,
    batch: &[String],
    from: Option<&str>,
    to: &str,
) -> Option<Vec<String>> {
    if batch.len() == 1 {
        let translated = google_translate_text(transport, &batch[0], from, to).await?;
        return Some(vec![translated.replace(['\r', '\n'], " ").trim().to_owned()]);
    }
    let joined = batch.join("\n");
    let translated = google_translate_text(transport, &joined, from, to).await?;
    let split: Vec<String> = translated
        .replace("\r\n", "\n")
        .replace('\r', "\n")
        .split('\n')
        .map(|s| s.trim().to_owned())
        .collect();
    if split.len() == batch.len() {
        return Some(split);
    }
    // Line count mismatch: fall back to line-by-line requests for this batch so
    // translated rows stay strictly aligned with original lines.
    let mut aligned = Vec::with_capacity(batch.len());
    for line in batch {
        let one = google_translate_text(transport, line, from, to).await?;
        aligned.push(one.replace(['\r', '\n'], " ").trim().to_owned());
    }
    Some(aligned)
}

async fn translate_batch_mymemory(
    transport: &Transport,
    batch: &[String],
    from: &str,
    to: &str,
) -> Option<Vec<String>> {
    if batch.len() == 1 {
        let translated = mymemory_translate_text(transport, &batch[0], from, to).await?;
        return Some(vec![translated.replace(['\r', '\n'], " ").trim().to_owned()]);
    }
    let joined = batch.join("\n");
    if let Some(translated) = mymemory_translate_text(transport, &joined, from, to).await {
        let split: Vec<String> = translated
            .replace("\r\n", "\n")
            .replace('\r', "\n")
            .split('\n')
            .map(|s| s.trim().to_owned())
            .collect();
        if split.len() == batch.len() {
            return Some(split);
        }
    }
    let mut aligned = Vec::with_capacity(batch.len());
    for line in batch {
        let one = mymemory_translate_text(transport, line, from, to).await?;
        aligned.push(one.replace(['\r', '\n'], " ").trim().to_owned());
    }
    Some(aligned)
}

pub(super) async fn translate_lyrics(
    transport: &Transport,
    request: &Value,
) -> Result<Value, YoutubeError> {
    let parsed: TranslateRequest =
        serde_json::from_value(request.clone()).map_err(|_| YoutubeError::InvalidRequest)?;
    if parsed.lines.is_empty()
        || parsed.lines.len() > MAX_LINES
        || !is_supported_language(&parsed.to)
    {
        return Err(YoutubeError::InvalidRequest);
    }
    let total_bytes: usize = parsed.lines.iter().map(String::len).sum();
    if total_bytes > MAX_TOTAL_BYTES
        || parsed
            .lines
            .iter()
            .any(|line| line.len() > MAX_LINE_BYTES || line.contains('\0'))
    {
        return Err(YoutubeError::InvalidRequest);
    }

    let to_code = api_language_code(&parsed.to).ok_or(YoutubeError::InvalidRequest)?;
    let from_code = api_language_code(&parsed.from);

    // Deduplicate sung lines while preserving exact line positions (and leaving
    // blank/instrumental lines untranslated as "").
    let mut unique_lines: Vec<String> = Vec::new();
    let mut unique_index: HashMap<String, usize> = HashMap::new();
    let mut line_map: Vec<Option<usize>> = Vec::with_capacity(parsed.lines.len());
    for raw in &parsed.lines {
        let cleaned = raw.replace(['\r', '\n'], " ").trim().to_owned();
        if !is_sung_line(&cleaned) {
            line_map.push(None);
            continue;
        }
        let idx = if let Some(&existing) = unique_index.get(&cleaned) {
            existing
        } else {
            let next = unique_lines.len();
            unique_index.insert(cleaned.clone(), next);
            unique_lines.push(cleaned);
            next
        };
        line_map.push(Some(idx));
    }

    if unique_lines.is_empty() {
        return Ok(json!({
            "translations": vec![String::new(); parsed.lines.len()],
            "provider": "none",
        }));
    }

    let mut translated_unique = Vec::with_capacity(unique_lines.len());
    let mut provider = "google";
    let mut google_ok = true;
    for batch in chunk_lines(
        &unique_lines,
        MAX_GOOGLE_ENCODED_QUERY,
        MAX_TOTAL_BYTES,
        MAX_GOOGLE_BATCH_LINES,
    ) {
        if let Some(done) = translate_batch_google(transport, batch, from_code, to_code).await {
            translated_unique.extend(done);
        } else {
            google_ok = false;
            break;
        }
    }

    if !google_ok {
        let Some(src) = from_code.filter(|&src| src != to_code) else {
            return Err(YoutubeError::Network);
        };
        translated_unique.clear();
        provider = "mymemory";
        for batch in chunk_lines(
            &unique_lines,
            MAX_GOOGLE_ENCODED_QUERY,
            MAX_MYMEMORY_BYTES,
            MAX_MYMEMORY_BATCH_LINES,
        ) {
            let Some(done) = translate_batch_mymemory(transport, batch, src, to_code).await else {
                return Err(YoutubeError::Network);
            };
            translated_unique.extend(done);
        }
    }

    if translated_unique.len() != unique_lines.len() {
        return Err(YoutubeError::Response);
    }

    let out: Vec<String> = line_map
        .into_iter()
        .map(|slot| slot.map(|idx| translated_unique[idx].clone()).unwrap_or_default())
        .collect();
    Ok(json!({
        "translations": out,
        "provider": provider,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_google_response_shapes() {
        let auto_reply = r#"[["こんにちは世界\nさようなら","en"]]"#.as_bytes();
        assert_eq!(
            parse_google_response(auto_reply).as_deref(),
            Some("こんにちは世界\nさようなら")
        );

        let fixed_reply = r#"["Hello world\nGoodbye"]"#.as_bytes();
        assert_eq!(
            parse_google_response(fixed_reply).as_deref(),
            Some("Hello world\nGoodbye")
        );

        let multi = r#"[["一行目","en"],["二行目","en"]]"#.as_bytes();
        assert_eq!(parse_google_response(multi).as_deref(), Some("一行目\n二行目"));

        assert_eq!(parse_google_response(b"[]"), None);
        assert_eq!(parse_google_response(b"not json"), None);
    }

    #[test]
    fn parses_mymemory_and_rejects_quota_warnings() {
        let ok = r#"{"responseStatus":200,"responseData":{"translatedText":"こんにちは世界"}}"#
            .as_bytes();
        assert_eq!(
            parse_mymemory_response(ok).as_deref(),
            Some("こんにちは世界")
        );

        let warning = r#"{"responseStatus":200,"responseData":{"translatedText":"MYMEMORY WARNING: YOU USED ALL AVAILABLE FREE TRANSLATIONS"}}"#
            .as_bytes();
        assert_eq!(parse_mymemory_response(warning), None);

        let error = r#"{"responseStatus":429,"responseData":{"translatedText":"limit"}}"#.as_bytes();
        assert_eq!(parse_mymemory_response(error), None);
    }

    #[test]
    fn chunks_cjk_lines_within_encoded_url_budget() {
        let lines: Vec<String> = (0..40)
            .map(|i| format!("静かな夜の街を歩いていく{i}"))
            .collect();
        let batches = chunk_lines(&lines, MAX_GOOGLE_ENCODED_QUERY, MAX_TOTAL_BYTES, MAX_GOOGLE_BATCH_LINES);
        assert!(batches.len() >= 2);
        let flattened: Vec<&String> = batches.iter().flat_map(|b| b.iter()).collect();
        assert_eq!(flattened.len(), lines.len());
        for batch in batches {
            assert!(batch.len() <= MAX_GOOGLE_BATCH_LINES);
            let joined = batch.join("\n");
            assert!(encoded_query_len(&joined) <= MAX_GOOGLE_ENCODED_QUERY);
        }
    }

    #[test]
    fn validates_language_codes_and_maps_chinese() {
        assert_eq!(api_language_code("ja"), Some("ja"));
        assert_eq!(api_language_code("zh"), Some("zh-CN"));
        assert_eq!(api_language_code("id"), Some("id"));
        assert_eq!(api_language_code("xx"), None);
        assert!(is_supported_language("pt"));
        assert!(!is_supported_language(""));
    }
}
