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
                self.letters(&spelled)
            }
        }
    }

    /// the labels of a word in Latin letters
    fn letters(self, word: &str) -> Vec<u16> {
        let plain: String = word
            .nfkd()
            .filter(|c| c.is_ascii_alphabetic() || matches!(c, '\'' | '’'))
            .collect();
        let plain = plain.to_ascii_lowercase().replace('’', "'");
        match self {
            Self::Mms => plain
                .chars()
                .filter_map(|c| self.label(c.encode_utf8(&mut [0; 4])))
                .collect(),
            Self::Hubert => english(&plain)
                .iter()
                .filter_map(|sound| self.label(sound))
                .collect(),
        }
    }
}

/// roughly the Japanese sounds nearest an English word, letter by letter:
/// enough to place it among words that are known better
fn english(word: &str) -> Vec<&'static str> {
    let letters: Vec<char> = word.chars().filter(|c| *c != '\'').collect();
    let mut sounds = Vec::new();
    let mut at = 0;
    while at < letters.len() {
        let pair = letters.get(at + 1).copied();
        let (taken, said): (usize, &[&'static str]) = match (letters[at], pair) {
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
    let words = reader.words(line)?;
    let utf16 = |from: usize, to: usize| line[from..to].encode_utf16().count();
    let sounds: Vec<Vec<kana::Mora>> = words.iter().map(|word| kana::morae(&word.sound)).collect();
    let mut found: Vec<Piece> = Vec::new();
    for (index, word) in words.iter().enumerate() {
        let text = &line[word.start..word.end];
        let at = utf16(0, word.start);
        let said = &sounds[index];
        // っ at the end of 歌っ is said as the て after it
        let after = words
            .get(index + 1)
            .filter(|next| next.start == word.end)
            .and_then(|_| sounds[index + 1].first());
        if said.is_empty() {
            found.push(Piece {
                at,
                length: utf16(word.start, word.end),
                ways: vec![voice.letters(text)],
            });
            continue;
        }
        let labels = |mora: usize| voice.mora(&said[mora], said.get(mora + 1).or(after));
        let written: usize = said.iter().map(|mora| mora.kana.chars().count()).sum();
        if text.chars().all(kana::is_kana) && written == text.chars().count() {
            let mut at = at;
            for (mora, part) in said.iter().enumerate() {
                let length = part.kana.encode_utf16().count();
                found.push(Piece {
                    at,
                    length,
                    ways: vec![labels(mora)],
                });
                at += length;
            }
        } else {
            found.push(Piece {
                at,
                length: utf16(word.start, word.end),
                ways: vec![(0..said.len()).flat_map(labels).collect()],
            });
        }
    }
    // what makes no sound of its own goes with the piece before
    let mut merged: Vec<Piece> = Vec::new();
    for piece in found {
        match merged.last_mut() {
            Some(last) if piece.ways[0].is_empty() => {
                last.length = piece.at + piece.length - last.at
            }
            _ if piece.ways[0].is_empty() => {}
            _ => merged.push(piece),
        }
    }
    // Do not offer a made-up time for a whole line in an unsupported script.
    if merged.is_empty() && line.chars().any(char::is_alphanumeric) {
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
        let data = logits.to_vec();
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
                let way = &piece.ways[0];
                assert!(!way.is_empty());
                assert!(
                    way.iter()
                        .all(|&n| (4..voice.labels()).contains(&usize::from(n)))
                );
            }
            assert!(pieces(&reader, voice, "♪").unwrap().is_empty());
            assert!(pieces(&reader, voice, "한글").is_err());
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
            // times that have nothing to do with the song are laid anew,
            // since every line was heard clearly and in order
            assert!(other.anchored);
            assert_eq!(other.path, Some(crate::gate::Path::Resync));
            assert_eq!(other.lines, free.lines);
        }
    }
}
