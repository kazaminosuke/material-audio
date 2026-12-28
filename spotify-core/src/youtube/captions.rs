// SPDX-License-Identifier: GPL-3.0-or-later
//
// What a podcast episode's own video has for subtitles: those its publisher
// wrote, else those YouTube made of the original sound. Songs never ask here.

use std::time::Duration;

use reqwest::Url;
use serde::Deserialize;
use serde_json::{Value, json};

use super::{
    AudioKind, YoutubeError, audio_kind, is_video_id, track_language,
    transport::{Session, read_bounded},
};

/// A word-timed transcript of three hours takes about 3 MB.
const MAX_CAPTIONS: usize = 12 * 1024 * 1024;
const TIMEOUT: Duration = Duration::from_secs(15);
const MAX_LINES: usize = 40_000;
const BROWSER_AGENT: &str =
    "Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Kind {
    Manual,
    Automatic,
}

impl Kind {
    fn source(self) -> &'static str {
        match self {
            Self::Manual => "YouTube Captions",
            Self::Automatic => "YouTube Automatic Captions",
        }
    }
}

#[derive(Deserialize)]
struct Json3 {
    #[serde(default)]
    events: Vec<Event>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Event {
    t_start_ms: Option<u64>,
    d_duration_ms: Option<u64>,
    w_win_id: Option<u32>,
    a_append: Option<u8>,
    segs: Option<Vec<Segment>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Segment {
    #[serde(default)]
    utf8: String,
}

#[derive(Debug, PartialEq, Eq)]
struct Cue {
    start: u64,
    end: u64,
    text: String,
    window: Option<u32>,
}

/// The cues of a json3 track, one after the other: YouTube's rolling captions
/// keep a row on screen while the next is being said, and say it again.
fn parse_json3(body: &[u8], duration_ms: u64) -> Option<Vec<Cue>> {
    let payload: Json3 = serde_json::from_slice(body).ok()?;
    let limit = if duration_ms > 0 {
        duration_ms
    } else {
        u64::from(u32::MAX >> 1)
    };
    let mut cues: Vec<Cue> = Vec::new();
    for event in payload.events {
        let (Some(segments), Some(start)) = (event.segs, event.t_start_ms) else {
            continue;
        };
        if start >= limit || cues.len() >= MAX_LINES {
            continue;
        }
        let end = start
            .saturating_add(event.d_duration_ms.unwrap_or_default())
            .min(limit);
        let text = segments
            .iter()
            .map(|segment| segment.utf8.as_str())
            .collect::<String>();
        let text = text
            .replace('\u{200b}', "")
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ");
        if text.is_empty() {
            continue;
        }
        if let Some(previous) = cues.last_mut()
            && previous.window == event.w_win_id
            && start < previous.end
        {
            if event.a_append == Some(1) {
                previous.text.push(' ');
                previous.text.push_str(&text);
                previous.end = previous.end.max(end);
                continue;
            }
            if text.starts_with(&previous.text) {
                previous.text = text;
                previous.end = previous.end.max(end);
                continue;
            }
        }
        cues.push(Cue {
            start,
            end,
            text,
            window: event.w_win_id,
        });
    }
    cues.sort_by_key(|cue| cue.start);
    for index in 1..cues.len() {
        let next = cues[index].start;
        let previous = &mut cues[index - 1];
        if next > previous.start {
            previous.end = previous.end.min(next);
        }
    }
    (!cues.is_empty()).then_some(cues)
}

fn caption_url(raw: &str, video_id: &str) -> Option<Url> {
    let mut url = Url::parse(raw).ok()?;
    if url.scheme() != "https"
        || !matches!(
            url.host_str(),
            Some("www.youtube.com" | "music.youtube.com")
        )
        || url.port().is_some()
        || !url.username().is_empty()
        || url.password().is_some()
        || url.path() != "/api/timedtext"
    {
        return None;
    }
    let mut video_ids = url.query_pairs().filter(|(key, _)| key == "v");
    if !video_ids.next().is_some_and(|(_, value)| value == video_id) || video_ids.next().is_some() {
        return None;
    }
    // a machine's translation is not what was said
    if url.query_pairs().any(|(key, _)| key == "tlang") {
        return None;
    }
    // Keep the remainder of the signed timed-text URL byte-for-byte.
    let mut format_count = url.query_pairs().filter(|(key, _)| key == "fmt").count();
    let mut parameters: Vec<_> = url
        .query()?
        .split('&')
        .filter(|field| {
            if field.starts_with("fmt=") && format_count > 0 {
                format_count -= 1;
                false
            } else {
                true
            }
        })
        .collect();
    if format_count != 0 {
        return None;
    }
    parameters.push("fmt=json3");
    let query = parameters.join("&");
    url.set_query(Some(&query));
    Some(url)
}

fn same_language(one: &str, other: &str) -> bool {
    let base = |code: &str| {
        code.split(['-', '_', '.'])
            .next()
            .unwrap_or_default()
            .to_ascii_lowercase()
    };
    !base(one).is_empty() && base(one) == base(other)
}

/// The language spoken in the original sound, where the reply tells it.
fn spoken_language(player: &Value) -> Option<String> {
    let original = player
        .pointer("/streamingData/adaptiveFormats")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter(|row| audio_kind(row) == AudioKind::Original)
        .find_map(track_language);
    original.or_else(|| {
        player
            .pointer("/videoDetails/defaultAudioLanguage")
            .and_then(Value::as_str)
            .map(str::to_owned)
    })
}

struct Choice {
    kind: Kind,
    language: String,
    url: Url,
}

/// What to try, in turn: the publisher's own (in the spoken language, then in
/// the reader's, then in any), and only then what a machine heard, which must
/// be of the original sound and not of a dubbed one.
fn choices(player: &Value, video_id: &str, reader: &str) -> Vec<Choice> {
    let spoken = spoken_language(player);
    let mut ranked: Vec<(u8, Choice)> = player
        .pointer("/captions/playerCaptionsTracklistRenderer/captionTracks")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .take(200)
        .filter_map(|track| {
            let url = caption_url(track["baseUrl"].as_str()?, video_id)?;
            let language = track["languageCode"].as_str()?.to_owned();
            let automatic = track["kind"].as_str() == Some("asr")
                || track["vssId"]
                    .as_str()
                    .is_some_and(|id| id.starts_with("a."));
            let said = spoken
                .as_deref()
                .is_some_and(|spoken| same_language(&language, spoken));
            let (kind, rank) = match (automatic, said) {
                (false, true) => (Kind::Manual, 0),
                (false, false) if same_language(&language, reader) => (Kind::Manual, 1),
                (false, false) => (Kind::Manual, 2),
                (true, true) => (Kind::Automatic, 3),
                (true, false) if spoken.is_none() => (Kind::Automatic, 3),
                (true, false) => return None,
            };
            Some((
                rank,
                Choice {
                    kind,
                    language,
                    url,
                },
            ))
        })
        .collect();
    // With no word on what is spoken, the machine's track tells: it hears one
    // language, and the publisher's captions in that one are the transcript.
    if spoken.is_none()
        && let Some(heard) = ranked
            .iter()
            .find(|(_, choice)| choice.kind == Kind::Automatic)
            .map(|(_, choice)| choice.language.clone())
    {
        for (rank, choice) in &mut ranked {
            if choice.kind == Kind::Manual && same_language(&choice.language, &heard) {
                *rank = 0;
            }
        }
    }
    ranked.sort_by_key(|(rank, _)| *rank);
    let mut chosen: Vec<Choice> = Vec::new();
    for (_, choice) in ranked {
        // of the publisher's one is enough, and a second goes to the machine's
        if !chosen.iter().any(|known| known.kind == choice.kind) {
            chosen.push(choice);
        }
    }
    chosen
}

fn reply(choice: &Choice, cues: Vec<Cue>) -> Value {
    json!({
        "timed": true,
        "source": choice.kind.source(),
        "language": choice.language,
        "lines": cues
            .into_iter()
            .map(|cue| json!({"text": cue.text, "startMs": cue.start, "endMs": cue.end}))
            .collect::<Vec<_>>(),
    })
}

/// The captions of one episode, in the shape of YouTube Music's own lyrics.
pub(super) async fn lookup(session: &Session, request: &Value) -> Result<Value, YoutubeError> {
    let video_id = request["id"]
        .as_str()
        .filter(|id| is_video_id(id))
        .ok_or(YoutubeError::InvalidRequest)?;
    let (player, _) = session.player(video_id).await?;
    let reader = if session.transport().prefer_japanese() {
        "ja"
    } else {
        "en"
    };
    let duration = player
        .pointer("/videoDetails/lengthSeconds")
        .and_then(|value| super::decimal(Some(value)))
        .unwrap_or_default()
        .saturating_mul(1000);
    let mut failure = None;
    for choice in choices(&player, video_id, reader) {
        let response = session
            .transport()
            .client
            .get(choice.url.clone())
            .header(reqwest::header::USER_AGENT, BROWSER_AGENT)
            .timeout(TIMEOUT)
            .send()
            .await;
        let body = match response {
            Ok(response) if response.status() == reqwest::StatusCode::OK => {
                read_bounded(response, MAX_CAPTIONS).await
            }
            Ok(response) => Err(YoutubeError::HttpStatus(response.status().as_u16())),
            Err(_) => Err(YoutubeError::Network),
        };
        match body {
            Ok(body) => {
                if let Some(cues) = parse_json3(&body, duration) {
                    return Ok(reply(&choice, cues));
                }
            }
            Err(error) => failure = Some(error),
        }
    }
    match failure {
        Some(error) => Err(error),
        None => Ok(json!({ "timed": false, "source": "", "lines": [] })),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const VIDEO: &str = "eSW2LVbPThw";

    fn track(language: &str, automatic: bool) -> Value {
        let kind = if automatic { "&kind=asr" } else { "" };
        let mut track = json!({
            "languageCode": language,
            "vssId": format!("{}.{language}", if automatic { "a" } else { "" }),
            "baseUrl": format!("https://www.youtube.com/api/timedtext?v={VIDEO}&lang={language}{kind}"),
        });
        if automatic {
            track["kind"] = json!("asr");
        }
        track
    }

    fn player(tracks: Vec<Value>, original: Option<&str>) -> Value {
        let mut formats = Vec::new();
        if let Some(language) = original {
            formats.push(json!({"itag": 251, "audioTrack": {"id": "en-US.10", "isAutoDubbed": true,
                "displayName": "English (US)", "audioIsDefault": true}}));
            formats.push(json!({"itag": 251, "audioTrack": {"id": format!("{language}.4"),
                "displayName": "original", "audioIsDefault": false}}));
        }
        json!({
            "streamingData": {"adaptiveFormats": formats},
            "captions": {"playerCaptionsTracklistRenderer": {"captionTracks": tracks}},
        })
    }

    fn chosen(player: &Value) -> Vec<(Kind, String)> {
        choices(player, VIDEO, "ja")
            .into_iter()
            .map(|choice| (choice.kind, choice.language))
            .collect()
    }

    #[test]
    fn the_publishers_captions_come_before_what_a_machine_heard() {
        let both = player(
            vec![track("en", true), track("ja", true), track("ja", false)],
            Some("ja"),
        );
        assert_eq!(
            chosen(&both),
            [
                (Kind::Manual, "ja".into()),
                (Kind::Automatic, "ja".into())
            ]
        );
        // the spoken language before the reader's, and that before another
        let many = player(
            vec![track("de", false), track("ja", false), track("en", false)],
            Some("en"),
        );
        assert_eq!(chosen(&many), [(Kind::Manual, "en".into())]);
        let foreign = player(
            vec![track("de", false), track("ja", false), track("en", true)],
            Some("en-US"),
        );
        assert_eq!(
            chosen(&foreign),
            [
                (Kind::Manual, "ja".into()),
                (Kind::Automatic, "en".into())
            ]
        );
    }

    #[test]
    fn a_machine_is_only_believed_about_the_original_sound() {
        let dubbed = player(vec![track("en", true), track("ja", true)], Some("ja"));
        assert_eq!(chosen(&dubbed), [(Kind::Automatic, "ja".into())]);
        let only_dubbed = player(vec![track("en", true)], Some("ja"));
        assert!(chosen(&only_dubbed).is_empty());
        // most videos have one sound, which says nothing of its language
        let single = player(
            vec![track("ar", false), track("en", true), track("en", false)],
            None,
        );
        assert_eq!(
            chosen(&single),
            [
                (Kind::Manual, "en".into()),
                (Kind::Automatic, "en".into())
            ]
        );
    }

    #[test]
    fn rolling_captions_become_one_line_after_another() {
        let body = br#"{"events":[
            {"tStartMs":0,"dDurationMs":9000,"id":1,"wpWinPosId":1},
            {"tStartMs":1000,"dDurationMs":4000,"wWinId":1,"segs":[{"utf8":"One"},{"utf8":" two","tOffsetMs":300}]},
            {"tStartMs":2990,"dDurationMs":2010,"wWinId":1,"aAppend":1,"segs":[{"utf8":"\n"}]},
            {"tStartMs":3000,"dDurationMs":4000,"wWinId":1,"segs":[{"utf8":"[\u97f3\u697d]"}]},
            {"tStartMs":8000,"dDurationMs":900,"wWinId":1,"segs":[{"utf8":"Three"}]},
            {"tStartMs":8300,"dDurationMs":900,"wWinId":1,"segs":[{"utf8":"Three  four"}]}
        ]}"#;
        let cues = parse_json3(body, 8500).unwrap();
        let rows: Vec<_> = cues
            .iter()
            .map(|cue| (cue.start, cue.end, cue.text.as_str()))
            .collect();
        assert_eq!(
            rows,
            [
                (1000, 3000, "One two"),
                (3000, 7000, "[音楽]"),
                (8000, 8500, "Three four")
            ]
        );
        assert!(parse_json3(br#"{"events":[]}"#, 0).is_none());
        assert!(parse_json3(b"", 0).is_none());
        // longer than any song
        let late = br#"{"events":[{"tStartMs":9000000,"dDurationMs":1000,"segs":[{"utf8":"Bye"}]}]}"#;
        assert_eq!(parse_json3(late, 9_228_000).unwrap()[0].start, 9_000_000);
    }

    #[test]
    fn a_reply_reads_as_timed_lyrics() {
        let found = choices(&player(vec![track("ja", true)], Some("ja")), VIDEO, "en");
        let value = reply(
            &found[0],
            vec![Cue {
                start: 5,
                end: 9,
                text: "はい".into(),
                window: None,
            }],
        );
        assert_eq!(
            value,
            json!({"timed": true, "source": "YouTube Automatic Captions", "language": "ja",
                "lines": [{"text": "はい", "startMs": 5, "endMs": 9}]})
        );
    }

    #[test]
    fn restricts_url_to_a_nontranslated_track_for_the_same_video() {
        let allowed = "https://www.youtube.com/api/timedtext?v=eSW2LVbPThw&fmt=vtt&lang=ja";
        let url = caption_url(allowed, VIDEO).unwrap();
        assert!(url.as_str().ends_with("&fmt=json3"));
        assert_eq!(url.query_pairs().filter(|(key, _)| key == "fmt").count(), 1);
        assert!(caption_url(allowed, "sIY2NtZ3wO8").is_none());
        assert!(caption_url(&format!("{allowed}&tlang=en"), VIDEO).is_none());
        assert!(caption_url("https://www.youtube.com/", VIDEO).is_none());
        assert!(caption_url(&allowed.replace("www.", "evil."), VIDEO).is_none());
        let signed = format!("{allowed}&opaque=a%2cb%20c");
        assert!(
            caption_url(&signed, VIDEO)
                .unwrap()
                .as_str()
                .contains("opaque=a%2cb%20c")
        );
    }

    #[tokio::test]
    #[ignore = "requires public YouTube network access and SWIFTIFY_TEST_YOUTUBE_ID"]
    async fn live_captions_of_a_public_episode() {
        let id = std::env::var("SWIFTIFY_TEST_YOUTUBE_ID").expect("set a public YouTube video ID");
        let music = super::super::YoutubeMusic::new(None).unwrap();
        let found = music
            .catalogue(json!({"operation": "captions", "id": id}))
            .await
            .expect("captions");
        let lines = found["lines"].as_array().unwrap();
        assert!(!lines.is_empty());
        println!(
            "{} {} {} lines, {} … {}",
            found["source"],
            found["language"],
            lines.len(),
            lines[0],
            lines[lines.len() - 1]
        );
    }
}
