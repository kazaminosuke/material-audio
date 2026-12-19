// SPDX-License-Identifier: GPL-3.0-or-later

//! When each word of a song's lyrics is sung, worked out from the song.
//!
//! Lyrics without times are laid along the song from end to end. Those that
//! have them are only put right: what they say is moved as a whole to where
//! most of it was heard, and a line is then moved by itself when it was heard
//! elsewhere nearby, or so clearly that there's no doubt. Whatever was not
//! made out stays where the lyrics had it.

use serde::Serialize;
use unicode_normalization::UnicodeNormalization;

use crate::{
    kana::{self, is_kana, is_kanji},
    lattice::{self, Anchor, Lattice, Spans, Unaligned},
    reading::Reader,
    scores::{LETTERS, Scores, UNKNOWN, letters},
    sound, speech, tifa_reading,
};

const FRAME_MS: f32 = 20.0;
/// the longest song taken, in samples
pub const LONGEST: usize = 15 * 60 * sound::RATE;

/// the model tells of a sound once it has heard it. People time lyrics to
/// where it begins: this much sooner, by thirty songs timed by hand
const LATE_MS: f32 = 70.0;

// how a line is kept to the time its lyrics have for it, found by trying it
// out on lyrics of one source with another's for the truth
const SLACK_MS: f32 = 150.0;
const COST_PER_MS: f32 = 0.01;
const MOST_COST: f32 = 20.0;
/// a line heard further from its time than this
const NEARBY_MS: f32 = 500.0;
/// must be heard as clearly as this to be believed
pub(crate) const CLEAR: f32 = 0.85;
/// and one heard less clearly than this, no further away than that
const FAINT: f32 = 0.4;
const FAINT_MS: f32 = 200.0;
/// lines this far apart agree on how far the song is from its lyrics
const TOGETHER_MS: f32 = 150.0;
/// the least of them that must agree
const AGREED: f32 = 0.3;

/// a word is taken to be held until the next, for up to this long
const HELD_MS: u32 = 900;
/// less likely than this, nothing is being sung
const VOICE: f32 = 0.35;
/// silence shorter than this is a breath, in frames
const BREATH: usize = 12;
/// people time a line to go on this long after it's sung
const TAIL_MS: u32 = 300;

/// a stretch of a line, and the ways it may be heard
#[derive(Debug, PartialEq, Eq)]
pub(crate) struct Piece {
    /// in UTF-16 units, as Qt counts
    pub at: usize,
    pub length: usize,
    pub ways: Vec<Vec<u16>>,
    /// Optional kana reading parallel to `ways` for non-trivial kanji/counter choices.
    pub way_kana: Vec<Option<String>>,
}

impl Piece {
    pub(crate) fn simple(at: usize, length: usize, ways: Vec<Vec<u16>>) -> Self {
        Self {
            at,
            length,
            ways,
            way_kana: Vec::new(),
        }
    }
}

/// the ways some kana may be heard: as they are, as hiragana, stripped ー,
/// sustained おう/えい, and in romaji
fn kana_ways(text: &str) -> Vec<Vec<u16>> {
    let hira = kana::to_hiragana(text);
    let morae = kana::morae(text);
    let spelled: Vec<_> = morae
        .iter()
        .filter(|mora| mora.kana != "ー")
        .cloned()
        .collect();
    let romaji = kana::romaji(&spelled).replace('\'', "");
    let mut out = vec![letters(text), letters(&hira), letters(&romaji)];
    if hira.contains('ー') {
        let stripped = hira.replace('ー', "");
        if !stripped.is_empty() {
            out.push(letters(&stripped));
        }
    }
    let mut sustained: Vec<kana::Mora> = Vec::with_capacity(spelled.len());
    let mut prev_vowel = "";
    for mora in &spelled {
        if mora.onset.is_empty()
            && ((mora.vowel == "u" && prev_vowel == "o")
                || (mora.vowel == "i" && prev_vowel == "e"))
            && !sustained.is_empty()
        {
            continue;
        }
        if !mora.is_geminate() && !mora.is_nasal() {
            prev_vowel = mora.vowel;
        }
        sustained.push(mora.clone());
    }
    if sustained.len() < spelled.len() {
        let short_kana: String = sustained.iter().map(|m| m.kana.as_str()).collect();
        let short_romaji = kana::romaji(&sustained).replace('\'', "");
        out.push(letters(&kana::to_hiragana(&short_kana)));
        out.push(letters(&short_romaji));
    }
    out
}

/// a line in the pieces it can be timed by: kanji by what is read over them,
/// kana by the mora, Hangul by the syllable, and anything else by the word
fn pieces(reader: &Reader, line: &str) -> Result<Vec<Piece>, String> {
    let ruby = reader.ruby(line)?;
    let mut words: Vec<crate::reading::Word> = Vec::new();
    let mut people_flags: Vec<bool> = Vec::new();
    for word in reader.words(line)? {
        if let Some(prev) = words.last_mut()
            && prev.end == word.start
            && &line[word.start..word.end] == "人"
            && let Some(counter) = kana::isolated_people(line, prev.start, word.end)
        {
            prev.end = word.end;
            prev.reading = std::mem::replace(&mut prev.sound, counter.into());
            prev.reading.push_str(&word.sound);
            if let Some(flag) = people_flags.last_mut() {
                *flag = true;
            }
        } else {
            words.push(word);
            people_flags.push(false);
        }
    }
    let word_spans: Vec<(usize, usize, &crate::reading::Word, bool)> = words
        .iter()
        .zip(&people_flags)
        .map(|(w, &is_people)| {
            (
                line[..w.start].encode_utf16().count(),
                line[w.start..w.end].encode_utf16().count(),
                w,
                is_people,
            )
        })
        .collect();
    let japanese = line
        .chars()
        .any(|c| is_kana(c) || kana::is_halfwidth_kana(c));
    let chars: Vec<char> = line.chars().collect();
    // where each is, as Qt counts
    let mut places = Vec::with_capacity(chars.len() + 1);
    places.push(0);
    for c in &chars {
        places.push(places[places.len() - 1] + c.len_utf16());
    }
    let mut found: Vec<Piece> = Vec::new();
    let mut at = 0;
    while at < chars.len() {
        let c = chars[at];
        let part = |end: usize| chars[at..end].iter().collect::<String>();
        let hangul = |c: char| matches!(c, '가'..='힣');
        let people_hit = word_spans
            .iter()
            .find(|&&(w_at, _, _, is_people)| is_people && w_at == places[at]);
        let halfwidth_hit = if kana::is_halfwidth_kana(c) {
            word_spans
                .iter()
                .find(|&&(w_at, _, _, _)| w_at == places[at])
        } else {
            None
        };
        type TaggedWay = (Vec<u16>, Option<String>);
        let (end, raw_ways): (usize, Vec<TaggedWay>) =
            if let Some(&(w_at, w_len, word, _)) = people_hit {
                let end = (at..chars.len())
                    .find(|&end| places[end] >= w_at + w_len)
                    .unwrap_or(chars.len());
                let written = part(end);
                let mut tagged: Vec<TaggedWay> = kana_ways(&word.sound)
                    .into_iter()
                    .map(|way| (way, Some(word.sound.clone())))
                    .collect();
                if !word.reading.is_empty() && word.reading != word.sound {
                    tagged.extend(
                        kana_ways(&word.reading)
                            .into_iter()
                            .map(|way| (way, Some(word.reading.clone()))),
                    );
                }
                tagged.push((
                    written
                        .chars()
                        .flat_map(|c| {
                            let known = letters(&c.to_string());
                            if known.is_empty() {
                                vec![UNKNOWN]
                            } else {
                                known
                            }
                        })
                        .collect(),
                    None,
                ));
                (end, tagged)
            } else if let Some(over) = ruby.iter().find(|over| over.at == places[at]) {
                let end = (at..chars.len())
                    .find(|&end| places[end] >= over.at + over.length)
                    .unwrap_or(chars.len());
                let written = part(end);
                let mut tagged: Vec<TaggedWay> = kana_ways(&over.kana)
                    .into_iter()
                    .map(|way| (way, Some(over.kana.clone())))
                    .collect();
                let mut extra = 0;
                for alt in crate::english::singing_alternates(&written)
                    .iter()
                    .map(|&s| s.to_owned())
                    .chain(reader.other_sounds(&written))
                {
                    if alt != over.kana && !alt.is_empty() {
                        tagged.extend(
                            kana_ways(&alt)
                                .into_iter()
                                .map(|way| (way, Some(alt.clone()))),
                        );
                        extra += 1;
                        if extra >= 2 {
                            break;
                        }
                    }
                }
                // the kanji themselves, as far as the model knows them
                tagged.push((
                    written
                        .chars()
                        .flat_map(|c| {
                            let known = letters(&c.to_string());
                            if known.is_empty() {
                                vec![UNKNOWN]
                            } else {
                                known
                            }
                        })
                        .collect(),
                    None,
                ));
                (end, tagged)
            } else if let Some(&(w_at, w_len, word, _)) = halfwidth_hit {
                let end = (at..chars.len())
                    .find(|&end| places[end] >= w_at + w_len)
                    .unwrap_or(chars.len());
                let tagged = kana_ways(&word.sound)
                    .into_iter()
                    .map(|way| (way, None))
                    .collect();
                (end, tagged)
            } else if is_kana(c) {
                let joins = |c: char| {
                    matches!(
                        kana::hiragana(c),
                        'ぁ' | 'ぃ' | 'ぅ' | 'ぇ' | 'ぉ' | 'ゃ' | 'ゅ' | 'ょ' | 'ゎ' | 'ー'
                    )
                };
                let doubles = |c: char| kana::hiragana(c) == 'っ';
                let mut end = at + 1;
                while end < chars.len()
                    && is_kana(chars[end])
                    && (joins(chars[end]) || doubles(chars[end - 1]))
                {
                    end += 1;
                }
                let span_len = places[end] - places[at];
                let written = part(end);
                let mut tagged = Vec::new();
                // Particles は -> わ, へ -> え: offer spoken sound alongside written kana.
                if let Some(&(_, _, word, _)) = word_spans.iter().find(|&&(w_at, w_len, w, _)| {
                    w_at == places[at]
                        && w_len == span_len
                        && !w.sound.is_empty()
                        && w.sound != w.reading
                }) {
                    tagged.extend(kana_ways(&word.sound).into_iter().map(|way| (way, None)));
                }
                tagged.extend(kana_ways(&written).into_iter().map(|way| (way, None)));
                (end, tagged)
            } else if is_kanji(c) {
                let known = letters(&c.to_string());
                (
                    at + 1,
                    vec![(
                        if known.is_empty() {
                            vec![UNKNOWN]
                        } else {
                            known
                        },
                        None,
                    )],
                )
            } else if hangul(c) {
                (at + 1, vec![(letters(&part(at + 1)), None)])
            } else if c.is_alphanumeric() {
                let mut end = at + 1;
                while end < chars.len()
                    && (chars[end].is_alphanumeric()
                        || matches!(chars[end], '\'' | '’' | '\u{300}'..='\u{36f}'))
                    && !is_kana(chars[end])
                    && !kana::is_halfwidth_kana(chars[end])
                    && !is_kanji(chars[end])
                    && !hangul(chars[end])
                {
                    end += 1;
                }
                let written = part(end);
                let mut tagged = vec![(letters(&written), None)];
                let normalized: String = written.nfkc().collect();
                if japanese && normalized.bytes().all(|b| b.is_ascii_digit()) {
                    tagged.extend(
                        kana_ways(&kana::number(&normalized))
                            .into_iter()
                            .map(|way| (way, None)),
                    );
                } else if japanese
                    && !normalized.is_empty()
                    && normalized
                        .bytes()
                        .all(|b| b.is_ascii_alphabetic() || b == b'\'')
                {
                    let lower = normalized.to_ascii_lowercase();
                    if let Some(acronym) = crate::english::acronym_kana(&normalized)
                        && (normalized.len() <= 2 || crate::english::tifa_phones(&lower).is_none())
                    {
                        tagged.extend(kana_ways(&acronym).into_iter().map(|way| (way, None)));
                    }
                    if let Some(kata) = crate::english::katakana_romaji(&lower) {
                        tagged.push((letters(&kata), None));
                    }
                }
                (end, tagged)
            } else {
                (at + 1, Vec::new())
            };
        let mut ways: Vec<Vec<u16>> = Vec::new();
        let mut way_kana: Vec<Option<String>> = Vec::new();
        for (way, kana_label) in raw_ways {
            if !way.is_empty() && !ways.contains(&way) {
                ways.push(way);
                way_kana.push(kana_label);
            }
        }
        found.push(Piece {
            at: places[at],
            length: places[end] - places[at],
            ways,
            way_kana,
        });
        at = end;
    }
    // what makes no sound of its own goes with the piece before, up to where
    // the line would be broken
    let mut merged: Vec<Piece> = Vec::new();
    for piece in found {
        if !piece.ways.is_empty() {
            merged.push(piece);
        } else if let Some(last) = merged.last_mut()
            && last.at + last.length == piece.at
            && !line
                .encode_utf16()
                .nth(piece.at)
                .is_some_and(|unit| unit == u16::from(b' ') || unit == 0x3000)
        {
            last.length += piece.length;
        }
    }
    Ok(merged)
}

#[cfg_attr(test, derive(serde::Deserialize))]
#[derive(Clone, Debug, Serialize, PartialEq)]
pub struct TimedWord {
    pub at: usize,
    pub length: usize,
    pub start: u32,
    pub end: u32,
}

#[cfg_attr(test, derive(serde::Deserialize))]
#[derive(Clone, Debug, Serialize, PartialEq)]
pub struct TimedLine {
    pub start: u32,
    pub end: u32,
    /// 0 to 1; 0 too for a line with nothing to hear
    pub confidence: f32,
    /// Optional second-pass singing acoustic similarity (TIFA), when refined
    #[cfg_attr(test, serde(default))]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub clarity: Option<f32>,
    /// whether it was made out, or only left where the lyrics had it
    pub heard: bool,
    pub words: Vec<TimedWord>,
    /// Un-inflated acoustic release before `hold()` adds `falls_silent` / `TAIL_MS`.
    #[serde(skip)]
    pub(crate) raw_end: u32,
    /// Optional non-primary kanji readings chosen by Stage 1 for TIFA retry.
    #[serde(skip)]
    pub(crate) reading_hints: Vec<tifa_reading::Override>,
}

#[derive(Debug, Serialize)]
pub struct Timed {
    pub lines: Vec<TimedLine>,
    pub confidence: f32,
    /// how much later the song is than the lyrics say, in milliseconds
    #[serde(skip_serializing_if = "Option::is_none")]
    pub offset: Option<i32>,
    /// how many of the lines say so, 0 to 1
    pub agreement: f32,
    /// whether the lyrics' own times were kept to
    pub anchored: bool,
}

/// what a line was found to be
#[derive(Clone)]
struct Found {
    /// its pieces' first and last moments, in milliseconds, for those heard
    pieces: Vec<Option<(f32, f32)>>,
    confidence: f32,
    reading_hints: Vec<tifa_reading::Override>,
}

impl Found {
    fn start(&self) -> Option<f32> {
        self.pieces
            .iter()
            .flatten()
            .map(|span| span.0)
            .reduce(f32::min)
    }
}

/// `lines` as they are in the lattice
struct Laid {
    lattice: Lattice,
    /// for each line, for each piece, where its ways are
    places: Vec<Vec<Vec<std::ops::Range<usize>>>>,
}

impl Laid {
    fn new(lines: &[Vec<Piece>]) -> Self {
        let mut lattice = Lattice::default();
        let places = lines
            .iter()
            .enumerate()
            .map(|(line, pieces)| {
                pieces
                    .iter()
                    .enumerate()
                    .map(|(index, piece)| lattice.add(&piece.ways, (index == 0).then_some(line)))
                    .collect()
            })
            .collect();
        Self { lattice, places }
    }

    fn find(&self, line_pieces: &[Vec<Piece>], scores: &Scores, spans: &Spans) -> Vec<Found> {
        let ms = |frame: usize| (frame as f32 * FRAME_MS - latency(scores)).max(0.0);
        self.places
            .iter()
            .zip(line_pieces)
            .map(|(pieces, meta)| {
                let mut sure = Vec::new();
                let mut reading_hints: Vec<tifa_reading::Override> = Vec::new();
                let pieces = pieces
                    .iter()
                    .zip(meta)
                    .map(|(ways, piece_meta)| {
                        let mut whole: Option<(usize, usize)> = None;
                        let mut winner: Option<usize> = None;
                        let mut piece_sure = Vec::new();
                        for (way_idx, range) in ways.iter().enumerate() {
                            for at in range.clone() {
                                let Some(span) = spans[at] else {
                                    continue;
                                };
                                winner = Some(way_idx);
                                let letter = self.lattice.letter(at);
                                if letter != UNKNOWN {
                                    let c = lattice::confidence(scores, letter, span);
                                    sure.push(c);
                                    piece_sure.push(c);
                                }
                                whole = Some(whole.map_or(span, |whole| {
                                    (whole.0.min(span.0), whole.1.max(span.1))
                                }));
                            }
                        }
                        if let Some(way_idx) = winner
                            && way_idx > 0
                            && reading_hints.len() < 16
                            && piece_meta.length > 0
                            && let Some(Some(kana)) = piece_meta.way_kana.get(way_idx)
                            && piece_meta.way_kana.first().and_then(Option::as_deref)
                                != Some(kana.as_str())
                            && kana.chars().all(is_kana)
                            && kana.encode_utf16().count() <= 128
                        {
                            let piece_conf =
                                piece_sure.iter().sum::<f32>() / piece_sure.len().max(1) as f32;
                            let non_overlapping = reading_hints
                                .last()
                                .is_none_or(|prev| prev.at + prev.length <= piece_meta.at);
                            if piece_conf >= 0.55 && non_overlapping {
                                reading_hints.push(tifa_reading::Override {
                                    at: piece_meta.at,
                                    length: piece_meta.length,
                                    kana: kana.clone(),
                                });
                            }
                        }
                        whole.map(|(start, end)| (ms(start), ms(end)))
                    })
                    .collect();
                Found {
                    pieces,
                    confidence: sure.iter().sum::<f32>() / sure.len().max(1) as f32,
                    reading_hints,
                }
            })
            .collect()
    }
}

/// how far most lines were heard from their times, going by those heard best;
/// and how much of the remaining lines agree (excluding self-agreement so a
/// single loud line on a short drifting clip cannot anchor the whole song)
fn offset(found: &[Found], known: &[u32]) -> (f32, f32) {
    let apart: Vec<(f32, f32)> = found
        .iter()
        .zip(known)
        .filter_map(|(line, &known)| Some((line.start()? - known as f32, line.confidence + 1e-6)))
        .collect();
    if apart.is_empty() {
        return (0.0, 0.0);
    }
    if apart.len() == 1 {
        return (apart[0].0, 1.0);
    }
    let near = |at: f32, (apart, sure): (f32, f32)| {
        sure * (-((apart - at) / TOGETHER_MS).powi(2) / 2.0).exp()
    };
    let peer_stats = |at: f32| {
        let mut sum = 0.0f32;
        let mut top = -1.0f32;
        let mut top_idx = 0usize;
        for (idx, &each) in apart.iter().enumerate() {
            let weight = near(at, each);
            sum += weight;
            if weight > top {
                top = weight;
                top_idx = idx;
            }
        }
        let peer: f32 = apart
            .iter()
            .enumerate()
            .filter(|&(idx, _)| idx != top_idx)
            .map(|(_, &each)| near(at, each))
            .sum();
        let other_total: f32 = apart
            .iter()
            .enumerate()
            .filter(|&(idx, _)| idx != top_idx)
            .map(|(_, each)| each.1)
            .sum();
        (peer, sum, other_total)
    };
    let Some(best) = apart.iter().map(|each| each.0).max_by(|&a, &b| {
        let (peer_a, sum_a, _) = peer_stats(a);
        let (peer_b, sum_b, _) = peer_stats(b);
        peer_a
            .total_cmp(&peer_b)
            .then_with(|| sum_a.total_cmp(&sum_b))
    }) else {
        return (0.0, 0.0);
    };
    let (peer, all, other_total) = peer_stats(best);
    let middle = apart
        .iter()
        .map(|&each| near(best, each) * each.0)
        .sum::<f32>()
        / all;
    (middle, peer / other_total.max(1e-6))
}

fn median_f32(values: &mut [f32]) -> f32 {
    values.sort_by(f32::total_cmp);
    let n = values.len();
    if n.is_multiple_of(2) {
        0.5 * (values[n / 2 - 1] + values[n / 2])
    } else {
        values[n / 2]
    }
}

/// Detect monotonic tempo/clock drift across 3+ heard lines so a scalar global
/// offset does not hard-pin drifting lines onto a single constant shift.
fn is_monotonic_drift(found: &[Found], known: &[u32], scalar_by: f32) -> bool {
    let pts: Vec<(f32, f32)> = found
        .iter()
        .zip(known)
        .filter_map(|(line, &at)| Some((at as f32, line.start()? - at as f32)))
        .collect();
    let n = pts.len();
    if n < 3 {
        return false;
    }
    let total_drift = pts[n - 1].1 - pts[0].1;
    if total_drift.abs() < 350.0 {
        return false;
    }
    let positive = total_drift > 0.0;
    let steps = n - 1;
    let mut consistent = 0usize;
    for pair in pts.windows(2) {
        let step = pair[1].1 - pair[0].1;
        let same_dir = if positive {
            step >= -150.0
        } else {
            step <= 150.0
        };
        if same_dir {
            consistent += 1;
        }
    }
    if consistent * 3 < steps * 2 {
        return false;
    }
    let t_mean = pts.iter().map(|&(t, _)| t).sum::<f32>() / n as f32;
    let d_mean = pts.iter().map(|&(_, d)| d).sum::<f32>() / n as f32;
    let sxx = pts.iter().map(|&(t, _)| (t - t_mean).powi(2)).sum::<f32>();
    if sxx < 1.0 {
        return false;
    }
    let sxy = pts
        .iter()
        .map(|&(t, d)| (t - t_mean) * (d - d_mean))
        .sum::<f32>();
    let slope = sxy / sxx;
    let intercept = d_mean - slope * t_mean;
    let mut lin_res: Vec<f32> = pts
        .iter()
        .map(|&(t, d)| (d - (intercept + slope * t)).abs())
        .collect();
    let mut sca_res: Vec<f32> = pts.iter().map(|&(_, d)| (d - scalar_by).abs()).collect();
    let lin_med = median_f32(&mut lin_res);
    let sca_med = median_f32(&mut sca_res);
    lin_med <= 300.0 && lin_med * 2.0 < sca_med
}

// The measured 70 ms delay belongs only to the music model.
fn latency(scores: &Scores) -> f32 {
    if scores.speech.is_some() {
        0.0
    } else {
        LATE_MS
    }
}

/// lays `lines` along what was heard. `known` has when each line starts where
/// the lyrics already say so, in milliseconds.
pub fn lay(
    reader: &Reader,
    scores: &Scores,
    lines: &[String],
    known: Option<&[u32]>,
) -> Result<Timed, String> {
    let lines: Vec<Vec<Piece>> = lines
        .iter()
        .map(|line| match scores.speech {
            Some(voice) => match speech::pieces(reader, voice, line) {
                Ok(parts) => Ok(parts),
                // Do not abort an entire song because one line has an unsupported script;
                // `laid.lattice.len() == 0` below still rejects an all-unsupported song.
                Err(err) if err == "no-words" => Ok(Vec::new()),
                Err(err) => Err(err),
            },
            None => pieces(reader, line),
        })
        .collect::<Result<_, _>>()?;
    let laid = Laid::new(&lines);
    if laid.lattice.len() == 0 {
        return Err("no-words".into());
    }
    let mut workspace = lattice::Workspace::default();
    let mut align = |anchors: Option<&[Anchor]>| {
        lattice::align_with_workspace(scores, &laid.lattice, anchors, &mut workspace)
            .map(|spans| laid.find(&lines, scores, &spans))
            .map_err(|error| match error {
                Unaligned::TooShort => "too-many-words".to_owned(),
                Unaligned::TooLong => "too-long".to_owned(),
            })
    };
    let mut found = align(None)?;

    // when each line starts; those not heard start when the lyrics have it
    let mut starts: Vec<Option<f32>> = found.iter().map(Found::start).collect();
    let mut heard: Vec<bool> = starts.iter().map(Option::is_some).collect();
    let (mut moved, mut agreement) = (None, 0.0);
    if let Some(known) = known.filter(|known| known.len() == lines.len()) {
        let (by, agreed) = offset(&found, known);
        agreement = agreed;
        if agreed >= AGREED && !is_monotonic_drift(&found, known, by) {
            moved = Some(by);
            let expected: Vec<f32> = known.iter().map(|&at| at as f32 + by).collect();
            let anchor = |at: f32| Anchor {
                at: (at + latency(scores)) / FRAME_MS,
                slack: SLACK_MS / FRAME_MS,
                cost: COST_PER_MS * FRAME_MS,
                most: MOST_COST,
            };
            let mut anchors: Vec<Anchor> = expected.iter().map(|&at| anchor(at)).collect();
            // Treat `known` as reference info, not a rigid oracle: a line that
            // already overcame the soft anchor penalty with solid acoustic
            // support (especially on 921-class w2v-BERT / synthetic singing)
            // should survive to downstream consistency checks instead of being
            // forcibly pinned back to `expected`.
            let clear = if scores.speech.is_some() { 0.72 } else { 0.62 };
            let believed = |line: &Found, expected: f32| {
                line.start().is_some_and(|start| {
                    let nearby = if line.confidence < FAINT {
                        FAINT_MS
                    } else {
                        NEARBY_MS
                    };
                    (start - expected).abs() < nearby || line.confidence >= clear
                })
            };
            let first = align(Some(&anchors))?;
            let sure: Vec<bool> = first
                .iter()
                .zip(&expected)
                .map(|(line, &expected)| believed(line, expected))
                .collect();
            // again with those not believed held where they were, so that
            // the rest aren't pushed about by them
            found = if sure.iter().all(|&sure| sure) {
                first
            } else {
                for (anchor, _) in anchors.iter_mut().zip(&sure).filter(|(_, sure)| !**sure) {
                    anchor.cost *= 5.0;
                    anchor.most = 1_000.0;
                }
                align(Some(&anchors))?
            };
            for (index, line) in found.iter().enumerate() {
                heard[index] = believed(line, expected[index]);
                starts[index] = if heard[index] {
                    line.start()
                } else {
                    Some(expected[index].max(0.0))
                };
            }
        }
    }

    let length = scores.frames() as f32 * FRAME_MS;
    let mut timed: Vec<TimedLine> = Vec::with_capacity(lines.len());
    for (index, (line, found)) in lines.iter().zip(&found).enumerate() {
        let mut words: Vec<TimedWord> = Vec::new();
        if heard[index] {
            for (piece, span) in line.iter().zip(&found.pieces) {
                if let Some((start, end)) = *span {
                    words.push(TimedWord {
                        at: piece.at,
                        length: piece.length,
                        start: start as u32,
                        end: end as u32,
                    });
                }
            }
        }
        let start = starts[index].map_or(u32::MAX, |start| start.min(length) as u32);
        let raw_end = words.last().map_or(start, |word| word.end);
        timed.push(TimedLine {
            start,
            end: raw_end,
            confidence: found.confidence,
            clarity: None,
            heard: heard[index],
            words,
            raw_end,
            reading_hints: if heard[index] {
                found.reading_hints.clone()
            } else {
                Vec::new()
            },
        });
    }
    hold(&mut timed, length as u32, &scores.voice);
    let sure: Vec<f32> = timed
        .iter()
        .zip(&lines)
        .filter(|(_, pieces)| !pieces.is_empty())
        .map(|(line, _)| line.confidence)
        .collect();
    Ok(Timed {
        lines: timed,
        confidence: sure.iter().sum::<f32>() / sure.len().max(1) as f32,
        offset: moved.map(|by| by.round() as i32),
        agreement,
        anchored: moved.is_some(),
    })
}

/// when what is being sung at `from` stops being sung, in milliseconds
fn falls_silent(voice: &[f32], from: u32) -> u32 {
    let frame = |ms: u32| ((ms as f32 + LATE_MS) / FRAME_MS) as usize;
    let mut quiet = 0;
    for (at, &sung) in voice.iter().enumerate().skip(frame(from)) {
        quiet = if sung < VOICE { quiet + 1 } else { 0 };
        if quiet >= BREATH {
            return ((at + 1 - quiet) as f32 * FRAME_MS) as u32;
        }
    }
    (voice.len() as f32 * FRAME_MS) as u32
}

/// the model marks where sounds begin, so each word is held until the next
/// does, or until nothing is sung; and a line with nothing to hear takes the
/// time between its neighbours
fn hold(lines: &mut [TimedLine], length: u32, voice: &[f32]) {
    let mut next = length;
    for line in lines.iter_mut().rev() {
        if line.start == u32::MAX {
            (line.start, line.end) = (next, next);
            continue;
        }
        if line.words.is_empty() {
            line.end = next.max(line.start);
        }
        let mut until = next;
        for word in line.words.iter_mut().rev() {
            let held = if voice.is_empty() {
                // No vocal-activity head: cap the hold instead of inferring silence.
                word.end + HELD_MS
            } else {
                falls_silent(voice, word.end)
                    .clamp(word.end, word.end + 4 * HELD_MS)
                    .min(until)
                    .max(until.min(word.end + HELD_MS / 4))
            };
            word.end = held.min(until).max(word.start);
            until = word.start;
        }
        if let Some(word) = line.words.last_mut() {
            word.end = (word.end + TAIL_MS).min(next).max(word.end);
            line.end = word.end;
        }
        next = line.start;
    }
    let mut last = 0;
    for line in lines.iter_mut() {
        if line.words.is_empty() && !line.heard && line.start == line.end {
            line.start = last.min(line.end);
        }
        last = line.end.max(last);
    }
}

/// whether every letter has a place among those a frame has
const _: () = assert!(UNKNOWN < LETTERS as u16);

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{lattice::tests::sure, scores::letters};

    fn lines(text: &[&str]) -> Vec<String> {
        text.iter().map(|line| line.to_string()).collect()
    }

    /// what would be heard if each letter were sung for four frames, with as
    /// many silent after; each line from the frame it has
    fn sung(parts: &[(usize, &str)]) -> Scores {
        let mut frames = Vec::new();
        for &(at, text) in parts {
            frames.resize(at.max(frames.len()), 0);
            for letter in letters(text) {
                frames.extend([letter; 4]);
                frames.extend([0; 4]);
            }
        }
        frames.extend([0; 50]);
        sure(&frames)
    }

    #[test]
    fn a_line_is_split_where_it_can_be_timed() {
        let reader = Reader::new().unwrap();
        let spans = |line: &str| {
            pieces(&reader, line)
                .unwrap()
                .iter()
                .map(|piece| (piece.at, piece.length))
                .collect::<Vec<_>>()
        };
        // 君 whole, then は; the space and the heart belong to nobody
        assert_eq!(spans("君は"), [(0, 1), (1, 1)]);
        assert_eq!(spans("Love ♥ きみ"), [(0, 4), (7, 1), (8, 1)]);
        // what is said as one is
        assert_eq!(spans("きゃっきゃ"), [(0, 2), (2, 3)]);
        assert_eq!(spans("사랑해"), [(0, 1), (1, 1), (2, 1)]);
        // a mark goes with the word it's after
        assert_eq!(spans("Oh! yeah"), [(0, 3), (4, 4)]);
        assert_eq!(spans("🎵 夢"), [(3, 1)]);
        assert_eq!(spans("♪"), []);
    }

    #[test]
    fn a_kanji_may_be_heard_as_it_is_read() {
        let reader = Reader::new().unwrap();
        let found = pieces(&reader, "夢").unwrap();
        assert!(found[0].ways.contains(&letters("ゆめ")));
        assert!(found[0].ways.contains(&letters("yume")));
        assert!(found[0].ways.contains(&letters("夢")));
        let found = pieces(&reader, "カード10枚").unwrap();
        assert!(found[0].ways.contains(&letters("か")));
        assert!(found[0].ways.contains(&letters("かー")));
        assert!(
            found
                .iter()
                .any(|piece| piece.ways.contains(&letters("じゅう")))
        );
        // Particles は -> わ, へ -> え, fullwidth digits, spaceless 一人,
        // singing alternates with romaji, and katakana-English in JP lines.
        let particle = pieces(&reader, "君は空へ").unwrap();
        assert!(particle[1].ways.contains(&letters("わ")));
        assert!(particle[1].ways.contains(&letters("wa")));
        assert!(particle[3].ways.contains(&letters("え")));
        assert!(particle[3].ways.contains(&letters("e")));
        let fullwidth_digits = pieces(&reader, "カードの１０枚").unwrap();
        assert!(
            fullwidth_digits
                .iter()
                .any(|p| p.ways.contains(&letters("じゅう")))
        );
        let alone = pieces(&reader, "一人で").unwrap();
        assert!(alone[0].ways.contains(&letters("ひとり")));
        assert!(alone[0].ways.contains(&letters("hitori")));
        let eternal = pieces(&reader, "永遠").unwrap();
        assert!(eternal[0].ways.contains(&letters("とわ")));
        assert!(eternal[0].ways.contains(&letters("towa")));
        let mixed = pieces(&reader, "君の world BPM").unwrap();
        assert!(mixed.iter().any(|p| p.ways.contains(&letters("warudo"))));
        assert!(
            mixed
                .iter()
                .any(|p| p.ways.contains(&letters("びーぴーえむ")))
        );
    }

    #[test]
    fn stage1_records_uninflated_raw_end_and_non_primary_reading_hint() {
        let reader = Reader::new().unwrap();
        let lines = lines(&["永遠"]);
        // Sing the secondary poetic reading "とわ" instead of dictionary "えいえん".
        let scores = sung(&[(50, "とわ")]);
        let timed = lay(&reader, &scores, &lines, None).unwrap();
        assert!(timed.lines[0].heard);
        assert!(timed.lines[0].raw_end > timed.lines[0].start);
        assert!(timed.lines[0].raw_end <= timed.lines[0].end);
        assert_eq!(
            timed.lines[0].reading_hints,
            vec![tifa_reading::Override {
                at: 0,
                length: 2,
                kana: "とわ".into(),
            }]
        );
    }

    #[test]
    fn words_are_found_where_they_are_sung() {
        let reader = Reader::new().unwrap();
        let lines = lines(&["君の夢", "♪", "そら"]);
        for spelled in ["きみのゆめ", "kiminoyume"] {
            let scores = sung(&[(50, spelled), (200, "そら")]);
            let timed = lay(&reader, &scores, &lines, None).unwrap();
            assert_eq!(timed.lines[0].start, 1_000 - LATE_MS as u32);
            // three words, and each is held until the next
            assert_eq!(timed.lines[0].words.len(), 3);
            assert_eq!(timed.lines[0].words[0].end, timed.lines[0].words[1].start);
            assert_eq!(timed.lines[2].start, 4_000 - LATE_MS as u32);
            assert!(
                timed.lines[1].start >= timed.lines[0].end
                    && timed.lines[1].end <= timed.lines[2].start
            );
            assert!(timed.confidence > 0.9);
            assert!(!timed.anchored);
        }
    }

    #[test]
    fn lyrics_that_are_all_late_are_moved_together() {
        let reader = Reader::new().unwrap();
        let lines = lines(&["そら", "うみ", "ほし"]);
        let scores = sung(&[(100, "そら"), (250, "うみ"), (400, "ほし")]);
        let free = lay(&reader, &scores, &lines, None).unwrap();
        let known: Vec<u32> = free.lines.iter().map(|line| line.start - 640).collect();
        let timed = lay(&reader, &scores, &lines, Some(&known)).unwrap();
        assert_eq!(timed.offset, Some(640));
        assert!(timed.anchored);
        assert_eq!(timed.lines, free.lines);
        // times that have nothing to do with the song are not kept to
        let wild = lay(&reader, &scores, &lines, Some(&[0, 60_000, 200_000])).unwrap();
        assert!(wild.agreement < 0.5);
    }

    #[test]
    fn a_line_that_was_not_made_out_stays_where_it_was() {
        let reader = Reader::new().unwrap();
        let lines = lines(&["そらのうた", "まぼろし", "ほしのうた", "うみのうた"]);
        // the second is not in the song, where something else is sung
        let scores = sung(&[
            (100, "そらのうた"),
            (250, "xq"),
            (400, "ほしのうた"),
            (550, "うみのうた"),
        ]);
        let at = |frame: u32| frame * 20 - LATE_MS as u32 - 300;
        let known = [at(100), at(250), at(400), at(550)];
        let timed = lay(&reader, &scores, &lines, Some(&known)).unwrap();
        assert_eq!(timed.offset, Some(300));
        assert!(timed.lines[1].start.abs_diff(known[1] + 300) <= NEARBY_MS as u32);
        for index in [0, 2, 3] {
            assert!(timed.lines[index].heard);
            assert_eq!(timed.lines[index].start, known[index] + 300);
        }
    }

    #[test]
    fn moderate_confidence_large_shift_is_not_pinned_back_to_known() {
        let reader = Reader::new().unwrap();
        let lines = lines(&["そらのうた", "うみのうた", "ほしのうた", "かぜのうた"]);
        // Line 2 is genuinely sung 900 ms (45 frames) later than `known` says,
        // with moderate w2v-BERT confidence (~0.65, below 0.85 CLEAR).
        let parts: &[(usize, &str, f32)] = &[
            (100, "そらのうた", 0.0),
            (250, "うみのうた", 0.0),
            (445, "ほしのうた", -0.43), // exp(-0.43) ~= 0.65 vs rival
            (600, "かぜのうた", 0.0),
        ];
        let mut total_frames = 700;
        for &(at, text, _) in parts {
            total_frames = total_frames.max(at + letters(text).len() * 8 + 50);
        }
        let mut scores = Scores::new(total_frames);
        let mut labels = vec![(0u16, 0.0f32); total_frames];
        for &(at, text, gap) in parts {
            let mut cursor = at;
            for letter in letters(text) {
                labels[cursor..cursor + 4].fill((letter, gap));
                cursor += 8;
            }
        }
        for &(letter, gap) in &labels {
            let mut frame = vec![-12.0f32; LETTERS];
            if letter == 0 {
                frame[0] = 0.0;
            } else if gap < 0.0 {
                // Rival letter slightly ahead -> confidence ~= exp(gap) ~= 0.65
                let rival: usize = if letter == 10 { 11 } else { 10 };
                frame[rival] = 0.0;
                frame[usize::from(letter)] = gap;
            } else {
                frame[usize::from(letter)] = 0.0;
            }
            scores.add(&frame, &[if letter == 0 { -9.0 } else { 9.0 }]);
        }
        let scores = scores.finish().unwrap();
        let at = |frame: u32| frame * 20 - LATE_MS as u32;
        // Line 2 is hinted at frame 400 (900 ms too early!)
        let known = [at(100), at(250), at(400), at(600)];
        let timed = lay(&reader, &scores, &lines, Some(&known)).unwrap();
        assert!(timed.anchored);
        assert!(timed.lines[2].heard);
        assert!((0.58..0.75).contains(&timed.lines[2].confidence));
        assert_eq!(timed.lines[2].start, at(445));
    }

    #[test]
    fn drifting_short_clips_are_not_poisoned_by_scalar_anchoring() {
        let reader = Reader::new().unwrap();
        // 1. 2-line drifting clip (0 -> +2000 ms): single line cannot self-agree to >= 0.30.
        let two = lines(&["そらのうた", "うみのうた"]);
        let scores2 = sung(&[(100, "そらのうた"), (300, "うみのうた")]);
        let free2 = lay(&reader, &scores2, &two, None).unwrap();
        let drift2 = [free2.lines[0].start, free2.lines[1].start + 2_000];
        let timed2 = lay(&reader, &scores2, &two, Some(&drift2)).unwrap();
        assert!(!timed2.anchored);
        assert!(timed2.agreement < AGREED);
        assert_eq!(timed2.lines, free2.lines);
        // Constant 2-line shift still anchors cleanly.
        let shift2 = [free2.lines[0].start + 2_000, free2.lines[1].start + 2_000];
        let anchored2 = lay(&reader, &scores2, &two, Some(&shift2)).unwrap();
        assert!(anchored2.anchored);
        assert_eq!(anchored2.offset, Some(-2_000));

        // 2. 4-line linear drift (0 -> +2000 ms): neither self-agreement nor accidental
        //    2-line coincidence hard-pins the drifting lines onto one constant offset.
        let four = lines(&["そらのうた", "うみのうた", "ほしのうた", "かぜのうた"]);
        let scores4 = sung(&[
            (100, "そらのうた"),
            (250, "うみのうた"),
            (400, "ほしのうた"),
            (550, "かぜのうた"),
        ]);
        let free4 = lay(&reader, &scores4, &four, None).unwrap();
        let drift4 = [
            free4.lines[0].start,
            free4.lines[1].start + 667,
            free4.lines[2].start + 1_333,
            free4.lines[3].start + 2_000,
        ];
        let timed4 = lay(&reader, &scores4, &four, Some(&drift4)).unwrap();
        assert!(!timed4.anchored);
        assert_eq!(timed4.lines, free4.lines);

        // 3. Monotonic drift detector catches a 4-line clip where two lines coincide
        //    while skipping a genuine constant-offset clip with one outlier line.
        let synth = |deltas: &[f32]| -> (Vec<Found>, Vec<u32>) {
            let known: Vec<u32> = (0..deltas.len())
                .map(|i| 1_000 + i as u32 * 2_500)
                .collect();
            let found = known
                .iter()
                .zip(deltas)
                .map(|(&k, &d)| Found {
                    pieces: vec![Some((
                        (k as f32 + d).max(0.0),
                        (k as f32 + d + 500.0).max(500.0),
                    ))],
                    confidence: 0.75,
                    reading_hints: Vec::new(),
                })
                .collect();
            (found, known)
        };
        let (u5_found, u5_known) = synth(&[410.0, -585.0, -1_969.0, -1_979.0]);
        let (u5_by, u5_agr) = offset(&u5_found, &u5_known);
        assert!(u5_agr >= AGREED);
        assert!(is_monotonic_drift(&u5_found, &u5_known, u5_by));

        let (const_found, const_known) = synth(&[0.0, 0.0, 0.0, 900.0]);
        let (const_by, const_agr) = offset(&const_found, &const_known);
        assert!(const_agr >= AGREED);
        assert!(!is_monotonic_drift(&const_found, &const_known, const_by));
    }
}
