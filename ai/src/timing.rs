// SPDX-License-Identifier: GPL-3.0-or-later

//! When each word of a song's lyrics is sung, worked out from the song.
//!
//! Lyrics without times are laid along the song from end to end. Those that
//! have them are put right line by line, from what was heard of each, without
//! taking the times they had as the truth; see `gate` for when and how far.
//! Whatever was not made out stays where the lyrics had it.

use serde::Serialize;

use crate::{
    gate::{self, Path},
    kana::{self, is_kana, is_kanji},
    lattice::{self, Anchor, Lattice, Spans, Unaligned},
    reading::Reader,
    scores::{LETTERS, Scores, UNKNOWN, letters},
    sound, speech,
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
/// must be heard as clearly as this to be believed wherever it was heard
pub(crate) const CLEAR: f32 = gate::CLEAR;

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
}

/// the ways some kana may be heard: as they are, as hiragana, and in romaji
fn kana_ways(text: &str) -> Vec<Vec<u16>> {
    let spelled: Vec<_> = kana::morae(text)
        .into_iter()
        .filter(|mora| mora.kana != "ー")
        .collect();
    let romaji = kana::romaji(&spelled).replace('\'', "");
    vec![
        letters(text),
        letters(&kana::to_hiragana(text)),
        letters(&romaji),
    ]
}

/// a line in the pieces it can be timed by: kanji by what is read over them,
/// kana by the mora, Hangul by the syllable, and anything else by the word
fn pieces(reader: &Reader, line: &str) -> Result<Vec<Piece>, String> {
    let ruby = reader.ruby(line)?;
    let japanese = line.chars().any(is_kana);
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
        let (end, ways) = if let Some(over) = ruby.iter().find(|over| over.at == places[at]) {
            let end = (at..chars.len())
                .find(|&end| places[end] >= over.at + over.length)
                .unwrap_or(chars.len());
            let written = part(end);
            let mut ways = kana_ways(&over.kana);
            // the kanji themselves, as far as the model knows them
            ways.push(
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
            );
            (end, ways)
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
            (end, kana_ways(&part(end)))
        } else if is_kanji(c) {
            let known = letters(&c.to_string());
            (
                at + 1,
                vec![if known.is_empty() {
                    vec![UNKNOWN]
                } else {
                    known
                }],
            )
        } else if hangul(c) {
            (at + 1, vec![letters(&part(at + 1))])
        } else if c.is_alphanumeric() {
            let mut end = at + 1;
            while end < chars.len()
                && (chars[end].is_alphanumeric()
                    || matches!(chars[end], '\'' | '’' | '\u{300}'..='\u{36f}'))
                && !is_kana(chars[end])
                && !is_kanji(chars[end])
                && !hangul(chars[end])
            {
                end += 1;
            }
            let written = part(end);
            let mut ways = vec![letters(&written)];
            if japanese && written.bytes().all(|b| b.is_ascii_digit()) {
                ways.extend(kana_ways(&kana::number(&written)));
            }
            (end, ways)
        } else {
            (at + 1, Vec::new())
        };
        let mut ways: Vec<Vec<u16>> = ways.into_iter().filter(|way| !way.is_empty()).collect();
        let mut seen = Vec::new();
        ways.retain(|way| {
            let new = !seen.contains(way);
            seen.push(way.clone());
            new
        });
        found.push(Piece {
            at: places[at],
            length: places[end] - places[at],
            ways,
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
    /// whether it was made out, or only left where the lyrics had it
    pub heard: bool,
    pub words: Vec<TimedWord>,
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
    /// whether the lyrics' own times were put right, rather than left alone
    pub anchored: bool,
    /// how they were put right
    #[serde(skip_serializing_if = "Option::is_none")]
    pub path: Option<Path>,
    /// why they could not be
    #[serde(skip_serializing_if = "Option::is_none")]
    pub refused: Option<gate::Refusal>,
}

/// what a line was found to be
#[derive(Clone)]
struct Found {
    /// its pieces' first and last moments, in milliseconds, for those heard
    pieces: Vec<Option<(f32, f32)>>,
    confidence: f32,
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

    fn find(&self, scores: &Scores, spans: &Spans) -> Vec<Found> {
        let ms = |frame: usize| (frame as f32 * FRAME_MS - latency(scores)).max(0.0);
        self.places
            .iter()
            .map(|pieces| {
                let mut sure = Vec::new();
                let pieces = pieces
                    .iter()
                    .map(|ways| {
                        let mut whole: Option<(usize, usize)> = None;
                        for at in ways.iter().cloned().flatten() {
                            let Some(span) = spans[at] else {
                                continue;
                            };
                            let letter = self.lattice.letter(at);
                            if letter != UNKNOWN {
                                sure.push(lattice::confidence(scores, letter, span));
                            }
                            whole =
                                Some(whole.map_or(span, |whole| {
                                    (whole.0.min(span.0), whole.1.max(span.1))
                                }));
                        }
                        whole.map(|(start, end)| (ms(start), ms(end)))
                    })
                    .collect();
                Found {
                    pieces,
                    confidence: sure.iter().sum::<f32>() / sure.len().max(1) as f32,
                }
            })
            .collect()
    }
}

/// how far most lines were heard from their times, going by those heard best;
/// and how much of what was heard says so
fn offset(found: &[Found], known: &[u32]) -> (f32, f32) {
    let apart: Vec<(f32, f32)> = found
        .iter()
        .zip(known)
        .filter_map(|(line, &known)| Some((line.start()? - known as f32, line.confidence + 1e-6)))
        .collect();
    gate::agreement(&apart)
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
            Some(voice) => speech::pieces(reader, voice, line),
            None => pieces(reader, line),
        })
        .collect::<Result<_, _>>()?;
    let laid = Laid::new(&lines);
    if laid.lattice.len() == 0 {
        return Err("no-words".into());
    }
    let align = |anchors: Option<&[Anchor]>| {
        lattice::align(scores, &laid.lattice, anchors)
            .map(|spans| laid.find(scores, &spans))
            .map_err(|error| match error {
                Unaligned::TooShort => "too-many-words".to_owned(),
                Unaligned::TooLong => "too-long".to_owned(),
            })
    };
    let mut found = align(None)?;
    let length = scores.frames() as f32 * FRAME_MS;

    // when each line starts; those not heard start when the lyrics have it
    let mut starts: Vec<Option<f32>> = found.iter().map(Found::start).collect();
    let mut heard: Vec<bool> = starts.iter().map(Option::is_some).collect();
    let (mut moved, mut agreement, mut path, mut refused) = (None, 0.0, None, None);
    if let Some(known) = known.filter(|known| known.len() == lines.len()) {
        let (by, agreed) = offset(&found, known);
        agreement = agreed;
        // The lyrics' times are a guess too. Most lines agreeing on how far
        // the song is from them is one way to put them right; lines agreeing
        // with those around them, as when they drift, is another; and a song
        // heard clearly from end to end can be timed without them.
        let mut settled: Option<(Vec<Found>, gate::Placed, f32, Path)> = None;
        if agreed >= gate::GLOBAL {
            let expected: Vec<f32> = known.iter().map(|&at| at as f32 + by).collect();
            let anchor = |at: f32| Anchor {
                at: (at + latency(scores)) / FRAME_MS,
                slack: SLACK_MS / FRAME_MS,
                cost: COST_PER_MS * FRAME_MS,
                most: MOST_COST,
            };
            let mut anchors: Vec<Anchor> = expected.iter().map(|&at| anchor(at)).collect();
            let believed = |line: &Found, expected: f32| {
                gate::believed(line.start(), line.confidence, expected)
            };
            let first = align(Some(&anchors))?;
            let sure: Vec<bool> = first
                .iter()
                .zip(&expected)
                .map(|(line, &expected)| believed(line, expected))
                .collect();
            // again with those not believed held where they were, so that
            // the rest aren't pushed about by them
            let anchored = if sure.iter().all(|&sure| sure) {
                first
            } else {
                for (anchor, _) in anchors.iter_mut().zip(&sure).filter(|(_, sure)| !**sure) {
                    anchor.cost *= 5.0;
                    anchor.most = 1_000.0;
                }
                align(Some(&anchors))?
            };
            let at: Vec<Option<f32>> = anchored.iter().map(Found::start).collect();
            let clear: Vec<f32> = anchored.iter().map(|line| line.confidence).collect();
            match gate::place(&at, &clear, &expected, length) {
                Ok(placed) => settled = Some((anchored, placed, by, Path::Global)),
                Err(why) => refused = Some(why),
            }
        }
        let at = starts.clone();
        let clear: Vec<f32> = found.iter().map(|line| line.confidence).collect();
        if settled.is_none() {
            let local = gate::local(&at, &clear, known)
                .and_then(|expected| gate::place(&at, &clear, &expected, length));
            match local {
                Ok(placed) => {
                    let by = gate::median(
                        placed
                            .starts
                            .iter()
                            .zip(known)
                            .map(|(at, &known)| at - known as f32)
                            .collect(),
                    );
                    settled = Some((found.clone(), placed, by, Path::Local));
                }
                Err(why) => refused = refused.or(Some(why)),
            }
        }
        if settled.is_none() && agreed < gate::UNRELATED {
            match gate::resync(&at, &clear, length) {
                Ok(placed) => {
                    let by = gate::median(
                        placed
                            .starts
                            .iter()
                            .zip(known)
                            .map(|(at, &known)| at - known as f32)
                            .collect(),
                    );
                    settled = Some((found.clone(), placed, by, Path::Resync));
                }
                Err(why) => refused = refused.or(Some(why)),
            }
        }
        if let Some((laid, placed, by, how)) = settled {
            found = laid;
            for (index, line) in found.iter_mut().enumerate() {
                heard[index] = placed.heard[index];
                starts[index] = Some(placed.starts[index]);
                // a line made out close to where it was expected stays there,
                // and its words go with it
                if heard[index]
                    && !placed.moved[index]
                    && let Some(from) = line.start()
                {
                    let by = placed.starts[index] - from;
                    for (start, end) in line.pieces.iter_mut().flatten() {
                        *start = (*start + by).max(0.0);
                        *end = (*end + by).max(*start);
                    }
                }
            }
            (moved, path, refused) = (Some(by), Some(how), None);
        }
    }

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
        timed.push(TimedLine {
            start,
            end: words.last().map_or(start, |word| word.end),
            confidence: found.confidence,
            heard: heard[index],
            words,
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
        path,
        refused,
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
        assert!(found[0].ways.contains(&letters("か")) || found[0].ways.contains(&letters("かー")));
        assert!(
            found
                .iter()
                .any(|piece| piece.ways.contains(&letters("じゅう")))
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
        assert!(timed.lines[1].start.abs_diff(known[1] + 300) <= gate::NEARBY_MS as u32);
        for index in [0, 2, 3] {
            assert!(timed.lines[index].heard);
            assert_eq!(timed.lines[index].start, known[index] + 300);
        }
    }
}
