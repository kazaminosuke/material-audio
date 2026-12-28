// SPDX-License-Identifier: GPL-3.0-or-later

use std::sync::LazyLock;

use regex::Regex;

use super::{DURATION_TOLERANCE_MS, Signature};

#[derive(Debug, PartialEq, Eq)]
pub(super) struct Cover {
    pub title: String,
    pub performer: Option<String>,
    pub original_artist: Option<String>,
    pub altered_lyrics: bool,
}

#[derive(Debug, PartialEq, Eq)]
pub(super) struct VideoCredit {
    pub title: String,
    pub artist: Option<String>,
    television_clip: bool,
}

impl VideoCredit {
    pub(super) fn work_title(&self, uploader: &str) -> &str {
        if self.artist.is_none()
            && let Some((artist, title)) = self.title.split_once(" - ")
            && artist_matches(uploader, artist)
        {
            return title.trim();
        }
        &self.title
    }
}

fn fold_width(text: &str) -> String {
    text.chars()
        .map(|ch| match ch {
            '\u{FF01}'..='\u{FF5E}' => char::from_u32(ch as u32 - 0xFEE0).unwrap_or(ch),
            '\u{3000}' => ' ',
            _ => ch,
        })
        .collect()
}

fn parse_cover_note(text: &str) -> Option<Option<String>> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return None;
    }
    let lower = trimmed.to_lowercase();
    if matches!(
        lower.as_str(),
        "cover"
            | "cover."
            | "cover ver"
            | "cover ver."
            | "cover version"
            | "カバー"
            | "カバー曲"
            | "カバー版"
            | "カバーver"
            | "カバーver."
            | "歌ってみた"
            | "うたってみた"
            | "歌ってみました"
            | "歌ってみたカバー"
            | "替え歌"
            | "翻訳カバー"
            | "英語カバー"
            | "日本語カバー"
            | "vocaloid cover"
            | "utau cover"
            | "synthv cover"
            | "synthesizer v cover"
            | "synthesizer v ai cover"
            | "cevio cover"
            | "cevio ai cover"
            | "voisona cover"
            | "voicevox cover"
            | "neutrino cover"
            | "ai cover"
            | "english cover"
            | "japanese cover"
            | "ボカロカバー"
            | "synthvカバー"
            | "synthesizer vカバー"
            | "utauカバー"
            | "cevioカバー"
            | "cevio aiカバー"
            | "voicevoxカバー"
            | "voisonaカバー"
            | "aiカバー"
    ) {
        return Some(None);
    }
    for prefix in [
        "covered by:",
        "covered by ",
        "cover by:",
        "cover by ",
        "cover:",
        "カバー:",
        "歌ってみた ",
        "歌ってみた/",
        "歌ってみた:",
    ] {
        if trimmed.len() >= prefix.len()
            && trimmed.is_char_boundary(prefix.len())
            && trimmed[..prefix.len()].eq_ignore_ascii_case(prefix)
        {
            let performer = trimmed[prefix.len()..].trim();
            return Some((!performer.is_empty()).then(|| performer.to_owned()));
        }
    }
    // "<voicebank/tag> cover" or "<voicebank/tag>カバー" inside brackets or after separator.
    for suffix in [
        " cover version",
        " cover ver.",
        " cover ver",
        " cover.",
        " cover",
        "カバー曲",
        "カバー版",
        "カバー",
        "歌ってみた",
        "うたってみた",
    ] {
        if trimmed.len() >= suffix.len() {
            let cut = trimmed.len() - suffix.len();
            if trimmed.is_char_boundary(cut) && trimmed[cut..].eq_ignore_ascii_case(suffix) {
                let head = trimmed[..cut].trim();
                if head.is_empty() {
                    return Some(None);
                }
                let head_lower = head.to_lowercase();
                // Reject common English phrases that are not cover markers.
                if matches!(
                    head_lower.as_str(),
                    "take"
                        | "under"
                        | "album"
                        | "book"
                        | "front"
                        | "back"
                        | "hard"
                        | "soft"
                        | "the"
                        | "a"
                        | "my"
                        | "your"
                        | "no"
                        | "in"
                        | "for"
                        | "of"
                        | "on"
                        | "to"
                ) {
                    return None;
                }
                let generic_qualifier = matches!(
                    head_lower.as_str(),
                    "vocaloid"
                        | "ボカロ"
                        | "utau"
                        | "synthv"
                        | "synth v"
                        | "synthesizer v"
                        | "synthesizer v ai"
                        | "cevio"
                        | "cevio ai"
                        | "voisona"
                        | "voicevox"
                        | "neutrino"
                        | "ai"
                        | "english"
                        | "japanese"
                        | "acoustic"
                        | "piano"
                        | "guitar"
                        | "band"
                        | "rock"
                        | "full"
                        | "short"
                        | "self"
                        | "male"
                        | "female"
                        | "translated"
                        | "parody"
                        | "ピアノ"
                        | "アコースティック"
                        | "バンド"
                        | "セルフ"
                        | "英語"
                        | "日本語"
                        | "男性キー"
                        | "女性キー"
                        | "原曲キー"
                );
                let performer = (!generic_qualifier).then(|| head.to_owned());
                return Some(performer);
            }
        }
    }
    None
}

fn trim_title(text: &str) -> &str {
    let text = text
        .trim()
        .trim_matches([' ', '-', '–', '—', '/', '／', '|', '｜', '・']);
    for (start, end) in [('「', '」'), ('『', '』'), ('"', '"'), ('“', '”')] {
        if let Some(inner) = text.strip_prefix(start).and_then(|s| s.strip_suffix(end)) {
            return inner.trim();
        }
    }
    text.trim()
}

pub(super) fn video_credit(text: &str) -> Option<VideoCredit> {
    static ANIME: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)(?:アニメ|anime).*(?:ノン[・ ]?クレ(?:ジット)?|クレジットレス|creditless|(?:OP|ED|オープニング|エンディング)\s*(?:映像|動画))").unwrap()
    });
    static MOVIE_LABEL: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)^(?:official\s+(?:music\s+)?video|official\s+mv|music\s*video|mv|ミュージックビデオ)$").unwrap()
    });
    static MOVIE_SUFFIX: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)(?:\s+|[」』”])(?:official\s+(?:music\s+)?video|official\s+mv|music\s*video|ミュージックビデオ)$").unwrap()
    });
    static CREDIT: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"^(?P<artist>[^「『“"」』]{1,120}?)\s*(?:「(?P<kagi>[^」]+)」|『(?P<nested>[^』]+)』|“(?P<curly>[^”]+)”|"(?P<ascii>[^"]+)")$"#).unwrap()
    });
    static FULL: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)(?:\bfull[ -]?(?:size|version|ver\b)|フル(?:サイズ|バージョン))").unwrap()
    });
    let folded = fold_width(text);
    let anime_credit = folded
        .split_once(['/', '|'])
        .filter(|(prefix, _)| ANIME.is_match(prefix))
        .map(|(_, credit)| trim_title(credit));
    let mut core = anime_credit.unwrap_or(folded.trim());
    let mut has_label = anime_credit.is_some();
    for (open, close) in [('(', ')'), ('[', ']'), ('【', '】')] {
        if let Some(inner) = core.strip_prefix(open)
            && let Some((label, body)) = inner.split_once(close)
            && MOVIE_LABEL.is_match(label.trim())
        {
            core = body.trim_start();
            has_label = true;
        }
        if let Some(inner) = core.strip_suffix(close)
            && let Some((body, label)) = inner.rsplit_once(open)
            && MOVIE_LABEL.is_match(label.trim())
        {
            core = body.trim_end();
            has_label = true;
            break;
        }
    }
    if let Some(label) = MOVIE_SUFFIX.find(core) {
        let boundary = core[label.start()..].chars().next()?;
        let end = label.start()
            + if boundary.is_whitespace() {
                0
            } else {
                boundary.len_utf8()
            };
        core = trim_title(&core[..end]);
        has_label = true;
    }
    if !has_label {
        return None;
    }
    let core = trim_title(strip_edition_suffix(core));
    let mut artist = None;
    let title = if let Some(parts) = CREDIT.captures(core) {
        let credit = trim_title(parts.name("artist")?.as_str());
        // A separator between the artist and quoted title is also common.
        artist = (!credit.is_empty()).then(|| credit.to_owned());
        ["kagi", "nested", "curly", "ascii"]
            .iter()
            .find_map(|name| parts.name(name))?
            .as_str()
            .trim()
    } else if let Some((left, right)) = core.split_once(" / ")
        && trim_title(left) != left.trim()
    {
        artist = Some(trim_title(right).to_owned());
        trim_title(left)
    } else if anime_credit.is_some() {
        // Without a credit pair the wrapper alone does not tell us which
        // text is a track name and which text is a programme or publisher.
        return None;
    } else {
        trim_title(core)
    };
    (!title.is_empty()).then(|| VideoCredit {
        title: title.to_owned(),
        artist,
        television_clip: anime_credit.is_some() && !FULL.is_match(&folded),
    })
}

fn split_cover_credit<'a>(
    title: &'a str,
    uploader: &str,
    performer: &mut Option<String>,
    original_artist: Option<&str>,
    vocal_re: &Regex,
) -> &'a str {
    for (sep, allow_left_fallback) in [(" / ", true), (" | ", true), (" - ", false), ("/", false)] {
        let Some((raw_left, raw_right)) = title.rsplit_once(sep) else {
            continue;
        };
        let left = raw_left.trim();
        let right = raw_right.trim();
        if left.is_empty() || right.is_empty() {
            continue;
        }
        if let Some(credit) = vocal_re.captures(right) {
            *performer = Some(credit[1].trim().to_owned());
            return trim_title(left);
        }
        if artist_matches(uploader, right)
            || performer
                .as_deref()
                .is_some_and(|name| artist_matches(name, right))
        {
            performer.get_or_insert_with(|| right.to_owned());
            return trim_title(left);
        }
        if artist_matches(uploader, left)
            || performer
                .as_deref()
                .is_some_and(|name| artist_matches(name, left))
        {
            performer.get_or_insert_with(|| left.to_owned());
            return trim_title(right);
        }
        if synthetic_voice(right) && !synthetic_voice(left) {
            performer.get_or_insert_with(|| right.to_owned());
            return trim_title(left);
        }
        if synthetic_voice(left) && !synthetic_voice(right) {
            performer.get_or_insert_with(|| left.to_owned());
            return trim_title(right);
        }
        if original_artist.is_some_and(|name| artist_matches(name, left)) {
            return trim_title(right);
        }
        if original_artist.is_some_and(|name| artist_matches(name, right)) {
            return trim_title(left);
        }
        if trim_title(left) != left {
            performer.get_or_insert_with(|| right.to_owned());
            return trim_title(left);
        }
        if trim_title(right) != right {
            performer.get_or_insert_with(|| left.to_owned());
            return trim_title(right);
        }
        if allow_left_fallback {
            let jp_en_pair = left
                .chars()
                .any(|ch| super::is_kana(ch) || super::is_han(ch))
                && right.is_ascii();
            if performer.is_none() && !jp_en_pair {
                *performer = Some(right.to_owned());
            }
            return trim_title(left);
        }
    }
    title
}

pub(super) fn cover_info(text: &str, uploader: &str) -> Option<Cover> {
    static NOTES: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"[\[（(【〔]([^\]）)】〕]{1,200})[\]）)】〕]").unwrap());
    static INLINE: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)(?:\s|[」』\-/｜|–—])(?:covered\s+by|cover\s+by)[\s:]+(.+)$").unwrap()
    });
    static FEAT_INLINE: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"(?i)\s+(?:feat\.?|ft\.?)\s+(.+)$").unwrap());
    static VOCAL: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)^(?:歌|歌唱|ボーカル|vocal(?:s)?)[ ]*:[ ]*(.+)$").unwrap()
    });
    static ORIGINAL: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)^(?:原曲(?:アーティスト)?|本家|original(?:\s+by|\s+artist)?)[\s:：]+(.+)$")
            .unwrap()
    });
    static ALTERED: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)替え歌|歌詞改変|翻訳カバー|英語版|日本語版|英語カバー|日本語カバー|\b(?:parody|translated|english|japanese)\s+cover\b")
            .unwrap()
    });

    let folded = fold_width(text);
    let mut performer = None;
    let mut original_artist = None;
    let mut marked = false;
    let stripped = NOTES.replace_all(&folded, |caps: &regex::Captures<'_>| {
        let note = caps[1].trim();
        if let Some(note_performer) = parse_cover_note(note) {
            marked = true;
            if let Some(who) = note_performer {
                performer = Some(who);
            }
            String::new()
        } else if let Some(credit) = ORIGINAL.captures(note) {
            original_artist = Some(credit[1].trim().to_owned());
            String::new()
        } else if let Some(credit) = VOCAL.captures(note) {
            performer = Some(credit[1].trim().to_owned());
            String::new()
        } else {
            caps[0].to_owned()
        }
    });
    let mut title = stripped.as_ref();
    if let Some(credit) = INLINE.captures(title) {
        marked = true;
        performer = Some(credit[1].trim().to_owned());
        title = &title[..credit.get(0)?.start()];
    }
    // A marker following a separator or immediately following a Japanese title
    // may stand outside brackets. The suffix supplies no original artist.
    if let Some((head, note)) = title.rsplit_once(['/', '｜', '|', '–', '—'])
        && let Some(note_performer) = parse_cover_note(note)
    {
        title = head;
        marked = true;
        if let Some(who) = note_performer {
            performer.get_or_insert(who);
        }
    }
    if let Some((head, note)) = title.rsplit_once(" - ")
        && let Some(note_performer) = parse_cover_note(note)
    {
        title = head;
        marked = true;
        if let Some(who) = note_performer {
            performer.get_or_insert(who);
        }
    }
    if let Some((work, credit)) = title.rsplit_once(" / ")
        && ["歌ってみた", "うたってみた", "歌ってみました"]
            .iter()
            .any(|suffix| work.trim_end().ends_with(suffix))
        && !credit.trim().is_empty()
    {
        title = work;
        performer = Some(credit.trim().to_owned());
    }
    for suffix in ["歌ってみました", "歌ってみた", "うたってみた"] {
        if let Some(head) = title.trim_end().strip_suffix(suffix) {
            title = head.trim_end_matches([' ', 'を']);
            marked = true;
            break;
        }
    }
    if !marked {
        return None;
    }

    let without_voice_note = NOTES.replace_all(title, |caps: &regex::Captures<'_>| {
        let note = caps[1].trim();
        let lower = note.to_ascii_lowercase();
        if note.chars().count() <= 24 && synthetic_voice(note) {
            performer.get_or_insert_with(|| note.to_owned());
            String::new()
        } else if let Some(rest) = lower
            .strip_prefix("feat.")
            .or_else(|| lower.strip_prefix("feat "))
            .or_else(|| lower.strip_prefix("ft."))
            .or_else(|| lower.strip_prefix("ft "))
        {
            let credit = note[note.len() - rest.len()..].trim();
            if !credit.is_empty() {
                performer.get_or_insert_with(|| credit.to_owned());
            }
            String::new()
        } else {
            caps[0].to_owned()
        }
    });
    title = trim_title(&without_voice_note);
    if let Some(feat) = FEAT_INLINE.captures(title) {
        let credit = feat[1].trim();
        if !credit.is_empty() {
            performer.get_or_insert_with(|| credit.to_owned());
        }
        title = trim_title(&title[..feat.get(0)?.start()]);
    }
    title = split_cover_credit(title, uploader, &mut performer, original_artist.as_deref(), &VOCAL);
    if let Some((work, translated_title)) = title.split_once(" / ")
        && work
            .chars()
            .any(|ch| super::is_kana(ch) || super::is_han(ch))
        && translated_title.is_ascii()
    {
        title = trim_title(work);
    }
    if let Some((author, work)) = title.split_once(" - ")
        && original_artist
            .as_deref()
            .is_some_and(|name| artist_matches(name, author))
    {
        title = trim_title(work);
    }
    (!title.is_empty()).then(|| Cover {
        title: title.to_owned(),
        performer,
        original_artist,
        altered_lyrics: ALTERED.is_match(&folded),
    })
}

/// Strips clear synthetic voicebank annotations (e.g. `ロウワー / 小春六花AI`,
/// `【重音テトSV】メズマライザー`, `ロウワー (feat. 小春六花AI)`) without touching
/// ordinary dual titles like `LOVE / HATE` or `AC/DC`.
pub(super) fn voicebank_stripped_title(text: &str) -> Option<String> {
    static NOTES: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"[\[（(【〔]([^\]）)】〕]{1,200})[\]）)】〕]").unwrap());
    static FEAT_INLINE: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"(?i)\s+(?:feat\.?|ft\.?)\s+(.+)$").unwrap());

    let folded = fold_width(text);
    let mut stripped = false;
    let without_notes = NOTES.replace_all(&folded, |caps: &regex::Captures<'_>| {
        let note = caps[1].trim();
        let lower = note.to_ascii_lowercase();
        if note.chars().count() <= 24 && synthetic_voice(note) {
            stripped = true;
            String::new()
        } else if let Some(rest) = lower
            .strip_prefix("feat.")
            .or_else(|| lower.strip_prefix("feat "))
            .or_else(|| lower.strip_prefix("ft."))
            .or_else(|| lower.strip_prefix("ft "))
        {
            let credit = note[note.len() - rest.len()..].trim();
            if !credit.is_empty() && synthetic_voice(credit) {
                stripped = true;
                String::new()
            } else {
                caps[0].to_owned()
            }
        } else {
            caps[0].to_owned()
        }
    });
    let mut title = trim_title(&without_notes);
    if let Some(feat) = FEAT_INLINE.captures(title)
        && synthetic_voice(feat[1].trim())
    {
        title = trim_title(&title[..feat.get(0)?.start()]);
        stripped = true;
    }
    for sep in [" / ", " | ", " - ", "/"] {
        if let Some((raw_left, raw_right)) = title.rsplit_once(sep) {
            let left = raw_left.trim();
            let right = raw_right.trim();
            if !left.is_empty() && !right.is_empty() {
                if synthetic_voice(right) && !synthetic_voice(left) {
                    title = trim_title(left);
                    stripped = true;
                    break;
                }
                if synthetic_voice(left) && !synthetic_voice(right) {
                    title = trim_title(right);
                    stripped = true;
                    break;
                }
            }
        }
    }
    (stripped && !title.is_empty()).then(|| title.to_owned())
}

/// Returns the normalized original song title (and optional original artist
/// hint) when a track is a cover or voicebank-credited upload whose primary
/// `title + artist` lookup failed. Returns `None` for altered-lyric covers
/// (parodies/translations) and ordinary non-cover titles.
pub(super) fn cover_fallback_title(signature: &Signature<'_>) -> Option<(String, Option<String>)> {
    let (title, original_artist) = if let Some(cover) = cover_info(signature.title, signature.artist)
    {
        if cover.altered_lyrics {
            return None;
        }
        (cover.title, cover.original_artist)
    } else if let Some(stripped) = voicebank_stripped_title(signature.title) {
        (stripped, None)
    } else {
        return None;
    };
    let norm = normalize(&title);
    let long_enough = norm.chars().count() >= 2
        || title
            .chars()
            .any(|ch| super::is_kana(ch) || super::is_han(ch));
    long_enough.then_some((title, original_artist))
}

/// Matches a candidate returned by a title-only fallback search for an
/// original song (no artist filter). Rejects altered covers and edition
/// mismatches, requires normalized title equality, and enforces a sane
/// cover duration window when both durations are known.
pub(super) fn title_only_matches(
    target_title: &str,
    requested_duration_ms: u32,
    candidate_title: &str,
    candidate_artist: &str,
    candidate_duration_ms: Option<f64>,
) -> bool {
    if version_mismatch("", candidate_title) {
        return false;
    }
    if cover_info(candidate_title, candidate_artist).is_some_and(|cover| cover.altered_lyrics) {
        return false;
    }
    if !title_matches_with_variants(target_title, candidate_title) {
        return false;
    }
    if requested_duration_ms > 0
        && let Some(cand_ms) = candidate_duration_ms
    {
        if !(1000.0..=3_600_000.0).contains(&cand_ms) {
            return false;
        }
        let playing = f64::from(requested_duration_ms);
        if cand_ms < playing * 0.5 || cand_ms > playing * 1.5 {
            return false;
        }
    }
    true
}

/// Fold width/case, featured-artist suffixes, display annotations and punctuation.
pub(super) fn normalize(value: &str) -> String {
    let mut folded = fold_width(value).to_lowercase();
    for marker in [" feat.", " feat ", " ft.", "(feat"] {
        if let Some(index) = folded.find(marker).filter(|index| *index > 0) {
            folded.truncate(index);
        }
    }
    let stripped = strip_parens_and_feat(&folded);
    let canonical: String = stripped.chars().filter(|ch| ch.is_alphanumeric()).collect();
    if canonical.is_empty() {
        folded.chars().filter(|ch| ch.is_alphanumeric()).collect()
    } else {
        canonical
    }
}

pub(super) fn artists(value: &str) -> Vec<String> {
    static ARTIST_SEPARATOR: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)\s+(?:feat\.?|ft\.?|×|x|&|and|with|/|・)\s+|[,、，]").unwrap()
    });
    let folded = fold_width(value);
    let mut names = Vec::new();
    for part in ARTIST_SEPARATOR.split(&folded) {
        let name = normalize(part.trim().strip_suffix(" - Topic").unwrap_or(part.trim()));
        if !name.is_empty() && !names.contains(&name) {
            names.push(name);
        }
    }
    names
}

pub(super) fn artist_matches(requested: &str, candidate: &str) -> bool {
    let candidate_names = artists(candidate);
    artists(requested)
        .iter()
        .any(|name| candidate_names.contains(name))
}

const LIVE: u32 = 1;
const TV_SIZE: u32 = 1 << 3;
const VIDEO_DURATION_TOLERANCE_MS: f64 = 1500.0;

fn version_flags(title: &str) -> u32 {
    static VERSION: LazyLock<regex::RegexSet> = LazyLock::new(|| {
        regex::RegexSet::new([
            r"(?i)[ (\[【/–—-](?:live(?:\s+(?:at|in|from|version|ver\.?|[12]\d{3})\b[^)\]】]*)?|ライブ)(?:$|[)\]】|/])|ライブ(?:版|バージョン|映像|音源)",
            r"(?i)\binstrumental\b|\binst\.?\b|\boff[ -]?vocal\b|カラオケ|\bkaraoke\b",
            r"(?i)\bremix\b|リミックス",
            r"(?i)\btv[ -]?(?:size|edit|ver(?:sion)?\b)|テレビ(?:サイズ|版)|TV(?:サイズ|版)",
            r"(?i)\bacoustic\b|アコースティック",
            r"(?i)\bnightcore\b|\bsped[ -]?up\b|\bslowed\b",
        ])
        .unwrap()
    });
    let folded = fold_width(title);
    let explicit = VERSION
        .matches(&folded)
        .into_iter()
        .fold(0, |bits, index| bits | (1 << index));
    if video_credit(title).is_some_and(|credit| credit.television_clip) {
        explicit | TV_SIZE
    } else {
        explicit
    }
}

pub(super) fn version_mismatch(requested: &str, candidate: &str) -> bool {
    static LIVE_DETAIL: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)(?:\blive\s+(?:at\s+|from\s+|in\s+)?|ライブ\s*[@＠]\s*)([^()\[\]【】]+)$")
            .unwrap()
    });
    let live_detail = |title: &str| {
        let folded = fold_width(title);
        let title = folded.trim_end_matches([' ', ')', ']', '】']);
        LIVE_DETAIL.captures(title).and_then(|parts| {
            let detail = normalize(parts.get(1)?.as_str());
            (!matches!(detail.as_str(), "" | "version" | "ver")).then_some(detail)
        })
    };
    let requested_version = version_flags(requested);
    requested_version != version_flags(candidate)
        || (requested_version & LIVE != 0 && live_detail(requested) != live_detail(candidate))
}

fn strip_edition_suffix(title: &str) -> &str {
    static SUFFIX: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)(?:\s*[-–—/|]\s*|\s+|\s*[\[(【])(?:tv[ -]?(?:size|edit|ver(?:sion)?\.?)|(?:テレビ|TV)(?:サイズ|版)|live(?:[ -]?(?:version|ver\.?))?|ライブ(?:版|バージョン)?|full[ -]?(?:size|version|ver\.?)|フル(?:サイズ|バージョン))[\])】]?\s*$").unwrap()
    });
    SUFFIX
        .find(title)
        .map_or(title, |suffix| title[..suffix.start()].trim_end())
}

pub(super) fn plain_work_title(signature: &Signature<'_>) -> Option<String> {
    let version = version_flags(signature.title);
    if version & !(LIVE | TV_SIZE) != 0 || cover_info(signature.title, signature.artist).is_some() {
        return None;
    }
    if let Some(credit) = video_credit(signature.title) {
        return Some(credit.work_title(signature.artist).to_owned());
    }
    (version & (LIVE | TV_SIZE) != 0)
        .then(|| {
            strip_parens_and_feat(trim_title(strip_edition_suffix(&fold_width(
                signature.title,
            ))))
        })
        .filter(|title| !title.is_empty())
}

pub(super) fn requires_verified_timeline(signature: &Signature<'_>) -> bool {
    version_flags(signature.title) != 0
        || cover_info(signature.title, signature.artist).is_some()
        || video_credit(signature.title)
            .and_then(|credit| credit.artist)
            .is_some_and(|artist| !artist_matches(&artist, signature.artist))
}

fn strip_parens_and_feat(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut depth = 0usize;
    for ch in text.chars() {
        match ch {
            '(' | '[' | '【' | '〔' | '（' | '［' => depth += 1,
            ')' | ']' | '】' | '〕' | '）' | '］' => depth = depth.saturating_sub(1),
            _ if depth == 0 => out.push(ch),
            _ => {}
        }
    }
    let lower = out.to_ascii_lowercase();
    for marker in [" feat.", " feat ", " ft.", " ft "] {
        if let Some((before, _)) = lower.split_once(marker) {
            return out[..before.len()].trim().to_owned();
        }
    }
    out.trim().to_owned()
}

pub(super) fn title_search_variants(title: &str) -> Vec<String> {
    let raw = title.trim().to_owned();
    let clean = cover_info(title, "")
        .map(|cover| cover.title)
        .or_else(|| video_credit(title).map(|credit| credit.title))
        .or_else(|| voicebank_stripped_title(title))
        .unwrap_or_else(|| {
            strip_parens_and_feat(trim_title(strip_edition_suffix(&fold_width(title))))
        });
    if clean.is_empty() || clean == raw {
        vec![raw]
    } else {
        vec![raw, clean]
    }
}

pub(super) fn first_artist_name(artist: &str) -> &str {
    let first_credit = artist.split([',', '、']).next().unwrap_or(artist);
    first_credit
        .split_once(" / ")
        .map_or(first_credit, |(first, _)| first)
        .trim()
}

pub(super) fn title_matches_with_variants(requested: &str, candidate: &str) -> bool {
    if version_mismatch(requested, candidate)
        || (cover_info(requested, "").is_none() && cover_info(candidate, "").is_some())
    {
        return false;
    }
    let found = title_search_variants(candidate);
    title_search_variants(requested)
        .iter()
        .map(|title| normalize(title))
        .filter(|title| !title.is_empty())
        .any(|title| found.iter().any(|candidate| normalize(candidate) == title))
}

fn is_synthetic_voice_token(token: &str) -> bool {
    const PREFIXES: &[&str] = &[
        "初音ミク",
        "hatsunemiku",
        "鏡音リン",
        "kagaminerin",
        "鏡音レン",
        "kagaminelen",
        "巡音ルカ",
        "megurineluka",
        "小春六花",
        "koharurikka",
        "夏色花梨",
        "natsukikarin",
        "花隈千冬",
        "hanakumachifuyu",
        "宮舞モカ",
        "miyamaimoka",
        "弦巻マキ",
        "tsurumakimaki",
        "桜乃そら",
        "harunosora",
        "京町セイカ",
        "kyomachiseika",
        "可不",
        "星界",
        "裏命",
        "狐子",
        "羽累",
        "重音テト",
        "kasaneteto",
        "結月ゆかり",
        "yuzukiyukari",
        "紲星あかり",
        "kizunaakari",
        "東北ずん子",
        "東北きりたん",
        "東北イタコ",
        "ずんだもん",
        "zundamon",
        "四国めたん",
        "春日部つむぎ",
        "雨晴はう",
        "波音リツ",
        "namineritsu",
        "冥鳴ひまり",
        "櫻歌ミコ",
        "ナースロボ",
        "琴葉茜",
        "琴葉葵",
        "琴葉姉妹",
        "音街ウナ",
        "otomachiuna",
        "鳴花ヒメ",
        "鳴花ミコト",
        "歌愛ユキ",
        "kaaiyuki",
        "氷山キヨテル",
        "猫村いろは",
        "神威がくぽ",
        "足立レイ",
        "adachirei",
        "ゲキヤク",
        "カゼヒキ",
        "健音テイ",
        "桃音モモ",
        "唄音ウタ",
        "デフォ子",
        "欲音ルコ",
        "雪歌ユフ",
        "双葉湊音",
        "雙葉湊音",
        "紡乃世詞音",
        "夢ノ結唱",
        "さとうささら",
        "すずきつづみ",
        "知声",
        "洛天依",
        "luotianyi",
        "vflower",
        "v4flower",
        "flower",
        "gumi",
        "megpoid",
        "kaito",
        "meiko",
        "vocaloid",
        "ボカロ",
        "synthv",
        "synthesizerv",
        "cevio",
        "voisona",
        "voicevox",
        "utau",
        "neutrino",
        "aivoice",
        "diffsinger",
    ];
    PREFIXES.iter().any(|voice| token.starts_with(voice))
        || matches!(token, "kafu" | "kafuai" | "kafucevio")
}

pub(super) fn synthetic_voice(name: &str) -> bool {
    let parts = artists(name);
    !parts.is_empty() && parts.iter().all(|part| is_synthetic_voice_token(part))
}

pub(super) fn recording_artist_matches(signature: &Signature<'_>, candidate: &str) -> bool {
    let Some(cover) = cover_info(signature.title, signature.artist) else {
        if let Some(artist) = video_credit(signature.title).and_then(|credit| credit.artist) {
            return artist_matches(&artist, candidate);
        }
        return artist_matches(signature.artist, candidate);
    };
    if let Some(performer) = cover
        .performer
        .as_deref()
        .filter(|name| !synthetic_voice(name))
    {
        return artist_matches(performer, candidate);
    }
    let candidate_names = artists(candidate);
    artists(signature.artist)
        .into_iter()
        .any(|name| !synthetic_voice(&name) && candidate_names.contains(&name))
}

/// A lyric service must agree on both recording credits and version. Covers
/// require the normal close duration bound even at loosely matched providers.
pub(super) fn same_recording_within(
    signature: &Signature<'_>,
    title: &str,
    artist: &str,
    duration_ms: Option<f64>,
    tolerance_ms: f64,
) -> bool {
    let cover = cover_info(signature.title, signature.artist);
    let video = video_credit(signature.title);
    let candidate_cover = cover_info(title, artist);
    if cover.as_ref().is_some_and(|cover| cover.altered_lyrics)
        || candidate_cover
            .as_ref()
            .is_some_and(|cover| cover.altered_lyrics)
    {
        // A verified uploader can release several language versions. Keep
        // the explicit lyric-alteration qualifier when matching those editions.
        let full_title = |value: &str| {
            fold_width(value)
                .to_lowercase()
                .chars()
                .filter(|character| character.is_alphanumeric())
                .collect::<String>()
        };
        if full_title(signature.title) != full_title(title) {
            return false;
        }
    }
    let title_matches = title_matches_with_variants(signature.title, title)
        || cover.as_ref().is_some_and(|cover| {
            !version_mismatch(signature.title, title)
                && title_matches_with_variants(&cover.title, title)
        })
        || video.as_ref().is_some_and(|credit| {
            let work = credit.work_title(signature.artist);
            work != credit.title
                && !version_mismatch(signature.title, title)
                && title_matches_with_variants(work, title)
        });
    if !title_matches || !recording_artist_matches(signature, artist) {
        return false;
    }
    let candidate_video = video_credit(title);
    if candidate_video
        .as_ref()
        .and_then(|credit| credit.artist.as_deref())
        .is_some_and(|credit| !recording_artist_matches(signature, credit))
    {
        return false;
    }
    if let Some((requested, found)) = cover
        .as_ref()
        .and_then(|cover| cover.performer.as_deref())
        .zip(
            candidate_cover
                .as_ref()
                .and_then(|cover| cover.performer.as_deref()),
        )
        && !artist_matches(requested, found)
    {
        return false;
    }
    let alternate_video = video.is_some()
        || candidate_video.is_some()
        || (version_flags(signature.title) | version_flags(title)) & (LIVE | TV_SIZE) != 0;
    let strict = alternate_video
        || cover.is_some()
        || candidate_cover.is_some()
        || version_flags(signature.title) != 0
        || version_flags(title) != 0;
    if signature.duration_ms == 0 {
        return !strict;
    }
    let tolerance_ms = if alternate_video {
        tolerance_ms.min(VIDEO_DURATION_TOLERANCE_MS)
    } else if strict {
        tolerance_ms.min(DURATION_TOLERANCE_MS)
    } else {
        tolerance_ms
    };
    duration_ms.is_some_and(|ms| {
        (1000.0..=3_600_000.0).contains(&ms)
            && (ms - f64::from(signature.duration_ms)).abs() <= tolerance_ms
    })
}

pub(super) fn same_recording(
    signature: &Signature<'_>,
    title: &str,
    artist: &str,
    duration_ms: Option<f64>,
) -> bool {
    same_recording_within(signature, title, artist, duration_ms, DURATION_TOLERANCE_MS)
}
