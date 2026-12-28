// SPDX-License-Identifier: GPL-3.0-or-later

//! myTyping (`typing.twi1.me`): community Japanese / Vocaloid / anime typing
//! games that carry full plain-text lyrics for songs often absent from Western
//! databases. Plain lyrics flow directly into Material Audio's AI timing
//! alignment and support cover-song normalized title fallback.

use std::{
    collections::{BTreeMap, HashSet},
    sync::LazyLock,
    time::{SystemTime, UNIX_EPOCH},
};

use regex::Regex;
use reqwest::header::{ACCEPT, CONTENT_TYPE, ORIGIN, REFERER, USER_AGENT};
use serde_json::Value;

use super::{
    AGENT, Evidence, Found, Provider, Signature, Transport, YoutubeError, artist_matches,
    normalize, recording_artist_matches, request_lyrics, strip_html_tags,
    title_matches_with_variants, url_encode, valid_lyrics,
};

const MYTYPING_BASE: &str = "https://typing.twi1.me";
const MAX_QUERY_CHARS: usize = 160;
const MAX_QUESTIONS: usize = 700;
const MAX_PLAIN_BYTES: usize = 60_000;
const MIN_LINES: usize = 4;
const FULL_SONG_MIN_LINES: usize = 16;
const MAX_CANDIDATES_TO_FETCH: usize = 5;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct SearchHit {
    pub id: String,
    pub title: String,
}

fn fold_width_lower(text: &str) -> String {
    text.chars()
        .map(|ch| match ch {
            '\u{FF01}'..='\u{FF5E}' => char::from_u32(ch as u32 - 0xFEE0).unwrap_or(ch),
            '\u{3000}' => ' ',
            _ => ch,
        })
        .collect::<String>()
        .to_lowercase()
}

/// Parses search cards from `https://typing.twi1.me/list/?keyword=...`.
/// Each card has two `<a href="/game/{id}">` links (the first wraps an image
/// with empty inner text, the second sits inside `<p class="gameTitle">`).
pub(super) fn parse_search_results(html: &str) -> Vec<SearchHit> {
    static GAME_TITLE_LINK: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"(?is)<p\b[^>]*\bclass="[^"]*\bgameTitle\b[^"]*"[^>]*>\s*<a\b[^>]*\bhref="/game/(\d{1,12})"[^>]*>(.*?)</a>"#).unwrap()
    });
    static ANY_GAME_LINK: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"(?is)<a\b[^>]*\bhref="/game/(\d{1,12})"[^>]*>(.*?)</a>"#).unwrap()
    });

    let mut seen = HashSet::new();
    let mut hits = Vec::new();
    for regex in [&*GAME_TITLE_LINK, &*ANY_GAME_LINK] {
        for cap in regex.captures_iter(html) {
            let id = &cap[1];
            if id.is_empty() || id.len() > 12 || !id.bytes().all(|b| b.is_ascii_digit()) {
                continue;
            }
            let title = strip_html_tags(&cap[2])
                .split_whitespace()
                .collect::<Vec<_>>()
                .join(" ");
            if title.is_empty() || !seen.insert(id.to_owned()) {
                continue;
            }
            hits.push(SearchHit {
                id: id.to_owned(),
                title,
            });
            if hits.len() >= 40 {
                return hits;
            }
        }
        if !hits.is_empty() {
            break;
        }
    }
    hits
}

pub(super) fn is_excerpt_title(title: &str) -> bool {
    let lower = fold_width_lower(title);
    const MARKERS: &[&str] = &[
        "サビのみ",
        "サビだけ",
        "さびのみ",
        "さびだけ",
        "サビタイピング",
        "サビ ",
        "60秒",
        "30秒",
        "1分チャレンジ",
        "チャレンジ",
        "1番のみ",
        "一番のみ",
        "1番だけ",
        "一番だけ",
        "2番のみ",
        "二番のみ",
        "ワンコーラス",
        "1コーラス",
        "ワンハーフ",
        "ショート",
        "short",
        "tvサイズ",
        "tv size",
        "tv版",
        "テレビサイズ",
        "一文",
        "メドレー",
        "medley",
        "ダイジェスト",
        "耐久",
        "早口",
    ];
    MARKERS.iter().any(|marker| lower.contains(marker))
        || lower.ends_with("サビ")
        || lower.ends_with("さび")
        || lower.ends_with("1番")
        || lower.ends_with("一番")
}

fn has_full_marker(title: &str) -> bool {
    let lower = fold_width_lower(title);
    lower.contains("フル")
        || lower.contains("full")
        || lower.contains("全歌詞")
        || lower.contains("ぜんかし")
}

/// Strips typing-game boilerplate ("歌詞", "タイピング", "フル", "typing game", etc.)
/// so candidate titles can be matched against the requested song title.
pub(super) fn clean_game_title(raw: &str) -> String {
    static BOILERPLATE: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)(?:タイピングゲーム|タイピング|歌詞|サビのみ|サビだけ|さびのみ|さびだけ|サビタイピング|60秒チャレンジ|30秒チャレンジ|1分チャレンジ|60秒|30秒|チャレンジ|1番のみ|一番のみ|1番だけ|一番だけ|2番のみ|二番のみ|ワンコーラス|1コーラス|ワンハーフ|ショート|tvサイズ|tv\s*size|tv版|テレビサイズ|一文|サビメドレー|メドレー|ダイジェスト|フルバージョン|フルver\.?|フル|全歌詞|typing\s*game|typing|lyrics?|full\s*(?:ver(?:sion)?\.?|size)?|short|medley|game)").unwrap()
    });
    static BRACKET_NOISE: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"[\[（(【〔][^\]）)】〕]{1,80}[\]）)】〕]").unwrap()
    });

    let folded = fold_width_lower(raw);
    let without_noise_brackets = BRACKET_NOISE.replace_all(&folded, |caps: &regex::Captures<'_>| {
        let inner = &caps[0];
        if BOILERPLATE.is_match(inner) || is_excerpt_title(inner) {
            String::new()
        } else {
            inner.to_owned()
        }
    });
    let stripped = BOILERPLATE.replace_all(&without_noise_brackets, " ");
    stripped
        .trim()
        .trim_matches([' ', '-', '–', '—', '/', '|', '・', '!', '！'])
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

/// Character bigram Dice similarity on normalized strings, returning 1.0 for
/// exact matches and requiring exactness for very short (<= 2 char) titles.
fn title_similarity(target: &str, candidate: &str) -> f64 {
    let na = normalize(target);
    let nb = normalize(candidate);
    if na.is_empty() || nb.is_empty() {
        return 0.0;
    }
    if na == nb || title_matches_with_variants(target, candidate) {
        return 1.0;
    }
    let ca: Vec<char> = na.chars().collect();
    let cb: Vec<char> = nb.chars().collect();
    if ca.len() <= 2 || cb.len() <= 2 {
        return 0.0;
    }
    let mut bigrams_a: BTreeMap<(char, char), usize> = BTreeMap::new();
    for pair in ca.windows(2) {
        *bigrams_a.entry((pair[0], pair[1])).or_default() += 1;
    }
    let mut shared = 0usize;
    for pair in cb.windows(2) {
        if let Some(count) = bigrams_a.get_mut(&(pair[0], pair[1]))
            && *count > 0
        {
            *count -= 1;
            shared += 1;
        }
    }
    let total = (ca.len() - 1) + (cb.len() - 1);
    (2.0 * shared as f64) / total as f64
}

fn best_title_similarity(target: &str, raw_card_title: &str) -> f64 {
    let cleaned = clean_game_title(raw_card_title);
    let mut best = title_similarity(target, &cleaned);
    for sep in ['｜', '|', '/', '／', '-', '–', '—'] {
        if let Some((left, right)) = cleaned.split_once(sep) {
            best = best
                .max(title_similarity(target, left.trim()))
                .max(title_similarity(target, right.trim()));
        }
        if let Some((left, right)) = raw_card_title.split_once(sep) {
            best = best
                .max(title_similarity(target, &clean_game_title(left)))
                .max(title_similarity(target, &clean_game_title(right)));
        }
    }
    best
}

pub(super) fn rank_hits(
    hits: Vec<SearchHit>,
    target_title: &str,
    artist_hint: Option<&str>,
) -> Vec<SearchHit> {
    let norm_artist = artist_hint
        .map(normalize)
        .filter(|name| !name.is_empty());
    let mut scored: Vec<(i32, usize, SearchHit)> = hits
        .into_iter()
        .enumerate()
        .filter_map(|(order, hit)| {
            let sim = best_title_similarity(target_title, &hit.title);
            if sim < 0.67 {
                return None;
            }
            let excerpt = is_excerpt_title(&hit.title);
            let mut score = (sim * 100.0).round() as i32;
            if excerpt {
                score -= 80;
            } else {
                score += 60;
            }
            if has_full_marker(&hit.title) {
                score += 30;
            }
            if let Some(artist) = &norm_artist
                && normalize(&hit.title).contains(artist.as_str())
            {
                score += 25;
            }
            Some((score, order, hit))
        })
        .collect();
    scored.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
    scored.into_iter().map(|(_, _, hit)| hit).collect()
}

#[derive(Debug, PartialEq, Eq)]
pub(super) struct ParsedGame {
    pub lyrics: String,
    pub line_count: usize,
    pub excerpt: bool,
}

fn sanitize_question_text(raw: &str) -> String {
    let stripped = strip_html_tags(raw);
    stripped
        .chars()
        .filter(|&ch| {
            let code = ch as u32;
            !(code <= 0x08 || code == 0x0B || code == 0x0C || (0x0E..=0x1F).contains(&code) || code == 0x7F)
        })
        .collect()
}

/// Parses a `/game-json` response, verifying title (and artist when
/// `artist_check` is provided and `musicInfo` has artist credits).
pub(super) fn parse_game_json(
    body: &[u8],
    target_title: &str,
    card_title: &str,
    artist_check: Option<&Signature<'_>>,
) -> Option<ParsedGame> {
    let root: Value = serde_json::from_slice(body).ok()?;
    let status = root.get("status").and_then(Value::as_str)?;
    if !status.eq_ignore_ascii_case("ok") {
        return None;
    }
    let data = root.get("data")?.as_object()?;
    let data_title = data
        .get("title")
        .and_then(Value::as_str)
        .unwrap_or(card_title);

    // `musicInfo` can be null, an empty array [], or an object.
    let music_info = data.get("musicInfo").and_then(Value::as_object);
    let info_title = music_info
        .and_then(|info| info.get("title"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty());

    let title_ok = if let Some(info_title) = info_title {
        normalize(info_title) == normalize(target_title)
            || title_matches_with_variants(target_title, info_title)
    } else {
        best_title_similarity(target_title, data_title) >= 0.67
            || best_title_similarity(target_title, card_title) >= 0.67
    };
    if !title_ok {
        return None;
    }

    if let Some(signature) = artist_check
        && let Some(info) = music_info
    {
        let info_artists: Vec<&str> = ["singer", "writer", "composer"]
            .into_iter()
            .filter_map(|key| info.get(key).and_then(Value::as_str))
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .collect();
        if !info_artists.is_empty() {
            let credited = signature.credited_artist();
            let matched = info_artists.iter().any(|candidate| {
                recording_artist_matches(signature, candidate)
                    || artist_matches(&credited, candidate)
                    || artist_matches(signature.artist, candidate)
            });
            if !matched {
                return None;
            }
        }
    }

    let questions = data.get("questions")?.as_array()?;
    let mut lines: Vec<String> = Vec::new();
    let mut total_bytes = 0usize;
    for question in questions.iter().take(MAX_QUESTIONS) {
        let Some(kanji) = question.get("kanji").and_then(Value::as_str) else {
            continue;
        };
        let cleaned = sanitize_question_text(kanji);
        for subline in cleaned.lines() {
            let line = subline.trim();
            if line.is_empty() {
                continue;
            }
            let added = line.len() + usize::from(!lines.is_empty());
            if total_bytes + added > MAX_PLAIN_BYTES {
                break;
            }
            total_bytes += added;
            lines.push(line.to_owned());
        }
        if total_bytes >= MAX_PLAIN_BYTES {
            break;
        }
    }
    if lines.len() < MIN_LINES {
        return None;
    }
    let lyrics = lines.join("\n");
    if !valid_lyrics(&lyrics) {
        return None;
    }
    let excerpt = is_excerpt_title(card_title) || is_excerpt_title(data_title);
    Some(ParsedGame {
        line_count: lines.len(),
        lyrics,
        excerpt,
    })
}

async fn search_cards(transport: &Transport, keyword: &str) -> Result<Vec<SearchHit>, YoutubeError> {
    let trimmed: String = keyword.trim().chars().take(MAX_QUERY_CHARS).collect();
    if trimmed.is_empty() {
        return Ok(Vec::new());
    }
    let resp = request_lyrics(
        transport,
        Provider::MyTyping,
        transport
            .client
            .get(format!("{MYTYPING_BASE}/list/"))
            .header(USER_AGENT, AGENT)
            .header(ACCEPT, "text/html,application/xhtml+xml")
            .query(&[("keyword", trimmed.as_str())]),
    )
    .await?;
    match resp.status().as_u16() {
        200 => {
            let bytes = resp.read().await?;
            let Ok(html) = String::from_utf8(bytes) else {
                return Ok(Vec::new());
            };
            Ok(parse_search_results(&html))
        }
        404 | 429 | 503 => Ok(Vec::new()),
        code => Err(YoutubeError::HttpStatus(code)),
    }
}

async fn fetch_game(transport: &Transport, id: &str) -> Result<Option<Vec<u8>>, YoutubeError> {
    let now_ms = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_millis());
    let body = format!("gameId={}&t={now_ms}", url_encode(id));
    let resp = request_lyrics(
        transport,
        Provider::MyTyping,
        transport
            .client
            .post(format!("{MYTYPING_BASE}/game-json"))
            .header(USER_AGENT, AGENT)
            .header(ORIGIN, MYTYPING_BASE)
            .header(REFERER, format!("{MYTYPING_BASE}/game/{id}"))
            .header(CONTENT_TYPE, "application/x-www-form-urlencoded")
            .body(body),
    )
    .await?;
    match resp.status().as_u16() {
        200 => Ok(Some(resp.read().await?)),
        404 | 429 | 503 => Ok(None),
        code => Err(YoutubeError::HttpStatus(code)),
    }
}

async fn lookup_inner(
    transport: &Transport,
    target_title: &str,
    artist_hint: Option<&str>,
    artist_check: Option<&Signature<'_>>,
    evidence: Evidence,
) -> Result<Found, YoutubeError> {
    let mut hits = search_cards(transport, target_title).await?;
    let mut ranked = rank_hits(hits.clone(), target_title, artist_hint);

    // If top cards are all partial excerpts (e.g. chorus challenges) or none matched,
    // retry with "<title> フル" to surface full-song games.
    if ranked.is_empty() || ranked.iter().take(3).all(|hit| is_excerpt_title(&hit.title)) {
        let full_query = format!("{} フル", target_title.trim());
        if let Ok(extra) = search_cards(transport, &full_query).await {
            let mut seen: HashSet<String> = hits.iter().map(|h| h.id.clone()).collect();
            for hit in extra {
                if seen.insert(hit.id.clone()) {
                    hits.push(hit);
                }
            }
            ranked = rank_hits(hits, target_title, artist_hint);
        }
    }

    let mut best: Option<ParsedGame> = None;
    for hit in ranked.into_iter().take(MAX_CANDIDATES_TO_FETCH) {
        let Ok(Some(body)) = fetch_game(transport, &hit.id).await else {
            continue;
        };
        let Some(parsed) = parse_game_json(&body, target_title, &hit.title, artist_check) else {
            continue;
        };
        if !parsed.excerpt && parsed.line_count >= FULL_SONG_MIN_LINES {
            return Ok(Found {
                plain: Some(parsed.lyrics),
                evidence,
                ..Found::default()
            });
        }
        let better = best.as_ref().is_none_or(|current| {
            (!parsed.excerpt, parsed.line_count) > (!current.excerpt, current.line_count)
        });
        if better {
            best = Some(parsed);
        }
    }

    Ok(best.map_or_else(Found::default, |parsed| Found {
        plain: Some(parsed.lyrics),
        evidence,
        ..Found::default()
    }))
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
    lookup_inner(
        transport,
        &clean_title,
        Some(credited.as_ref()),
        Some(signature),
        Evidence::Recording,
    )
    .await
}

pub(super) async fn lookup_title_only(
    transport: &Transport,
    target_title: &str,
    original_artist_hint: Option<&str>,
) -> Result<Found, YoutubeError> {
    lookup_inner(
        transport,
        target_title,
        original_artist_hint,
        None,
        Evidence::OriginalWork,
    )
    .await
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_sig(title: &'static str, artist: &'static str) -> Signature<'static> {
        Signature {
            title,
            artist,
            album: "",
            duration_ms: 176_000,
            video_id: "",
            providers: None,
        }
    }

    #[test]
    fn parses_game_title_links_skipping_empty_image_anchors() {
        let html = r#"
            <div class="card">
                <a href="/game/500162"><img src="/thumb/500162.jpg" alt=""></a>
                <p class="gameTitle"><a href="/game/500162">ロウワー｜ぬゆり</a></p>
            </div>
            <div class="card">
                <a href="/game/123456"><img src="/thumb/123456.jpg"></a>
                <p class="gameTitle"><a href="/game/123456">ロウワー サビのみ 60秒チャレンジ</a></p>
            </div>
            <div class="card">
                <p class="gameTitle"><a href="/game/notdigits">Invalid</a></p>
            </div>
        "#;
        let hits = parse_search_results(html);
        assert_eq!(
            hits,
            vec![
                SearchHit {
                    id: "500162".into(),
                    title: "ロウワー｜ぬゆり".into(),
                },
                SearchHit {
                    id: "123456".into(),
                    title: "ロウワー サビのみ 60秒チャレンジ".into(),
                },
            ]
        );
    }

    #[test]
    fn ranks_full_song_above_chorus_excerpts() {
        let hits = vec![
            SearchHit {
                id: "1".into(),
                title: "メズマライザー サビのみ 60秒チャレンジ".into(),
            },
            SearchHit {
                id: "2".into(),
                title: "メズマライザー 1番のみ".into(),
            },
            SearchHit {
                id: "3".into(),
                title: "【フル】メズマライザー 歌詞タイピング".into(),
            },
            SearchHit {
                id: "4".into(),
                title: "全然違う曲のタイピング".into(),
            },
        ];
        let ranked = rank_hits(hits, "メズマライザー", Some("サツキ"));
        assert_eq!(ranked.len(), 3);
        assert_eq!(ranked[0].id, "3");
        assert!(is_excerpt_title(&ranked[1].title));
        assert!(is_excerpt_title(&ranked[2].title));
    }

    #[test]
    fn parses_game_json_with_music_info_and_cover_mode() {
        let body = r#"{
            "status": "OK",
            "data": {
                "gameId": "500162",
                "title": "ロウワー｜ぬゆり",
                "isLinkedSong": "1",
                "musicInfo": {
                    "title": "ロウワー",
                    "writer": "ぬゆり",
                    "composer": "ぬゆり",
                    "singer": "ぬゆり"
                },
                "questions": [
                    {"kanji": "僕らはいつも<b>ここで</b>", "kana": "ぼくらはいつもここで", "playTime": "0.0", "questionNo": "1"},
                    {"kanji": "遠回りをして\u0007", "kana": "とおまわりをして", "playTime": "0.0", "questionNo": "2"},
                    {"kanji": "   ", "kana": "", "playTime": "0.0", "questionNo": "3"},
                    {"kanji": "ただ手を伸ばして", "kana": "ただてをのばして", "playTime": "0.0", "questionNo": "4"},
                    {"kanji": "夜を越えていく", "kana": "よるをこえていく", "playTime": "0.0", "questionNo": "5"}
                ]
            }
        }"#
        .as_bytes();

        // Primary lookup with matching artist succeeds.
        let orig = test_sig("ロウワー", "ぬゆり");
        let parsed = parse_game_json(body, "ロウワー", "ロウワー｜ぬゆり", Some(&orig)).unwrap();
        assert_eq!(parsed.line_count, 4);
        assert!(!parsed.excerpt);
        assert_eq!(
            parsed.lyrics,
            "僕らはいつも ここで\n遠回りをして\nただ手を伸ばして\n夜を越えていく"
        );

        // Primary lookup with mismatched cover uploader rejects.
        let cover = test_sig("ロウワー / 小春六花AI 【cover】", "uzukuma");
        assert!(parse_game_json(body, "ロウワー", "ロウワー｜ぬゆり", Some(&cover)).is_none());

        // Title-only cover fallback (artist_check = None) succeeds!
        let fallback = parse_game_json(body, "ロウワー", "ロウワー｜ぬゆり", None).unwrap();
        assert_eq!(fallback.line_count, 4);

        // Empty array `musicInfo: []` or empty singer with matching writer is handled safely.
        let empty_singer = r#"{
            "status": "OK",
            "data": {
                "title": "メズマライザー 歌詞タイピング",
                "musicInfo": {"title": "メズマライザー", "writer": "サツキ", "composer": "サツキ", "singer": ""},
                "questions": [
                    {"kanji": "一行目"},
                    {"kanji": "二行目"},
                    {"kanji": "三行目"},
                    {"kanji": "四行目"}
                ]
            }
        }"#
        .as_bytes();
        let mez = test_sig("メズマライザー", "サツキ");
        assert!(
            parse_game_json(empty_singer, "メズマライザー", "メズマライザー 歌詞タイピング", Some(&mez))
                .is_some()
        );

        let array_info = r#"{
            "status": "OK",
            "data": {
                "title": "メズマライザー フル",
                "musicInfo": [],
                "questions": [
                    {"kanji": "一行目"},
                    {"kanji": "二行目"},
                    {"kanji": "三行目"},
                    {"kanji": "四行目"}
                ]
            }
        }"#
        .as_bytes();
        assert!(
            parse_game_json(array_info, "メズマライザー", "メズマライザー フル", Some(&mez))
                .is_some()
        );
    }
}
