// SPDX-License-Identifier: GPL-3.0-or-later

//! Optional, local CPU-only ONNX models. The phoneme/Latin mappings and
//! windowing come from Swiftify b3b0c7d. Reuse the current alignment and
//! correction policy rather than bringing back a second Viterbi decoder.

use std::{path::Path, sync::Arc};

use rten::{RunOptions, ThreadPool};
use rten_tensor::NdTensor;
use rten_tensor::prelude::*;
use unicode_normalization::UnicodeNormalization;

use crate::{
    kana,
    reading::Reader,
    scores::Scores,
    sound::RATE,
    timing::{LONGEST, Piece},
};

const STRIDE: usize = 320;
const FIELD: usize = 400;
/// heard this much at a time, with this much more at either side
const WINDOW: usize = 12 * RATE;
const CONTEXT: usize = RATE;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Voice {
    /// Japanese HuBERT, over Japanese phonemes
    Hubert,
    /// Meta's MMS, over romanized text
    Mms,
}

const HUBERT: &str = "PAD UNK SOS EOS a i u e o I U k g s z t d n h b p m y r w f j v N cl sh ch ts ky gy hy by py my ny ry fy ty dy kw gw pau sil";
const MMS: &str = "PAD UNK SOS EOS a i e n o u t s r m k l d g h y b p w c v j z f ' q x";

impl Voice {
    pub fn labels(self) -> usize {
        match self {
            Self::Hubert => 48,
            Self::Mms => 31,
        }
    }

    fn label(self, sound: &str) -> Option<u16> {
        let sounds = match self {
            Self::Hubert => HUBERT,
            Self::Mms => MMS,
        };
        sounds
            .split(' ')
            .position(|known| known == sound)
            .filter(|&label| label >= 4)
            .map(|label| label as u16)
    }

    /// the labels of one mora; `next` is the mora after it
    fn mora(self, mora: &kana::Mora, next: Option<&kana::Mora>) -> Vec<u16> {
        match self {
            Self::Hubert => [mora.onset, mora.vowel]
                .iter()
                .filter_map(|sound| self.label(sound))
                .collect(),
            Self::Mms => {
                let spelled = if mora.is_geminate() {
                    match next.and_then(|next| next.onset.chars().next()) {
                        Some('c') => "t".to_owned(),
                        Some(first) => first.to_string(),
                        None => String::new(),
                    }
                } else if mora.is_nasal() {
                    "n".to_owned()
                } else {
                    format!("{}{}", mora.onset, mora.vowel)
                };
                self.letter_ways(&spelled)
                    .into_iter()
                    .next()
                    .unwrap_or_default()
            }
        }
    }

    /// the labels of one mora, with singing-aware alternates (e.g. devoiced I/U)
    fn mora_ways(self, mora: &kana::Mora, next: Option<&kana::Mora>) -> Vec<Vec<u16>> {
        let primary = self.mora(mora, next);
        let mut ways = Vec::new();
        push_unique(&mut ways, primary);
        if self == Self::Hubert
            && matches!(
                mora.onset,
                "k" | "s"
                    | "sh"
                    | "t"
                    | "ch"
                    | "ts"
                    | "h"
                    | "f"
                    | "p"
                    | "ky"
                    | "hy"
                    | "py"
                    | "fy"
                    | "ty"
                    | "kw"
            )
            && matches!(mora.vowel, "i" | "u")
        {
            let devoiced = if mora.vowel == "i" { "I" } else { "U" };
            let alt: Vec<u16> = [mora.onset, devoiced]
                .iter()
                .filter_map(|sound| self.label(sound))
                .collect();
            push_unique(&mut ways, alt);
        }
        ways
    }

    /// the labels of a word in Latin letters, with alternate English-to-Japanese paths
    fn letter_ways(self, word: &str) -> Vec<Vec<u16>> {
        let plain: String = word
            .nfkd()
            .filter(|c| c.is_ascii_alphabetic() || matches!(c, '\'' | '’'))
            .collect();
        let plain = plain.to_ascii_lowercase().replace('’', "'");
        let mut ways = Vec::new();
        match self {
            Self::Mms => {
                let labels: Vec<u16> = plain
                    .chars()
                    .filter_map(|c| self.label(c.encode_utf8(&mut [0; 4])))
                    .collect();
                push_unique(&mut ways, labels);
            }
            Self::Hubert => {
                let dict = crate::english::hubert_ways(&plain);
                let paths = if dict.is_empty() {
                    english_ways(&plain)
                } else {
                    dict
                };
                for sounds in paths {
                    let labels: Vec<u16> = sounds
                        .iter()
                        .filter_map(|sound| self.label(sound))
                        .collect();
                    push_unique(&mut ways, labels);
                }
            }
        }
        ways
    }
}

fn push_unique(ways: &mut Vec<Vec<u16>>, way: Vec<u16>) {
    if !way.is_empty() && !ways.contains(&way) {
        ways.push(way);
    }
}

fn is_small_vowel(kana: &str) -> bool {
    matches!(
        kana,
        "ぁ" | "ぃ" | "ぅ" | "ぇ" | "ぉ" | "ァ" | "ィ" | "ゥ" | "ェ" | "ォ"
    )
}

fn is_ignored_line_char(c: char) -> bool {
    matches!(
        c,
        'ー' | 'ｰ' | '〆' | '〇' | 'ﾞ' | 'ﾟ' | '〳' | '〴' | '〵' | 'ʼ' | 'ː' | '\u{0370}'
            ..='\u{03FF}'
    )
}

fn encode_sound(
    voice: Voice,
    sound: &str,
    after: Option<&kana::Mora>,
    collapse_long: bool,
    collapse_singing: bool,
) -> Vec<u16> {
    let said = kana::morae(sound);
    let mut out = Vec::new();
    let mut prev_vowel = "";
    for (index, mora) in said.iter().enumerate() {
        if collapse_long && mora.kana == "ー" && !out.is_empty() {
            continue;
        }
        if collapse_singing && voice == Voice::Hubert {
            if mora.is_geminate() && !out.is_empty() {
                continue;
            }
            if mora.onset.is_empty()
                && ((mora.vowel == "u" && prev_vowel == "o")
                    || (mora.vowel == "i" && prev_vowel == "e")
                    || (is_small_vowel(&mora.kana) && mora.vowel == prev_vowel))
                && !out.is_empty()
            {
                continue;
            }
        }
        out.extend(voice.mora(mora, said.get(index + 1).or(after)));
        if !mora.is_geminate() && !mora.is_nasal() {
            prev_vowel = mora.vowel;
        }
    }
    out
}

/// common Japanese-sung English words and letter rules for HuBERT lattice matching
fn english_ways(word: &str) -> Vec<Vec<&'static str>> {
    let stripped: String = word.chars().filter(|c| *c != '\'').collect();
    let presets: Option<&[&[&'static str]]> = match stripped.as_str() {
        "the" => Some(&[&["z", "a"], &["d", "a"], &["z", "i"]]),
        "you" => Some(&[&["y", "u"]]),
        "your" | "youre" => Some(&[&["y", "u", "a"], &["y", "o", "a"]]),
        "love" => Some(&[&["r", "a", "v"], &["r", "a", "b", "u"]]),
        "world" => Some(&[&["w", "a", "r", "d"], &["w", "a", "r", "u", "d", "o"]]),
        "one" => Some(&[&["w", "a", "N"]]),
        "two" => Some(&[&["t", "u"]]),
        "are" => Some(&[&["a"]]),
        "all" => Some(&[&["o", "r"], &["o", "r", "u"]]),
        "my" => Some(&[&["m", "a", "i"]]),
        "by" => Some(&[&["b", "a", "i"]]),
        "why" => Some(&[&["w", "a", "i"]]),
        "cry" => Some(&[&["k", "u", "r", "a", "i"], &["k", "r", "a", "i"]]),
        "fly" => Some(&[&["f", "u", "r", "a", "i"], &["f", "r", "a", "i"]]),
        "sky" => Some(&[&["s", "u", "k", "a", "i"], &["s", "k", "a", "i"]]),
        "eyes" => Some(&[&["a", "i", "z"]]),
        "heart" => Some(&[&["h", "a", "t"], &["h", "a", "t", "o"]]),
        "time" => Some(&[&["t", "a", "i", "m"], &["t", "a", "i", "m", "u"]]),
        "life" => Some(&[&["r", "a", "i", "f"], &["r", "a", "i", "f", "u"]]),
        _ => None,
    };
    if let Some(options) = presets {
        return options.iter().map(|opt| opt.to_vec()).collect();
    }
    let primary = english(&stripped);
    let mut ways = vec![primary.clone()];
    if stripped.contains("th") {
        let alt: Vec<&'static str> = primary
            .iter()
            .map(|&s| if s == "z" { "s" } else { s })
            .collect();
        if alt != primary {
            ways.push(alt);
        }
    }
    ways
}

/// roughly the Japanese sounds nearest an English word, letter by letter:
/// enough to place it among words that are known better
fn english(word: &str) -> Vec<&'static str> {
    let letters: Vec<char> = word.chars().filter(|c| *c != '\'').collect();
    let mut sounds = Vec::new();
    let mut at = 0;
    while at < letters.len() {
        let pair = letters.get(at + 1).copied();
        let rest = &letters[at..];
        let (taken, said): (usize, &[&'static str]) = match (letters[at], pair) {
            _ if rest.starts_with(&['t', 'i', 'o', 'n']) => (4, &["sh", "o", "N"]),
            _ if rest.starts_with(&['i', 'g', 'h']) => (3, &["a", "i"]),
            ('k', Some('n')) if at == 0 => (2, &["n"]),
            ('w', Some('r')) if at == 0 => (2, &["r"]),
            ('q', Some('u')) => (2, &["k", "w"]),
            ('s', Some('h')) => (2, &["sh"]),
            ('c', Some('h')) => (2, &["ch"]),
            ('t', Some('h')) => (2, &["z"]),
            ('p', Some('h')) => (2, &["f"]),
            ('c', Some('k')) => (2, &["k"]),
            ('w', Some('h')) => (2, &["w"]),
            ('n', Some('g')) => (2, &["N"]),
            ('g', Some('h')) => (2, &[]),
            ('e', Some('e' | 'a')) => (2, &["i"]),
            ('o', Some('o')) => (2, &["u"]),
            ('o', Some('u' | 'w')) => (2, &["a", "u"]),
            ('a', Some('i' | 'y')) => (2, &["e", "i"]),
            ('l', Some('l')) => (2, &["r"]),
            // a last e is seldom said
            ('e', None) if letters.len() > 2 => (1, &[]),
            ('i', Some(_)) if at + 3 == letters.len() && letters[at + 2] == 'e' => (1, &["a", "i"]),
            ('y', None) if letters.len() <= 3 => (1, &["a", "i"]),
            ('y', None) => (1, &["i"]),
            ('a', _) => (1, &["a"]),
            ('b', _) => (1, &["b"]),
            ('c', Some('e' | 'i' | 'y')) => (1, &["s"]),
            ('c' | 'k' | 'q', _) => (1, &["k"]),
            ('d', _) => (1, &["d"]),
            ('e', _) => (1, &["e"]),
            ('f', _) => (1, &["f"]),
            ('g', _) => (1, &["g"]),
            ('h', _) => (1, &["h"]),
            ('i', _) => (1, &["i"]),
            ('j', _) => (1, &["j"]),
            ('l' | 'r', _) => (1, &["r"]),
            ('m', _) => (1, &["m"]),
            ('n', _) => (1, &["n"]),
            ('o', _) => (1, &["o"]),
            ('p', _) => (1, &["p"]),
            ('s', _) => (1, &["s"]),
            ('t', _) => (1, &["t"]),
            ('u', _) => (1, &["a"]),
            ('v', _) => (1, &["v"]),
            ('w', _) => (1, &["w"]),
            ('x', _) => (1, &["k", "s"]),
            ('y', _) => (1, &["y"]),
            ('z', _) => (1, &["z"]),
            _ => (1, &[]),
        };
        sounds.extend_from_slice(said);
        at += taken;
    }
    sounds
}

/// a line in the pieces it can be timed by: words, and a word in kana by its morae
pub fn pieces(reader: &Reader, voice: Voice, line: &str) -> Result<Vec<Piece>, String> {
    let mut words: Vec<crate::reading::Word> = Vec::new();
    for word in reader.words(line)? {
        if let Some(prev) = words.last_mut()
            && prev.end == word.start
            && &line[word.start..word.end] == "人"
            && let Some(counter) = kana::isolated_people(line, prev.start, word.end)
        {
            prev.end = word.end;
            prev.reading = std::mem::replace(&mut prev.sound, counter.into());
            prev.reading.push_str(&word.sound);
        } else {
            words.push(word);
        }
    }
    let utf16 = |from: usize, to: usize| line[from..to].encode_utf16().count();
    let sounds: Vec<Vec<kana::Mora>> = words.iter().map(|word| kana::morae(&word.sound)).collect();
    let mut found: Vec<Piece> = Vec::new();
    for (index, word) in words.iter().enumerate() {
        let text = &line[word.start..word.end];
        let at = utf16(0, word.start);
        if text == "ー"
            && let Some(prev) = found.last_mut()
            && prev.at + prev.length == at
        {
            prev.length += utf16(word.start, word.end);
            if let Some(base) = prev.ways.first().cloned()
                && let Some(&last) = base.last()
                && ["a", "i", "u", "e", "o"]
                    .iter()
                    .filter_map(|v| voice.label(v))
                    .any(|label| label == last)
            {
                let mut repeated = base;
                repeated.push(last);
                push_unique(&mut prev.ways, repeated);
            }
            continue;
        }
        let said = &sounds[index];
        // っ at the end of 歌っ is said as the て after it
        let after = words
            .get(index + 1)
            .filter(|next| next.start == word.end)
            .and_then(|_| sounds[index + 1].first());
        if said.is_empty() {
            found.push(Piece::simple(
                at,
                utf16(word.start, word.end),
                voice.letter_ways(text),
            ));
            continue;
        }
        let written: usize = said.iter().map(|mora| mora.kana.chars().count()).sum();
        if text.chars().all(kana::is_kana) && written == text.chars().count() {
            let mut at = at;
            let mut mora = 0;
            while mora < said.len() {
                let part = &said[mora];
                let length = part.kana.encode_utf16().count();
                let next_mora = said.get(mora + 1).or(after);
                if part.kana == "ー"
                    && let Some(prev) = found.last_mut()
                    && prev.at + prev.length == at
                {
                    // Merge a prolonged vowel into the preceding mora so CTC does
                    // not force an artificial blank frame mid-note, while keeping
                    // the re-articulated vowel as an alternate lattice path.
                    prev.length += length;
                    let extra = voice.mora(part, next_mora);
                    if !extra.is_empty()
                        && let Some(base) = prev.ways.first().cloned()
                    {
                        let mut repeated = base;
                        repeated.extend(extra);
                        push_unique(&mut prev.ways, repeated);
                    }
                    at += length;
                    mora += 1;
                } else if voice == Voice::Hubert
                    && part.is_geminate()
                    && let Some(following) = said.get(mora + 1)
                {
                    // Optional っ (cl) omission alternate for synthetic vocals that
                    // use crisp silence cuts instead of a glottal stop.
                    let next_len = following.kana.encode_utf16().count();
                    let next_after = said.get(mora + 2).or(after);
                    let mut combined = Vec::new();
                    let cl = voice.mora(part, Some(following));
                    let next_primary = voice.mora(following, next_after);
                    let mut with_cl = cl;
                    with_cl.extend_from_slice(&next_primary);
                    push_unique(&mut combined, with_cl);
                    push_unique(&mut combined, next_primary);
                    found.push(Piece::simple(at, length + next_len, combined));
                    at += length + next_len;
                    mora += 2;
                } else if voice == Voice::Hubert
                    && part.is_geminate()
                    && said.get(mora + 1).is_none()
                    && let Some(prev) = found.last_mut()
                    && prev.at + prev.length == at
                {
                    // Word/line-final っ (e.g. あっ, ねっ): allow optional cl omission.
                    prev.length += length;
                    let cl = voice.mora(part, after);
                    if !cl.is_empty()
                        && let Some(base) = prev.ways.first().cloned()
                    {
                        let mut with_cl = base.clone();
                        with_cl.extend(cl);
                        let mut updated = Vec::new();
                        push_unique(&mut updated, with_cl);
                        push_unique(&mut updated, base);
                        for alt in prev.ways.drain(..) {
                            push_unique(&mut updated, alt);
                        }
                        prev.ways = updated;
                    }
                    at += length;
                    mora += 1;
                } else if voice == Voice::Hubert
                    && part.onset.is_empty()
                    && (matches!(part.vowel, "u" | "i") || is_small_vowel(&part.kana))
                    && let Some(prev) = found.last_mut()
                    && prev.at + prev.length == at
                    && prev.ways.first().is_some_and(|base| {
                        let target = if is_small_vowel(&part.kana) {
                            part.vowel
                        } else if part.vowel == "u" {
                            "o"
                        } else {
                            "e"
                        };
                        voice
                            .label(target)
                            .is_some_and(|lbl| base.last() == Some(&lbl))
                    })
                {
                    // Sustained おう -> お / えい -> え and small-vowel draws (ねぇ, はぁ, なぁ).
                    prev.length += length;
                    let extra = voice.mora(part, next_mora);
                    if let Some(base) = prev.ways.first().cloned() {
                        let mut explicit = base.clone();
                        explicit.extend(extra);
                        let mut updated = Vec::new();
                        push_unique(&mut updated, explicit);
                        push_unique(&mut updated, base);
                        for alt in prev.ways.drain(..) {
                            push_unique(&mut updated, alt);
                        }
                        prev.ways = updated;
                    }
                    at += length;
                    mora += 1;
                } else {
                    found.push(Piece::simple(at, length, voice.mora_ways(part, next_mora)));
                    at += length;
                    mora += 1;
                }
            }
        } else {
            let mut ways = Vec::new();
            let mut way_kana: Vec<Option<String>> = Vec::new();
            let mut add = |way: Vec<u16>, kana_label: Option<&str>| -> bool {
                if !way.is_empty() && !ways.contains(&way) {
                    ways.push(way);
                    way_kana.push(kana_label.map(str::to_owned));
                    true
                } else {
                    false
                }
            };
            add(
                encode_sound(voice, &word.sound, after, true, false),
                Some(&word.sound),
            );
            if voice == Voice::Hubert {
                add(
                    encode_sound(voice, &word.sound, after, true, true),
                    Some(&word.sound),
                );
            }
            if word.sound.contains('ー') {
                add(
                    encode_sound(voice, &word.sound, after, false, false),
                    Some(&word.sound),
                );
            }
            if !word.reading.is_empty() && word.reading != word.sound {
                add(
                    encode_sound(voice, &word.reading, after, true, false),
                    Some(&word.reading),
                );
            }
            if text.chars().any(kana::is_kanji) {
                let mut added = 0;
                for alt in crate::english::singing_alternates(text)
                    .iter()
                    .map(|&s| s.to_owned())
                    .chain(reader.other_sounds(text))
                {
                    let encoded = encode_sound(voice, &alt, after, true, false);
                    if add(encoded, Some(&alt)) {
                        added += 1;
                        if added >= 3 {
                            break;
                        }
                    }
                }
            }
            found.push(Piece {
                at,
                length: utf16(word.start, word.end),
                ways,
                way_kana,
            });
        }
    }
    // what makes no sound of its own goes with the piece before
    let mut merged: Vec<Piece> = Vec::new();
    for mut piece in found {
        let mut keep_ways = Vec::with_capacity(piece.ways.len());
        let mut keep_kana = Vec::with_capacity(piece.way_kana.len());
        for (idx, way) in piece.ways.into_iter().enumerate() {
            if !way.is_empty() {
                keep_ways.push(way);
                keep_kana.push(piece.way_kana.get(idx).cloned().flatten());
            }
        }
        piece.ways = keep_ways;
        piece.way_kana = keep_kana;
        match merged.last_mut() {
            Some(last) if piece.ways.is_empty() => last.length = piece.at + piece.length - last.at,
            _ if piece.ways.is_empty() => {}
            _ => merged.push(piece),
        }
    }
    // Do not offer a made-up time for a whole line in an unsupported script,
    // while allowing symbol/prolonged-mark/isolated-Greek lines to stay empty.
    if merged.is_empty()
        && line
            .chars()
            .any(|c| c.is_alphanumeric() && !is_ignored_line_char(c))
    {
        return Err("no-words".into());
    }
    Ok(merged)
}

fn score_capacity(samples: usize, voice: Voice) -> Result<usize, String> {
    if samples > LONGEST {
        return Err("too-long".into());
    }
    let count = (samples / STRIDE)
        .checked_add(1)
        .and_then(|frames| frames.checked_mul(voice.labels()))
        .ok_or_else(|| "too-long".to_owned())?;
    Ok(count)
}

/// what the song holds, frame by frame
pub fn listen(
    cache: &mut crate::speech_cache::Cache,
    model: &Path,
    voice: Voice,
    pcm: &[i16],
    threads: usize,
    mut progress: impl FnMut(f32),
) -> Result<Scores, String> {
    let capacity = score_capacity(pcm.len(), voice)?;
    if pcm.len() < RATE {
        return Err("too-short".into());
    }
    let model = cache.model(model)?;
    let input = model
        .node_id("input_values")
        .map_err(|error| format!("model: {error}"))?;
    let mask = model.node_id("attention_mask").ok();
    let output = model
        .node_id("logits")
        .or_else(|err| model.node_id("log_probs").map_err(|_| err))
        .map_err(|error| format!("model: {error}"))?;
    let pool = Arc::new(ThreadPool::with_num_threads(threads));
    let labels = voice.labels();
    let mut values = Vec::new();
    values
        .try_reserve_exact(capacity)
        .map_err(|_| "too-long".to_owned())?;
    for start in (0..pcm.len()).step_by(WINDOW) {
        let from = start.saturating_sub(CONTEXT);
        let middle = (start + WINDOW).min(pcm.len());
        let to = (middle + CONTEXT).min(pcm.len());
        let mut clip: Vec<_> = pcm[from..to]
            .iter()
            .map(|&s| f32::from(s) / 32_768.0)
            .collect();
        if clip.len() < FIELD {
            break;
        }
        if voice == Voice::Mms {
            let mean = clip.iter().sum::<f32>() / clip.len() as f32;
            let spread =
                clip.iter().map(|value| (value - mean).powi(2)).sum::<f32>() / clip.len() as f32;
            let scale = (spread + 1e-7).sqrt();
            clip.iter_mut()
                .for_each(|value| *value = (*value - mean) / scale);
        }
        let length = clip.len();
        let mut inputs = vec![(input, NdTensor::from_data([1, length], clip).into())];
        if let Some(mask) = mask {
            inputs.push((mask, NdTensor::<i32, 2>::full([1, length], 1).into()));
        }
        let mut options = RunOptions::default();
        options.thread_pool = Some(Arc::clone(&pool));
        let [logits] = model
            .run_n(inputs, [output], Some(options))
            .map_err(|error| format!("model: {error}"))?;
        let logits: NdTensor<f32, 3> = logits
            .try_into()
            .map_err(|_| "model: not the output expected".to_owned())?;
        let frames = (length - FIELD) / STRIDE + 1;
        if logits.shape() != [1, frames, labels] {
            return Err(format!("model: an output of {:?}", logits.shape()));
        }
        let left = (start - from) / STRIDE;
        let right = if middle == pcm.len() {
            frames
        } else {
            (middle - from) / STRIDE
        };
        let owned;
        let data: &[f32] = match logits.data() {
            Some(slice) => slice,
            None => {
                owned = logits.to_vec();
                &owned
            }
        };
        let first = left.min(frames).checked_mul(labels).ok_or("too-long")?;
        let last = right.min(frames).checked_mul(labels).ok_or("too-long")?;
        let slice = data.get(first..last).ok_or("model: incomplete output")?;
        if slice.len() > capacity.saturating_sub(values.len()) {
            return Err("too-long".into());
        }
        values.extend_from_slice(slice);
        progress(middle as f32 / pcm.len() as f32);
    }
    Scores::speech(voice, values)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::timing;

    #[test]
    fn vocabularies_and_corrupt_output() {
        for (voice, alphabet) in [(Voice::Hubert, HUBERT), (Voice::Mms, MMS)] {
            assert_eq!(voice.labels(), alphabet.split_whitespace().count());
            assert!(Scores::speech(voice, Vec::new()).is_err());
            assert!(Scores::speech(voice, vec![0.0; voice.labels() + 1]).is_err());
            for bad in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
                let mut row = vec![0.0; voice.labels()];
                row[0] = bad;
                assert!(Scores::speech(voice, row).is_err());
            }
            let result = listen(
                &mut crate::speech_cache::Cache::default(),
                Path::new("missing"),
                voice,
                &[],
                1,
                |_| {},
            );
            assert_eq!(result.err().as_deref(), Some("too-short"));
        }
    }

    #[test]
    fn labels_stay_with_their_utf16_spans() {
        let reader = Reader::new().unwrap();
        for voice in [Voice::Hubert, Voice::Mms] {
            let found = pieces(&reader, voice, "🎵 君は Love きゃ 2026").unwrap();
            assert_eq!((found[0].at, found[0].length), (3, 1));
            assert_eq!((found[3].at, found[3].length), (11, 2));
            for piece in found {
                assert!(!piece.ways.is_empty());
                for way in &piece.ways {
                    assert!(!way.is_empty());
                    assert!(
                        way.iter()
                            .all(|&n| (4..voice.labels()).contains(&usize::from(n)))
                    );
                }
            }
            assert!(pieces(&reader, voice, "♪").unwrap().is_empty());
            for ignored in ["ーーー", "〆", "〇", "α"] {
                assert!(
                    pieces(&reader, voice, ignored).unwrap().is_empty(),
                    "{ignored}"
                );
            }
            assert!(pieces(&reader, voice, "한글").is_err());
        }
    }

    #[test]
    fn singing_multipath_g2p_adds_homographs_held_vowels_and_devoiced_alternates() {
        let reader = Reader::new().unwrap();
        // Kanji homographs: 空 has そら, から, くう
        let sky = pieces(&reader, Voice::Hubert, "空").unwrap();
        assert!(sky[0].ways.len() >= 2);
        // Isolated counter unites numeric + 人 to ひとり primary + split alternate
        let numeric_alone = pieces(&reader, Voice::Hubert, "1人").unwrap();
        assert_eq!(numeric_alone.len(), 1);
        assert_eq!((numeric_alone[0].at, numeric_alone[0].length), (0, 2));
        assert!(numeric_alone[0].ways.len() >= 2);
        let kanji_alone = pieces(&reader, Voice::Hubert, "一人").unwrap();
        assert_eq!(kanji_alone.len(), 1);
        assert_eq!((kanji_alone[0].at, kanji_alone[0].length), (0, 2));
        // Prolonged vowel ー merges onto preceding kana with continuous primary way
        for (line, expected_len) in [("かー", 1), ("ハート", 2)] {
            let held = pieces(&reader, Voice::Hubert, line).unwrap();
            assert_eq!(held.len(), expected_len);
            assert_eq!((held[0].at, held[0].length), (0, 2));
            assert_eq!(held[0].ways[0].len(), 2); // onset + vowel (no forced CTC blank)
            assert_eq!(held[0].ways[1].len(), 3); // re-articulated vowel alternate
        }
        // Voiceless onset + i/u offers devoiced I/U alternate on HuBERT
        let su = pieces(&reader, Voice::Hubert, "すき").unwrap();
        assert_eq!(su[0].ways.len(), 2);
        assert_eq!(su[1].ways.len(), 2);
        // Sustained おう / えい offers both two-vowel and sustained singing paths
        let sou = pieces(&reader, Voice::Hubert, "そう").unwrap();
        assert_eq!(sou.len(), 1);
        assert_eq!((sou[0].at, sou[0].length), (0, 2));
        assert_eq!(sou[0].ways.len(), 2);
        let tokei = pieces(&reader, Voice::Hubert, "とけい").unwrap();
        assert_eq!(tokei.len(), 2);
        assert_eq!((tokei[1].at, tokei[1].length), (1, 2));
        assert_eq!(tokei[1].ways.len(), 2);
        // Optional っ (cl) omission alternate for crisp synthetic silence cuts
        let zutto = pieces(&reader, Voice::Hubert, "ずっと").unwrap();
        assert_eq!(zutto.len(), 2);
        assert_eq!((zutto[1].at, zutto[1].length), (1, 2));
        assert_eq!(zutto[1].ways.len(), 2);
        // Curated lyric homographs (永遠 -> えいえん / とわ) and CMUDict English paths
        let eternal = pieces(&reader, Voice::Hubert, "永遠").unwrap();
        assert!(eternal[0].ways.len() >= 2);
        let world = pieces(&reader, Voice::Hubert, "world").unwrap();
        assert!(world[0].ways.len() >= 2);
        // Spaceless Japanese people counter (一人で -> ひとり)
        let alone = pieces(&reader, Voice::Hubert, "一人で").unwrap();
        assert_eq!((alone[0].at, alone[0].length), (0, 2));
        assert!(alone[0].ways.len() >= 2);
        // Sustained small-vowel draws (ねぇ, はぁ) and line-final っ (あっ, ねっ)
        for draw in ["ねぇ", "はぁ", "なぁ", "あぁ"] {
            let parts = pieces(&reader, Voice::Hubert, draw).unwrap();
            assert_eq!(parts.len(), 1, "{draw}");
            assert_eq!(parts[0].ways.len(), 2, "{draw}");
        }
        for cutoff in ["あっ", "ねっ"] {
            let parts = pieces(&reader, Voice::Hubert, cutoff).unwrap();
            assert_eq!(parts.len(), 1, "{cutoff}");
            assert_eq!(parts[0].ways.len(), 2, "{cutoff}");
        }
    }

    #[test]
    fn both_speech_models_use_the_same_alignment_and_correction_without_music_latency() {
        let reader = Reader::new().unwrap();
        let lines = ["君の夢", "そら", "うみ", "ほし"].map(String::from);
        for voice in [Voice::Hubert, Voice::Mms] {
            let mut frames: Vec<u16> = vec![0; 50];
            for line in &lines {
                for piece in pieces(&reader, voice, line).unwrap() {
                    for &label in &piece.ways[0] {
                        frames.extend([label; 5]);
                        frames.extend([0; 5]);
                    }
                }
            }
            let width = voice.labels();
            let mut values = vec![-20.0; width * frames.len()];
            for (index, &label) in frames.iter().enumerate() {
                values[index * width + usize::from(label)] = 0.0;
            }
            let scores = Scores::speech(voice, values).unwrap();
            let free = timing::lay(&reader, &scores, &lines, None).unwrap();
            assert_eq!(free.lines[0].start, 1_000);
            assert!(free.confidence > 0.99);
            assert!(
                free.lines
                    .iter()
                    .all(|line| line.heard && !line.words.is_empty())
            );
            let known: Vec<_> = free.lines.iter().map(|line| line.start - 640).collect();
            let anchored = timing::lay(&reader, &scores, &lines, Some(&known)).unwrap();
            assert!(anchored.anchored);
            assert_eq!(anchored.offset, Some(640));
            assert_eq!(anchored.lines, free.lines);
            let other =
                timing::lay(&reader, &scores, &lines, Some(&[0, 30_000, 60_000, 90_000])).unwrap();
            assert!(!other.anchored);
        }
    }

    #[test]
    fn speech_scores_are_idempotent_on_log_probs_and_emit_tifa_metadata() {
        let reader = Reader::new().unwrap();
        let width = Voice::Hubert.labels();
        // Pre-normalized log_probs (as emitted by mikasa0231/phoneme_ctc.onnx)
        // must remain unchanged through Scores::speech() within f32 precision.
        let mut raw = vec![-20.0f32; width * 2];
        raw[0] = 0.0;
        raw[width + 4] = 0.0;
        let first = Scores::speech(Voice::Hubert, raw).unwrap();
        let mut normalized = Vec::with_capacity(width * 2);
        normalized.extend_from_slice(first.frame(0));
        normalized.extend_from_slice(first.frame(1));
        let second = Scores::speech(Voice::Hubert, normalized).unwrap();
        for f in 0..2 {
            for (a, b) in first.frame(f).iter().zip(second.frame(f)) {
                assert!((a - b).abs() < 1e-4, "drift at frame {f}: {a} vs {b}");
            }
        }
        // HuBERT Stage 1 also emits un-inflated raw_end and non-primary
        // reading_hints so TIFA Stage 2 can refine speech alignments directly.
        let lines = vec!["永遠".to_owned()];
        let mut frames = vec![0u16; 50];
        let alt_pieces = pieces(&reader, Voice::Hubert, "とわ").unwrap();
        for piece in &alt_pieces {
            for &label in &piece.ways[0] {
                frames.extend([label; 5]);
                frames.extend([0; 5]);
            }
        }
        frames.extend([0; 50]);
        let mut values = vec![-20.0; width * frames.len()];
        for (index, &label) in frames.iter().enumerate() {
            values[index * width + usize::from(label)] = 0.0;
        }
        let scores = Scores::speech(Voice::Hubert, values).unwrap();
        let timed = timing::lay(&reader, &scores, &lines, None).unwrap();
        assert!(timed.lines[0].heard);
        assert!(timed.lines[0].raw_end > timed.lines[0].start);
        assert!(timed.lines[0].raw_end <= timed.lines[0].end);
        assert_eq!(
            timed.lines[0].reading_hints,
            vec![crate::tifa_reading::Override {
                at: 0,
                length: 2,
                kana: "とわ".into(),
            }]
        );
    }
}
