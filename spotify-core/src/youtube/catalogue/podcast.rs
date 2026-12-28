// SPDX-License-Identifier: GPL-3.0-or-later
//
// YouTube Music podcasts hub, library podcasts, show details/episodes, save/unsave,
// and podcasts/episodes search filters. Live-verified InnerTube WEB_REMIX endpoints
// (browse params & filter tokens inspired by MusicBeatSP & Metrolist; clean-room Rust).

use super::{
    Session, Song, YoutubeError, artwork, browse_sections, duration_millis, is_live, is_video_id,
    playable_media_id, request_cursor, runs_text, valid_id, watch_endpoint,
};
use serde_json::{Value, json};
use std::collections::HashSet;
use ytmapi_rs::{
    common::{LikeStatus, PlaylistID, YoutubeID},
    query::{PostQuery, RatePlaylistQuery},
};

pub(super) const PODCASTS_HOME_PARAMS: &str = "ggMGSgQIDBAD";
pub(super) const SEARCH_PODCASTS_PARAMS: &str = "EgWKAQJQAWoIEAUQCRADEBU%3D";
pub(super) const SEARCH_EPISODES_PARAMS: &str = "EgWKAQJIAWoIEAUQCRADEBU%3D";

pub(super) fn operation(op: &str) -> bool {
    matches!(
        op,
        "podcasts" | "libraryPodcasts" | "podcast" | "podcastSave" | "podcastUnsave"
    )
}

pub(super) fn valid_podcast_id(id: &str) -> bool {
    id.starts_with("MPSP") && id.len() >= 6 && valid_id(id)
}

fn request_podcast_id<'a>(request: &'a Value) -> Result<&'a str, YoutubeError> {
    let raw = request
        .get("id")
        .and_then(Value::as_str)
        .map(str::trim)
        .ok_or(YoutubeError::InvalidRequest)?;
    let id = raw.strip_prefix("youtube:podcast:").unwrap_or(raw);
    valid_podcast_id(id)
        .then_some(id)
        .ok_or(YoutubeError::InvalidRequest)
}

/// Converts an `MPSP...` podcast show ID into the underlying playlist ID used by
/// YouTube Music's `RatePlaylistQuery` (stripping `MPSP` and optional `VL`).
pub(super) fn rate_playlist_id(id: &str) -> Option<&str> {
    let stripped = id.strip_prefix("MPSP")?;
    let stripped = stripped.strip_prefix("VL").unwrap_or(stripped);
    (!stripped.is_empty() && valid_id(stripped)).then_some(stripped)
}

/// Parses both colon timestamps (`1:23:45`, `45:12`) and localized human-formatted
/// podcast durations (`" • 2 hr 33 min"`, `"2時間33分"`, `"45 min"`, `"1 Std. 15 Min."`,
/// `"2 ч 10 мин"`) into milliseconds.
pub(super) fn parse_human_duration_ms(text: &str) -> u32 {
    for token in text.split(|ch: char| ch.is_whitespace() || matches!(ch, '•' | '·' | '|' | ',')) {
        let trimmed = token.trim();
        if trimmed.contains(':') {
            let ms = duration_millis(trimmed);
            if ms > 0 {
                return ms;
            }
        }
    }

    let mut total_secs: u64 = 0;
    let mut matched_any = false;
    let mut chars = text.char_indices().peekable();

    while let Some(&(_, ch)) = chars.peek() {
        if !ch.is_ascii_digit() {
            chars.next();
            continue;
        }
        let num_start = chars.peek().unwrap().0;
        let mut num_end = num_start;
        while let Some(&(idx, d)) = chars.peek() {
            if d.is_ascii_digit() {
                num_end = idx + d.len_utf8();
                chars.next();
            } else {
                break;
            }
        }
        let Ok(value) = text[num_start..num_end].parse::<u64>() else {
            continue;
        };

        // Skip whitespace between number and unit (handles both "2 hr" and "2時間").
        while let Some(&(_, ws)) = chars.peek() {
            if ws.is_whitespace() {
                chars.next();
            } else {
                break;
            }
        }

        let Some(&(unit_start, first_unit)) = chars.peek() else {
            break;
        };
        let unit_end = if matches!(first_unit, '時' | '分' | '秒') {
            if first_unit == '時' {
                chars.next();
                let mut end = unit_start + first_unit.len_utf8();
                if let Some(&(idx2, '間')) = chars.peek() {
                    end = idx2 + '間'.len_utf8();
                    chars.next();
                }
                end
            } else {
                chars.next();
                unit_start + first_unit.len_utf8()
            }
        } else {
            let mut end = unit_start;
            while let Some(&(idx, u)) = chars.peek() {
                if u.is_alphabetic() || u == '.' {
                    end = idx + u.len_utf8();
                    chars.next();
                } else {
                    break;
                }
            }
            end
        };

        if unit_end == unit_start {
            continue;
        }
        let unit = text[unit_start..unit_end]
            .trim_end_matches('.')
            .to_lowercase();
        let multiplier: u64 = match unit.as_str() {
            "hr" | "hrs" | "hour" | "hours" | "h" | "std" | "stunde" | "stunden" | "ч"
            | "час" | "часа" | "часов" | "時間" | "時" => 3600,
            "min" | "mins" | "minute" | "minutes" | "m" | "minuten" | "мин" | "分" => 60,
            "sec" | "secs" | "second" | "seconds" | "s" | "sek" | "sekunde" | "sekunden"
            | "сек" | "秒" => 1,
            _ => continue,
        };
        if let Some(added) = value.checked_mul(multiplier)
            && let Some(next) = total_secs.checked_add(added)
        {
            total_secs = next;
            matched_any = true;
        }
    }

    if !matched_any || total_secs == 0 {
        return 0;
    }
    total_secs
        .checked_mul(1000)
        .filter(|ms| *ms <= i32::MAX as u64)
        .map(|ms| ms as u32)
        .unwrap_or_default()
}

fn clean_cursor(value: Option<&str>) -> Option<String> {
    value
        .filter(|token| {
            !token.is_empty()
                && token.len() <= 8192
                && token.bytes().all(|ch| ch.is_ascii_graphic())
        })
        .map(str::to_owned)
}

fn shelf_continuation(container: &Value) -> Option<String> {
    let from_header = container
        .pointer("/continuations/0/nextContinuationData/continuation")
        .and_then(Value::as_str);
    if let Some(token) = clean_cursor(from_header) {
        return Some(token);
    }
    let rows = container
        .get("contents")
        .or_else(|| container.get("items"))
        .and_then(Value::as_array)?;
    for row in rows.iter().rev() {
        let token = row
            .pointer("/continuationItemRenderer/continuationEndpoint/continuationCommand/token")
            .and_then(Value::as_str);
        if let Some(token) = clean_cursor(token) {
            return Some(token);
        }
    }
    None
}

fn section_list_continuation(raw: &Value) -> Option<String> {
    for path in [
        "/continuationContents/sectionListContinuation/continuations/0/nextContinuationData/continuation",
        "/contents/singleColumnBrowseResultsRenderer/tabs/0/tabRenderer/content/sectionListRenderer/continuations/0/nextContinuationData/continuation",
        "/contents/twoColumnBrowseResultsRenderer/secondaryContents/sectionListRenderer/continuations/0/nextContinuationData/continuation",
        "/contents/twoColumnBrowseResultsRenderer/tabs/0/tabRenderer/content/sectionListRenderer/continuations/0/nextContinuationData/continuation",
    ] {
        if let Some(token) = clean_cursor(raw.pointer(path).and_then(Value::as_str)) {
            return Some(token);
        }
    }
    None
}

fn clean_subtitle_parts(subtitle: &str) -> Vec<&str> {
    subtitle
        .split('•')
        .map(str::trim)
        .filter(|part| {
            !part.is_empty()
                && !matches!(
                    part.to_lowercase().as_str(),
                    "podcast" | "episode" | "ポッドキャスト" | "エピソード"
                )
        })
        .collect()
}

fn find_podcast_browse_id(item: &Value) -> Option<&str> {
    for path in [
        "/navigationEndpoint/browseEndpoint/browseId",
        "/title/runs/0/navigationEndpoint/browseEndpoint/browseId",
        "/flexColumns/0/musicResponsiveListItemFlexColumnRenderer/text/runs/0/navigationEndpoint/browseEndpoint/browseId",
    ] {
        if let Some(id) = item.pointer(path).and_then(Value::as_str)
            && valid_podcast_id(id)
        {
            return Some(id);
        }
    }
    None
}

fn find_parent_podcast(item: &Value) -> Option<(String, String)> {
    // Check secondTitle runs (musicMultiRowListItemRenderer) and flexColumns (musicResponsiveListItemRenderer).
    let run_arrays = [
        item.pointer("/secondTitle/runs").and_then(Value::as_array),
        item.pointer("/subtitle/runs").and_then(Value::as_array),
        item.pointer("/flexColumns/1/musicResponsiveListItemFlexColumnRenderer/text/runs")
            .and_then(Value::as_array),
        item.pointer("/flexColumns/2/musicResponsiveListItemFlexColumnRenderer/text/runs")
            .and_then(Value::as_array),
    ];
    for runs in run_arrays.into_iter().flatten() {
        for run in runs {
            if let Some(id) = run
                .pointer("/navigationEndpoint/browseEndpoint/browseId")
                .and_then(Value::as_str)
                && valid_podcast_id(id)
            {
                let name = run
                    .get("text")
                    .and_then(Value::as_str)
                    .unwrap_or_default()
                    .trim()
                    .to_owned();
                return Some((id.to_owned(), name));
            }
        }
    }
    // Check menu items ("Go to podcast").
    if let Some(items) = item
        .pointer("/menu/menuRenderer/items")
        .and_then(Value::as_array)
    {
        for entry in items {
            if let Some(id) = entry
                .pointer("/menuNavigationItemRenderer/navigationEndpoint/browseEndpoint/browseId")
                .and_then(Value::as_str)
                && valid_podcast_id(id)
            {
                return Some((id.to_owned(), String::new()));
            }
        }
    }
    None
}

fn podcast_card_json(
    id: &str,
    name: String,
    host: String,
    cover: Option<String>,
    saved: Option<bool>,
) -> Option<Value> {
    if !valid_podcast_id(id) || name.trim().is_empty() {
        return None;
    }
    let mut obj = json!({
        "kind": "podcast",
        "id": id,
        "uri": format!("youtube:podcast:{id}"),
        "name": name.trim(),
        "ownerName": host.trim(),
        "artworkURL": cover,
    });
    if let Some(saved) = saved {
        obj["saved"] = Value::Bool(saved);
    }
    Some(obj)
}

fn parse_two_row_show(card: &Value, saved: Option<bool>) -> Option<Value> {
    let id = find_podcast_browse_id(card)?;
    let name = card.get("title").map(runs_text).unwrap_or_default();
    let subtitle = card.get("subtitle").map(runs_text).unwrap_or_default();
    let host = clean_subtitle_parts(&subtitle).join(" • ");
    podcast_card_json(id, name, host, artwork(card), saved)
}

fn parse_two_row_episode(card: &Value) -> Option<Song> {
    if is_live(card) {
        return None;
    }
    let video_id = playable_media_id(card)?;
    let title = card.get("title").map(runs_text).unwrap_or_default();
    let title = title.trim().to_owned();
    if title.is_empty() {
        return None;
    }
    let mut song = Song::new(video_id, title)?;
    song.is_episode = true;
    let subtitle = card.get("subtitle").map(runs_text).unwrap_or_default();
    song.duration_ms = parse_human_duration_ms(&subtitle);
    let parts = clean_subtitle_parts(&subtitle);
    let non_duration: Vec<&str> = parts
        .into_iter()
        .filter(|part| parse_human_duration_ms(part) == 0)
        .collect();
    if let Some((show_id, show_name)) = find_parent_podcast(card) {
        song.album_id = show_id.clone();
        song.album_uri = format!("youtube:podcast:{show_id}");
        if !show_name.is_empty() {
            song.album_name = show_name.clone();
            song.artists = show_name;
        }
    }
    if song.artists.is_empty() && !non_duration.is_empty() {
        song.artists = non_duration.join(" • ");
    }
    song.artwork_url = artwork(card);
    Some(song)
}

fn parse_multi_row_episode(
    row: &Value,
    default_show_id: Option<&str>,
    default_show_title: &str,
    default_host: &str,
    default_cover: Option<&str>,
) -> Option<Song> {
    if is_live(row) {
        return None;
    }
    let video_id = row
        .pointer("/onTap/watchEndpoint/videoId")
        .and_then(Value::as_str)
        .filter(|id| is_video_id(id))
        .or_else(|| playable_media_id(row))?;
    let title = row
        .get("title")
        .map(runs_text)
        .unwrap_or_default()
        .trim()
        .to_owned();
    if title.is_empty() {
        return None;
    }
    let mut song = Song::new(video_id, title)?;
    song.is_episode = true;

    let subtitle = row
        .get("subtitle")
        .map(runs_text)
        .unwrap_or_default()
        .trim()
        .to_owned();
    let progress_text = row
        .pointer("/playbackProgress/musicPlaybackProgressRenderer/durationText")
        .map(runs_text)
        .unwrap_or_default();
    let duration_ms = parse_human_duration_ms(&progress_text);
    song.duration_ms = if duration_ms > 0 {
        duration_ms
    } else {
        parse_human_duration_ms(&subtitle)
    };

    let second_title = row
        .get("secondTitle")
        .map(runs_text)
        .unwrap_or_default()
        .trim()
        .to_owned();

    if let Some((show_id, show_name)) = find_parent_podcast(row) {
        song.album_id = show_id.clone();
        song.album_uri = format!("youtube:podcast:{show_id}");
        song.album_name = if !show_name.is_empty() {
            show_name
        } else {
            default_show_title.to_owned()
        };
    } else if let Some(show_id) = default_show_id
        && valid_podcast_id(show_id)
    {
        song.album_id = show_id.to_owned();
        song.album_uri = format!("youtube:podcast:{show_id}");
        song.album_name = default_show_title.to_owned();
    }

    let artist = if !default_host.is_empty() {
        default_host.to_owned()
    } else if !second_title.is_empty() {
        second_title
    } else if !song.album_name.is_empty() {
        song.album_name.clone()
    } else {
        let non_dur: Vec<&str> = clean_subtitle_parts(&subtitle)
            .into_iter()
            .filter(|part| parse_human_duration_ms(part) == 0)
            .collect();
        non_dur.join(" • ")
    };
    song.artists = if !subtitle.is_empty() && !artist.is_empty() && !artist.contains(&subtitle) {
        let date_parts: Vec<&str> = clean_subtitle_parts(&subtitle)
            .into_iter()
            .filter(|part| parse_human_duration_ms(part) == 0)
            .collect();
        if date_parts.is_empty() || date_parts.join(" • ") == artist {
            artist
        } else {
            format!("{artist} • {}", date_parts.join(" • "))
        }
    } else if !artist.is_empty() {
        artist
    } else {
        subtitle
    };

    song.artwork_url = artwork(row).or_else(|| default_cover.map(str::to_owned));
    Some(song)
}

fn parse_mrlir_show(mrlir: &Value, saved: Option<bool>) -> Option<Value> {
    let id = find_podcast_browse_id(mrlir)?;
    let title = mrlir
        .pointer("/flexColumns/0/musicResponsiveListItemFlexColumnRenderer/text")
        .map(runs_text)
        .unwrap_or_default();
    let subtitle = mrlir
        .pointer("/flexColumns/1/musicResponsiveListItemFlexColumnRenderer/text")
        .map(runs_text)
        .unwrap_or_default();
    let host = clean_subtitle_parts(&subtitle).join(" • ");
    podcast_card_json(id, title, host, artwork(mrlir), saved)
}

fn parse_mrlir_episode(
    mrlir: &Value,
    default_show_id: Option<&str>,
    default_show_title: &str,
    default_host: &str,
    default_cover: Option<&str>,
) -> Option<Song> {
    if is_live(mrlir) {
        return None;
    }
    let video_id = playable_media_id(mrlir).or_else(|| {
        watch_endpoint(mrlir)
            .and_then(|ep| ep.get("videoId"))
            .and_then(Value::as_str)
            .filter(|id| is_video_id(id))
    })?;
    let title = mrlir
        .pointer("/flexColumns/0/musicResponsiveListItemFlexColumnRenderer/text")
        .map(runs_text)
        .unwrap_or_default()
        .trim()
        .to_owned();
    if title.is_empty() {
        return None;
    }
    let mut song = Song::new(video_id, title)?;
    song.is_episode = true;

    let col1 = mrlir
        .pointer("/flexColumns/1/musicResponsiveListItemFlexColumnRenderer/text")
        .map(runs_text)
        .unwrap_or_default();
    let col2 = mrlir
        .pointer("/flexColumns/2/musicResponsiveListItemFlexColumnRenderer/text")
        .map(runs_text)
        .unwrap_or_default();
    let fixed_dur = mrlir
        .pointer("/fixedColumns/0/musicResponsiveListItemFixedColumnRenderer/text")
        .map(runs_text)
        .unwrap_or_default();

    let mut dur_ms = parse_human_duration_ms(&fixed_dur);
    if dur_ms == 0 {
        dur_ms = parse_human_duration_ms(&col1);
    }
    if dur_ms == 0 {
        dur_ms = parse_human_duration_ms(&col2);
    }
    song.duration_ms = dur_ms;

    if let Some((show_id, show_name)) = find_parent_podcast(mrlir) {
        song.album_id = show_id.clone();
        song.album_uri = format!("youtube:podcast:{show_id}");
        if !show_name.is_empty() {
            song.album_name = show_name;
        }
    } else if let Some(show_id) = default_show_id
        && valid_podcast_id(show_id)
    {
        song.album_id = show_id.to_owned();
        song.album_uri = format!("youtube:podcast:{show_id}");
        song.album_name = default_show_title.to_owned();
    }

    let mut subtitle_parts: Vec<&str> = clean_subtitle_parts(&col1)
        .into_iter()
        .filter(|part| parse_human_duration_ms(part) == 0)
        .collect();
    if subtitle_parts.is_empty() && !default_host.is_empty() {
        subtitle_parts.push(default_host);
    }
    if subtitle_parts.is_empty() && !song.album_name.is_empty() {
        song.artists = song.album_name.clone();
    } else {
        song.artists = subtitle_parts.join(" • ");
    }
    song.artwork_url = artwork(mrlir).or_else(|| default_cover.map(str::to_owned));
    Some(song)
}

pub(super) fn parse_hub(raw: &Value) -> Value {
    let mut shows = Vec::new();
    let mut episodes = Vec::new();
    let mut shelves = Vec::new();
    let mut seen_shows = HashSet::new();
    let mut seen_episodes = HashSet::new();

    let cont_sections = raw
        .pointer("/continuationContents/sectionListContinuation/contents")
        .and_then(Value::as_array)
        .into_iter()
        .flatten();

    for section in browse_sections(raw).chain(cont_sections) {
        let shelf_container = section
            .get("musicCarouselShelfRenderer")
            .or_else(|| section.get("musicShelfRenderer"))
            .or_else(|| section.get("gridRenderer"));
        let Some(container) = shelf_container else {
            continue;
        };
        let shelf_title = container
            .pointer("/header/musicCarouselShelfBasicHeaderRenderer/title")
            .or_else(|| container.get("title"))
            .map(runs_text)
            .unwrap_or_default()
            .trim()
            .to_owned();
        let rows = container
            .get("contents")
            .or_else(|| container.get("items"))
            .and_then(Value::as_array)
            .into_iter()
            .flatten();

        let mut shelf_items = Vec::new();
        for entry in rows {
            if let Some(card) = entry.get("musicTwoRowItemRenderer") {
                if let Some(show) = parse_two_row_show(card, None) {
                    if let Some(id) = show["id"].as_str()
                        && seen_shows.insert(id.to_owned())
                    {
                        shows.push(show.clone());
                    }
                    shelf_items.push(show);
                } else if let Some(ep) = parse_two_row_episode(card) {
                    if seen_episodes.insert(ep.id.clone())
                        && let Ok(val) = serde_json::to_value(&ep)
                    {
                        episodes.push(val.clone());
                        shelf_items.push(val);
                    }
                }
            } else if let Some(row) = entry.get("musicMultiRowListItemRenderer") {
                if let Some(ep) = parse_multi_row_episode(row, None, "", "", None) {
                    if seen_episodes.insert(ep.id.clone())
                        && let Ok(val) = serde_json::to_value(&ep)
                    {
                        episodes.push(val.clone());
                        shelf_items.push(val);
                    }
                }
            } else if let Some(mrlir) = entry.get("musicResponsiveListItemRenderer") {
                if let Some(show) = parse_mrlir_show(mrlir, None) {
                    if let Some(id) = show["id"].as_str()
                        && seen_shows.insert(id.to_owned())
                    {
                        shows.push(show.clone());
                    }
                    shelf_items.push(show);
                } else if let Some(ep) = parse_mrlir_episode(mrlir, None, "", "", None) {
                    if seen_episodes.insert(ep.id.clone())
                        && let Ok(val) = serde_json::to_value(&ep)
                    {
                        episodes.push(val.clone());
                        shelf_items.push(val);
                    }
                }
            }
        }
        if !shelf_items.is_empty() {
            shelves.push(json!({
                "title": shelf_title,
                "items": shelf_items,
            }));
        }
    }

    let continuation = section_list_continuation(raw);
    json!({
        "shows": shows,
        "episodes": episodes,
        "shelves": shelves,
        "continuation": continuation,
    })
}

pub(super) fn parse_library(raw: &Value, continuing: bool) -> Value {
    let mut items = Vec::new();
    let mut seen = HashSet::new();
    let mut next: Option<String> = None;

    let mut containers: Vec<&Value> = Vec::new();
    if continuing {
        if let Some(c) = raw.pointer("/continuationContents/gridContinuation") {
            containers.push(c);
        }
        if let Some(c) = raw.pointer("/continuationContents/musicShelfContinuation") {
            containers.push(c);
        }
    } else {
        for section in browse_sections(raw) {
            if let Some(g) = section.get("gridRenderer") {
                containers.push(g);
            } else if let Some(s) = section.get("musicShelfRenderer") {
                containers.push(s);
            } else if let Some(inner) = section
                .pointer("/itemSectionRenderer/contents")
                .and_then(Value::as_array)
            {
                for row in inner {
                    if let Some(g) = row.get("gridRenderer") {
                        containers.push(g);
                    } else if let Some(s) = row.get("musicShelfRenderer") {
                        containers.push(s);
                    }
                }
            }
        }
    }

    for container in containers {
        if next.is_none() {
            next = shelf_continuation(container);
        }
        let rows = container
            .get("items")
            .or_else(|| container.get("contents"))
            .and_then(Value::as_array)
            .into_iter()
            .flatten();
        for entry in rows {
            let parsed = entry
                .get("musicTwoRowItemRenderer")
                .and_then(|c| parse_two_row_show(c, Some(true)))
                .or_else(|| {
                    entry
                        .get("musicResponsiveListItemRenderer")
                        .and_then(|r| parse_mrlir_show(r, Some(true)))
                });
            if let Some(show) = parsed
                && let Some(id) = show["id"].as_str()
                && seen.insert(id.to_owned())
            {
                items.push(show);
            }
        }
    }

    json!({
        "items": items,
        "continuation": next,
    })
}

fn header_saved_state(header: &Value) -> Option<bool> {
    let buttons = header.get("buttons").and_then(Value::as_array)?;
    for entry in buttons {
        let Some(toggle) = entry.get("toggleButtonRenderer") else {
            continue;
        };
        let default_icon = toggle
            .pointer("/defaultIcon/iconType")
            .and_then(Value::as_str)
            .unwrap_or_default();
        let toggled_icon = toggle
            .pointer("/toggledIcon/iconType")
            .and_then(Value::as_str)
            .unwrap_or_default();
        let is_library_toggle = [default_icon, toggled_icon].iter().any(|icon| {
            matches!(
                *icon,
                "LIBRARY_ADD" | "LIBRARY_SAVED" | "BOOKMARK_BORDER" | "BOOKMARK"
            )
        });
        if is_library_toggle && let Some(toggled) = toggle.get("isToggled").and_then(Value::as_bool)
        {
            return Some(toggled);
        }
    }
    None
}

pub(super) fn parse_show(
    raw: &Value,
    id: &str,
    continuing: bool,
    authenticated: bool,
) -> Result<Value, YoutubeError> {
    let mut title = String::new();
    let mut host = String::new();
    let mut description = String::new();
    let mut cover: Option<String> = None;
    let mut saved: Option<bool> = None;

    if !continuing {
        let header = raw
            .pointer("/contents/twoColumnBrowseResultsRenderer/tabs/0/tabRenderer/content/sectionListRenderer/contents/0/musicResponsiveHeaderRenderer")
            .or_else(|| {
                browse_sections(raw).find_map(|section| {
                    section
                        .get("musicResponsiveHeaderRenderer")
                        .or_else(|| section.get("musicDetailHeaderRenderer"))
                })
            });
        if let Some(header) = header {
            title = header
                .get("title")
                .map(runs_text)
                .unwrap_or_default()
                .trim()
                .to_owned();
            host = header
                .get("straplineTextOne")
                .or_else(|| header.get("subtitle"))
                .map(runs_text)
                .unwrap_or_default()
                .trim()
                .to_owned();
            description = header
                .pointer("/description/musicDescriptionShelfRenderer/description")
                .or_else(|| header.get("description"))
                .map(runs_text)
                .unwrap_or_default()
                .trim()
                .to_owned();
            cover = artwork(header);
            if authenticated {
                saved = header_saved_state(header);
            }
        }
    }

    let mut episodes = Vec::new();
    let mut seen = HashSet::new();
    let mut next: Option<String> = None;

    let mut shelves: Vec<&Value> = Vec::new();
    if continuing {
        if let Some(s) = raw.pointer("/continuationContents/musicShelfContinuation") {
            shelves.push(s);
        }
        if let Some(actions) = raw
            .get("onResponseReceivedActions")
            .and_then(Value::as_array)
        {
            for action in actions {
                if let Some(append) = action.get("appendContinuationItemsAction") {
                    shelves.push(append);
                }
            }
        }
    } else {
        for section in browse_sections(raw) {
            if let Some(shelf) = section.get("musicShelfRenderer") {
                shelves.push(shelf);
            }
        }
    }

    for shelf in shelves {
        if next.is_none() {
            next = shelf_continuation(shelf);
        }
        let rows = shelf
            .get("contents")
            .or_else(|| shelf.get("continuationItems"))
            .and_then(Value::as_array)
            .into_iter()
            .flatten();
        for entry in rows {
            let parsed = entry
                .get("musicMultiRowListItemRenderer")
                .and_then(|row| {
                    parse_multi_row_episode(row, Some(id), &title, &host, cover.as_deref())
                })
                .or_else(|| {
                    entry
                        .get("musicResponsiveListItemRenderer")
                        .and_then(|row| {
                            parse_mrlir_episode(row, Some(id), &title, &host, cover.as_deref())
                        })
                });
            if let Some(ep) = parsed
                && seen.insert(ep.id.clone())
                && let Ok(val) = serde_json::to_value(&ep)
            {
                episodes.push(val);
            }
        }
    }

    if !continuing && title.is_empty() && episodes.is_empty() {
        return Err(YoutubeError::Response);
    }

    let mut result = json!({
        "id": id,
        "uri": format!("youtube:podcast:{id}"),
        "title": title,
        "ownerName": host,
        "description": description,
        "artworkURL": cover,
        "items": episodes,
        "continuation": next,
    });
    if let Some(saved) = saved {
        result["saved"] = Value::Bool(saved);
    }
    Ok(result)
}

fn search_shelves<'a>(raw: &'a Value, continuing: bool) -> Vec<&'a Value> {
    if continuing {
        return raw
            .pointer("/continuationContents/musicShelfContinuation")
            .into_iter()
            .collect();
    }
    let tabs = raw
        .pointer("/contents/tabbedSearchResultsRenderer/tabs")
        .and_then(Value::as_array);
    let sections = tabs
        .into_iter()
        .flatten()
        .filter_map(|tab| tab.get("tabRenderer"))
        .filter_map(|tab| tab.pointer("/content/sectionListRenderer/contents"))
        .filter_map(Value::as_array)
        .flatten();
    sections
        .filter_map(|section| section.get("musicShelfRenderer"))
        .collect()
}

pub(super) fn parse_search_shows(raw: &Value, continuing: bool) -> Value {
    let mut items = Vec::new();
    let mut seen = HashSet::new();
    let mut next: Option<String> = None;

    for shelf in search_shelves(raw, continuing) {
        if next.is_none() {
            next = shelf_continuation(shelf);
        }
        for row in shelf
            .get("contents")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
        {
            let parsed = row
                .get("musicResponsiveListItemRenderer")
                .and_then(|mrlir| parse_mrlir_show(mrlir, None))
                .or_else(|| {
                    row.get("musicTwoRowItemRenderer")
                        .and_then(|card| parse_two_row_show(card, None))
                });
            if let Some(show) = parsed
                && let Some(id) = show["id"].as_str()
                && seen.insert(id.to_owned())
            {
                items.push(show);
            }
        }
    }

    json!({
        "items": items,
        "continuation": next,
    })
}

pub(super) fn parse_search_episodes(raw: &Value, continuing: bool) -> Value {
    let mut items = Vec::new();
    let mut seen = HashSet::new();
    let mut next: Option<String> = None;

    for shelf in search_shelves(raw, continuing) {
        if next.is_none() {
            next = shelf_continuation(shelf);
        }
        for row in shelf
            .get("contents")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
        {
            let parsed = row
                .get("musicResponsiveListItemRenderer")
                .and_then(|mrlir| parse_mrlir_episode(mrlir, None, "", "", None))
                .or_else(|| {
                    row.get("musicMultiRowListItemRenderer")
                        .and_then(|mr| parse_multi_row_episode(mr, None, "", "", None))
                });
            if let Some(ep) = parsed
                && seen.insert(ep.id.clone())
                && let Ok(val) = serde_json::to_value(&ep)
            {
                items.push(val);
            }
        }
    }

    json!({
        "items": items,
        "continuation": next,
    })
}

impl Session {
    pub(super) async fn catalogue_podcast_op(
        &self,
        op: &str,
        request: &Value,
    ) -> Result<Value, YoutubeError> {
        let continuation = request_cursor(request)?;
        if matches!(op, "podcastSave" | "podcastUnsave") && continuation.is_some() {
            return Err(YoutubeError::InvalidRequest);
        }
        if matches!(op, "libraryPodcasts" | "podcastSave" | "podcastUnsave")
            && !self.is_authenticated()
        {
            return Err(YoutubeError::Unavailable);
        }
        match op {
            "podcasts" => {
                let (params, body) = match continuation {
                    Some(token) => (
                        vec![("ctoken", token), ("continuation", token)],
                        json!({ "browseId": "FEmusic_home" }),
                    ),
                    None => (
                        Vec::new(),
                        json!({ "browseId": "FEmusic_home", "params": PODCASTS_HOME_PARAMS }),
                    ),
                };
                let raw = self.post("browse", &params, body).await?;
                Ok(parse_hub(&raw))
            }
            "libraryPodcasts" => {
                let (params, body) = match continuation {
                    Some(token) => (
                        vec![("ctoken", token), ("continuation", token)],
                        json!({ "browseId": "FEmusic_library_non_music_audio_list" }),
                    ),
                    None => (
                        Vec::new(),
                        json!({ "browseId": "FEmusic_library_non_music_audio_list" }),
                    ),
                };
                let raw = self.post("browse", &params, body).await?;
                Ok(parse_library(&raw, continuation.is_some()))
            }
            "podcast" => {
                let id = request_podcast_id(request)?;
                let raw = match continuation {
                    Some(token) => self.post("browse", &[], json!({ "continuation": token })).await?,
                    None => self.post("browse", &[], json!({ "browseId": id })).await?,
                };
                parse_show(&raw, id, continuation.is_some(), self.is_authenticated())
            }
            "podcastSave" | "podcastUnsave" => {
                let id = request_podcast_id(request)?;
                let rate_id = rate_playlist_id(id).ok_or(YoutubeError::InvalidRequest)?;
                let desired = op == "podcastSave";
                let rating = if desired {
                    LikeStatus::Liked
                } else {
                    LikeStatus::Indifferent
                };
                let query = RatePlaylistQuery::new(PlaylistID::from_raw(rate_id), rating);
                let response = self
                    .post(query.path(), &[], Value::Object(query.header()))
                    .await?;
                if !response.get("responseContext").is_some_and(Value::is_object) {
                    return Err(YoutubeError::Response);
                }
                Ok(json!({ "saved": desired, "confirmed": Value::Null }))
            }
            _ => Err(YoutubeError::InvalidRequest),
        }
    }

    pub(super) async fn catalogue_search_podcasts(
        &self,
        term: &str,
        episodes: bool,
        continuation: Option<&str>,
    ) -> Result<Value, YoutubeError> {
        let filter_params = if episodes {
            SEARCH_EPISODES_PARAMS
        } else {
            SEARCH_PODCASTS_PARAMS
        };
        let (query_params, body) = match continuation {
            Some(token) => (
                vec![("ctoken", token), ("continuation", token)],
                json!({ "query": term, "params": filter_params }),
            ),
            None => (
                Vec::new(),
                json!({ "query": term, "params": filter_params }),
            ),
        };
        let raw = self.post("search", &query_params, body).await?;
        Ok(if episodes {
            parse_search_episodes(&raw, continuation.is_some())
        } else {
            parse_search_shows(&raw, continuation.is_some())
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_human_and_colon_podcast_durations() {
        assert_eq!(parse_human_duration_ms(" • 2 hr 33 min"), (2 * 3600 + 33 * 60) * 1000);
        assert_eq!(parse_human_duration_ms("2時間33分"), (2 * 3600 + 33 * 60) * 1000);
        assert_eq!(parse_human_duration_ms("45 min"), 45 * 60 * 1000);
        assert_eq!(parse_human_duration_ms("1:23:45"), (3600 + 23 * 60 + 45) * 1000);
        assert_eq!(parse_human_duration_ms("58:10"), (58 * 60 + 10) * 1000);
        assert_eq!(parse_human_duration_ms("1 hr 5 min 12 sec"), (3600 + 5 * 60 + 12) * 1000);
        assert_eq!(parse_human_duration_ms("1 Std. 15 Min."), (3600 + 15 * 60) * 1000);
        assert_eq!(parse_human_duration_ms("2 ч 10 мин"), (2 * 3600 + 10 * 60) * 1000);
        assert_eq!(parse_human_duration_ms("30秒"), 30 * 1000);
        assert_eq!(parse_human_duration_ms("no duration here"), 0);
        assert_eq!(parse_human_duration_ms(""), 0);
    }

    #[test]
    fn validates_podcast_ids_and_strips_prefix_for_rating() {
        assert!(valid_podcast_id("MPSPPPL_example123"));
        assert!(!valid_podcast_id("MPREb_album"));
        assert!(!valid_podcast_id("MPSP"));
        assert_eq!(rate_playlist_id("MPSPVLPLabc123"), Some("PLabc123"));
        assert_eq!(rate_playlist_id("MPSPPLabc123"), Some("PLabc123"));
        assert_eq!(rate_playlist_id("PLabc123"), None);
    }

    #[test]
    fn parses_podcast_show_header_episodes_and_continuation() {
        let raw = json!({
            "contents": {
                "twoColumnBrowseResultsRenderer": {
                    "tabs": [{"tabRenderer": {"content": {"sectionListRenderer": {"contents": [
                        {"musicResponsiveHeaderRenderer": {
                            "title": {"runs": [{"text": "Deep Dive Tech"}]},
                            "straplineTextOne": {"runs": [{"text": "Host Studio"}]},
                            "description": {"musicDescriptionShelfRenderer": {
                                "description": {"runs": [{"text": "Weekly audio engineering talk."}]}
                            }},
                            "thumbnail": {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": [
                                {"url": "https://lh3.googleusercontent.com/show=w544-h544", "width": 544}
                            ]}}},
                            "buttons": [{"toggleButtonRenderer": {
                                "isToggled": true,
                                "defaultIcon": {"iconType": "LIBRARY_ADD"},
                                "toggledIcon": {"iconType": "LIBRARY_SAVED"}
                            }}]
                        }}
                    ]}}}}],
                    "secondaryContents": {"sectionListRenderer": {"contents": [
                        {"musicShelfRenderer": {
                            "contents": [
                                {"musicMultiRowListItemRenderer": {
                                    "onTap": {"watchEndpoint": {"videoId": "NPdgPZ0u3zQ"}},
                                    "title": {"runs": [{"text": "Episode 1: DSP Basics"}]},
                                    "subtitle": {"runs": [{"text": "Feb 14, 2026"}]},
                                    "playbackProgress": {"musicPlaybackProgressRenderer": {
                                        "durationText": {"runs": [{"text": " • 2 hr 33 min"}]}
                                    }},
                                    "thumbnail": {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": [
                                        {"url": "https://i.ytimg.com/vi/NPdgPZ0u3zQ/hqdefault.jpg", "width": 480}
                                    ]}}}
                                }},
                                {"musicMultiRowListItemRenderer": {
                                    "onTap": {"watchEndpoint": {"videoId": "Pk9vPMurHVo"}},
                                    "title": {"runs": [{"text": "Episode 2: 日本語回"}]},
                                    "subtitle": {"runs": [{"text": "2026年2月20日"}]},
                                    "playbackProgress": {"musicPlaybackProgressRenderer": {
                                        "durationText": {"runs": [{"text": "2時間33分"}]}
                                    }}
                                }}
                            ],
                            "continuations": [{"nextContinuationData": {"continuation": "NEXT_TOKEN_123"}}]
                        }}
                    ]}}
                }
            }
        });

        let parsed = parse_show(&raw, "MPSPPLshow123", false, true).unwrap();
        assert_eq!(parsed["title"], "Deep Dive Tech");
        assert_eq!(parsed["ownerName"], "Host Studio");
        assert_eq!(parsed["description"], "Weekly audio engineering talk.");
        assert_eq!(parsed["saved"], true);
        assert_eq!(parsed["continuation"], "NEXT_TOKEN_123");
        let items = parsed["items"].as_array().unwrap();
        assert_eq!(items.len(), 2);
        assert_eq!(items[0]["id"], "NPdgPZ0u3zQ");
        assert_eq!(items[0]["uri"], "youtube:track:NPdgPZ0u3zQ");
        assert_eq!(items[0]["durationMs"], (2 * 3600 + 33 * 60) * 1000);
        assert_eq!(items[0]["albumID"], "MPSPPLshow123");
        assert_eq!(items[0]["isEpisode"], true);
        assert_eq!(items[1]["durationMs"], (2 * 3600 + 33 * 60) * 1000);
        assert_eq!(items[1]["artworkURL"], "https://lh3.googleusercontent.com/show=w544-h544");

        // Continuation page
        let cont = json!({
            "continuationContents": {
                "musicShelfContinuation": {
                    "contents": [
                        {"musicMultiRowListItemRenderer": {
                            "onTap": {"watchEndpoint": {"videoId": "eSW2LVbPThw"}},
                            "title": {"runs": [{"text": "Episode 3: Short Clip"}]},
                            "playbackProgress": {"musicPlaybackProgressRenderer": {
                                "durationText": {"runs": [{"text": "12 min"}]}
                            }}
                        }}
                    ]
                }
            }
        });
        let page2 = parse_show(&cont, "MPSPPLshow123", true, true).unwrap();
        assert_eq!(page2["items"].as_array().unwrap().len(), 1);
        assert_eq!(page2["items"][0]["durationMs"], 12 * 60 * 1000);
        assert!(page2["continuation"].is_null());
    }

    #[test]
    fn parses_hub_and_filtered_podcast_search() {
        let hub_raw = json!({
            "contents": {"singleColumnBrowseResultsRenderer": {"tabs": [{"tabRenderer": {"content": {"sectionListRenderer": {
                "contents": [
                    {"musicCarouselShelfRenderer": {
                        "header": {"musicCarouselShelfBasicHeaderRenderer": {"title": {"runs": [{"text": "Popular podcasts"}]}}},
                        "contents": [
                            {"musicTwoRowItemRenderer": {
                                "navigationEndpoint": {"browseEndpoint": {"browseId": "MPSPPLpop1"}},
                                "title": {"runs": [{"text": "Tech Talk"}]},
                                "subtitle": {"runs": [{"text": "Podcast"}, {"text": " • "}, {"text": "Channel A"}]}
                            }},
                            {"musicMultiRowListItemRenderer": {
                                "onTap": {"watchEndpoint": {"videoId": "ScK0tLE_YS4"}},
                                "title": {"runs": [{"text": "Latest Ep"}]},
                                "secondTitle": {"runs": [{"text": "Tech Talk", "navigationEndpoint": {"browseEndpoint": {"browseId": "MPSPPLpop1"}}}]},
                                "playbackProgress": {"musicPlaybackProgressRenderer": {"durationText": {"runs": [{"text": "45 min"}]}}}
                            }}
                        ]
                    }}
                ],
                "continuations": [{"nextContinuationData": {"continuation": "HUB_NEXT"}}]
            }}}}]}}
        });
        let hub = parse_hub(&hub_raw);
        assert_eq!(hub["shows"].as_array().unwrap().len(), 1);
        assert_eq!(hub["shows"][0]["id"], "MPSPPLpop1");
        assert_eq!(hub["shows"][0]["ownerName"], "Channel A");
        assert_eq!(hub["episodes"].as_array().unwrap().len(), 1);
        assert_eq!(hub["episodes"][0]["durationMs"], 45 * 60 * 1000);
        assert_eq!(hub["episodes"][0]["albumID"], "MPSPPLpop1");
        assert_eq!(hub["continuation"], "HUB_NEXT");

        let search_shows = json!({
            "contents": {"tabbedSearchResultsRenderer": {"tabs": [{"tabRenderer": {"content": {"sectionListRenderer": {"contents": [
                {"musicShelfRenderer": {"contents": [
                    {"musicResponsiveListItemRenderer": {
                        "navigationEndpoint": {"browseEndpoint": {"browseId": "MPSPPLfound9"}},
                        "flexColumns": [
                            {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Found Show"}]}}},
                            {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Podcast"}, {"text": " • "}, {"text": "Creator"}]}}}
                        ]
                    }}
                ]}}
            ]}}}}]}}
        });
        let parsed_shows = parse_search_shows(&search_shows, false);
        assert_eq!(parsed_shows["items"].as_array().unwrap().len(), 1);
        assert_eq!(parsed_shows["items"][0]["id"], "MPSPPLfound9");
        assert_eq!(parsed_shows["items"][0]["ownerName"], "Creator");
    }
}
