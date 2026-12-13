// SPDX-License-Identifier: GPL-3.0-or-later

//! Optional, local CPU-only ONNX models. The phoneme/Latin mappings and
//! windowing come from Swiftify b3b0c7d. Reuse the current alignment and
//! correction policy rather than bringing back a second Viterbi decoder.

use std::{
    collections::HashMap,
    path::Path,
    sync::{Arc, OnceLock},
};

use rten::{ModelOptions, RunOptions, ThreadPool};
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
    /// LibriSpeech Wav2Vec2 Base 960h: English letters, not Japanese readings.
    Wav2vecEnglish,
    /// XLSR-53 Japanese, over the original written character vocabulary.
    Wav2vecJapanese,
}

const HUBERT: &str = "PAD UNK SOS EOS a i u e o I U k g s z t d n h b p m y r w f j v N cl sh ch ts ky gy hy by py my ny ry fy ty dy kw gw pau sil";
const MMS: &str = "PAD UNK SOS EOS a i e n o u t s r m k l d g h y b p w c v j z f ' q x";

// facebook/wav2vec2-base-960h vocab.json (Apache-2.0), lowercased to match
// letters(). Blank is 0; the word delimiter is a pause, not a lyric character.
const WAV2VEC_EN: &str = "PAD SOS EOS UNK | e t a o n i h s r d l u m w c f g y p b v k ' x j q z";
pub const WORD_BREAK: usize = 4;

const JA_LONGEST: usize = 9 * 60 * RATE;
/// Excludes the graph, the input, per-window tensors and the alignment lattice.
const MAX_SCORE_BYTES: usize = 256 * 1024 * 1024;

fn japanese_vocab() -> &'static HashMap<char, u16> {
    static LABELS: OnceLock<HashMap<char, u16>> = OnceLock::new();
    LABELS.get_or_init(|| {
        include_str!("../data/wav2vec2-ja.txt")
            .lines()
            .find(|line| !line.starts_with('#'))
            .unwrap_or_default()
            .chars()
            .zip((WORD_BREAK as u16 + 1)..)
            .collect()
    })
}

fn japanese_label(c: char) -> Option<u16> {
    if !kana::is_japanese(c) {
        return None;
    }
    japanese_vocab().get(&c).copied()
}

/// Reader treats some detached dakuten/handakuten as punctuation. Dropping
/// one changes the sound and shortens its source span. Do not normalize
/// independently of the UTF-16 positions used for the displayed lyrics.
fn detached_voicing_mark(c: char) -> bool {
    matches!(c, '\u{3099}'..='\u{309c}' | '\u{ff9e}' | '\u{ff9f}')
}

/// No guesses for missing kanji or mixed scripts: the user can explicitly
/// choose a model that understands these instead. Retain the original UTF-16
/// span of each dictionary word, not the byte length or a guessed reading.
fn japanese_pieces(reader: &Reader, line: &str) -> Result<Vec<Piece>, String> {
    let mut result = Vec::new();
    if line.chars().any(detached_voicing_mark) {
        return Err("no-words".into());
    }
    for word in reader.words(line)? {
        let text = &line[word.start..word.end];
        let labels = text
            .chars()
            .map(japanese_label)
            .collect::<Option<Vec<_>>>()
            .ok_or_else(|| "no-words".to_owned())?;
        result.push(Piece {
            at: line[..word.start].encode_utf16().count(),
            length: text.encode_utf16().count(),
            ways: vec![labels],
        });
    }
    Ok(result)
}

pub fn supports_lyrics(voice: Voice, lines: &[String]) -> bool {
    match voice {
        Voice::Wav2vecEnglish => supports_english_lyrics(lines),
        Voice::Wav2vecJapanese => {
            let mut seen = false;
            for c in lines.iter().flat_map(|line| line.chars()) {
                if japanese_label(c).is_some() {
                    seen = true;
                } else if c.is_alphanumeric() || kana::is_japanese(c) || detached_voicing_mark(c) {
                    return false;
                }
            }
            seen
        }
        Voice::Hubert | Voice::Mms => true,
    }
}

/// Reject unsupported lyrics before loading the weights. Never invent a reading
/// for another script (including Japanese), or reinterpret numbers as kana.
fn supports_english_lyrics(lines: &[String]) -> bool {
    let mut seen = false;
    for c in lines.iter().flat_map(|line| line.nfkd()) {
        if c.is_ascii_alphabetic() {
            seen = true;
        } else if c.is_alphanumeric() {
            return false;
        }
    }
    seen
}

impl Voice {
    pub fn labels(self) -> usize {
        match self {
            Self::Hubert => 48,
            Self::Mms => 31,
            Self::Wav2vecEnglish => 32,
            Self::Wav2vecJapanese => 2341,
        }
    }

    fn label(self, sound: &str) -> Option<u16> {
        let sounds = match self {
            Self::Hubert => HUBERT,
            Self::Mms => MMS,
            Self::Wav2vecEnglish => WAV2VEC_EN,
            Self::Wav2vecJapanese => return None,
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
            Self::Wav2vecEnglish | Self::Wav2vecJapanese => Vec::new(),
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
            Self::Wav2vecJapanese => Vec::new(),
            Self::Mms | Self::Wav2vecEnglish => plain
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
    if voice == Voice::Wav2vecJapanese {
        return japanese_pieces(reader, line);
    }
    if voice == Voice::Wav2vecEnglish
        && line
            .nfkd()
            .any(|c| c.is_alphanumeric() && !c.is_ascii_alphabetic())
    {
        return Err("no-words".into());
    }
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
    if samples > LONGEST || (voice == Voice::Wav2vecJapanese && samples > JA_LONGEST) {
        return Err("too-long".into());
    }
    let count = (samples / STRIDE)
        .checked_add(1)
        .and_then(|frames| frames.checked_mul(voice.labels()))
        .filter(|count| *count <= MAX_SCORE_BYTES / size_of::<f32>())
        .ok_or_else(|| "too-long".to_owned())?;
    Ok(count)
}

/// what the song holds, frame by frame
pub fn listen(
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
    // The models are self-contained. Load from bytes: no unsafe mapping or
    // external model data files, even if a file was changed after download.
    let bytes = std::fs::read(model).map_err(|error| format!("model: {error}"))?;
    let model = ModelOptions::with_all_ops()
        .load(bytes)
        .map_err(|error| format!("model: {error}"))?;
    let input = model
        .node_id("input_values")
        .map_err(|error| format!("model: {error}"))?;
    let mask = model.node_id("attention_mask").ok();
    // The Japanese export already normalizes the samples and computes
    // log_softmax. Applying log_softmax a second time preserves log probabilities.
    let output_name = if voice == Voice::Wav2vecJapanese {
        "log_probs"
    } else {
        "logits"
    };
    let output = model
        .node_id(output_name)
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
        if matches!(voice, Voice::Mms | Voice::Wav2vecEnglish) {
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
        for (voice, alphabet) in [
            (Voice::Hubert, HUBERT),
            (Voice::Mms, MMS),
            (Voice::Wav2vecEnglish, WAV2VEC_EN),
        ] {
            assert_eq!(voice.labels(), alphabet.split_whitespace().count());
            assert!(Scores::speech(voice, Vec::new()).is_err());
            assert!(Scores::speech(voice, vec![0.0; voice.labels() + 1]).is_err());
            for bad in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
                let mut row = vec![0.0; voice.labels()];
                row[0] = bad;
                assert!(Scores::speech(voice, row).is_err());
            }
            let result = listen(Path::new("missing"), voice, &[], 1, |_| {});
            assert_eq!(result.err().as_deref(), Some("too-short"));
        }
    }

    #[test]
    fn english_base_preserves_word_spans_and_rejects_unreadable_lyrics() {
        let reader = Reader::new().unwrap();
        let voice = Voice::Wav2vecEnglish;
        assert!(supports_english_lyrics(&["🎵 Ｗe’ll Café".into()]));
        assert!(!supports_english_lyrics(&["🎵".into()]));
        assert!(!supports_english_lyrics(&["hello".into(), "世界".into()]));
        assert!(pieces(&reader, voice, "song 2026").is_err());
        assert!(pieces(&reader, voice, "hello 世界").is_err());
        assert!(pieces(&reader, voice, "♪").unwrap().is_empty());
        let words = pieces(&reader, voice, "🎵 Ｗe’ll Café").unwrap();
        assert_eq!(words.len(), 2);
        assert_eq!((words[0].at, words[0].length), (3, 5));
        assert_eq!(words[0].ways[0], [18, 5, 27, 15, 15]);
        assert_eq!((words[1].at, words[1].length), (9, 4));
        assert_eq!(words[1].ways[0], [19, 7, 20, 5]);
        assert_eq!(voice.label("|"), Some(WORD_BREAK as u16));
    }

    #[test]
    fn english_base_handles_a_ctc_boundary_between_repeated_letters() {
        let reader = Reader::new().unwrap();
        let voice = Voice::Wav2vecEnglish;
        // Two "I" tokens, separated only by the vocabulary's word boundary.
        let ids: Vec<usize> = [0; 50]
            .into_iter()
            .chain([10; 5])
            .chain([WORD_BREAK; 15])
            .chain([10; 5])
            .chain([0; 50])
            .collect();
        let mut rows = vec![-20.0; ids.len() * voice.labels()];
        for (frame, id) in ids.iter().enumerate() {
            rows[frame * voice.labels() + *id] = 0.0;
        }
        let scores = Scores::speech(voice, rows).unwrap();
        let result = timing::lay(&reader, &scores, &["I I".into()], None).unwrap();
        assert_eq!(result.lines[0].start, 1_000);
        assert_eq!(result.lines[0].words.len(), 2);
        assert_eq!(result.lines[0].words[1].at, 2);
        assert!(result.confidence > 0.99);
    }

    #[test]
    fn xlsr_japanese_reads_the_pinned_vocabulary_without_guessing() {
        let reader = Reader::new().unwrap();
        let voice = Voice::Wav2vecJapanese;
        assert_eq!(japanese_vocab().len(), voice.labels() - 5);
        assert_eq!(japanese_label('歌'), Some(1195));
        assert_eq!(japanese_label('君'), Some(466));
        assert!(supports_lyrics(voice, &["♪ 日本語".into()]));
        for text in ["森 9", "日本語 Love", "喋", "🎵", "１２", "ツアー ABC"] {
            assert!(!supports_lyrics(voice, &[text.into()]));
        }
        let pieces = pieces(&reader, voice, "🎵 君 歌").unwrap();
        assert_eq!(pieces.len(), 2);
        assert_eq!((pieces[0].at, pieces[0].length), (3, 1));
        assert_eq!((pieces[1].at, pieces[1].length), (5, 1));
        assert_eq!(pieces[0].ways[0], [466]);
        assert_eq!(pieces[1].ways[0], [1195]);
    }

    #[test]
    fn xlsr_japanese_never_drops_detached_voicing_marks() {
        let reader = Reader::new().unwrap();
        let voice = Voice::Wav2vecJapanese;
        for (base, composed, marks) in [
            ('か', 'が', ['\u{3099}', '\u{309b}', '\u{ff9e}']),
            ('は', 'ぱ', ['\u{309a}', '\u{309c}', '\u{ff9f}']),
        ] {
            for mark in marks {
                let line = format!("🎵 {base}{mark}");
                assert!(!supports_lyrics(voice, std::slice::from_ref(&line)));
                assert_eq!(
                    pieces(&reader, voice, &line).err().as_deref(),
                    Some("no-words")
                );
            }
            let line = format!("🎵 {composed}");
            assert!(supports_lyrics(voice, std::slice::from_ref(&line)));
            let output = pieces(&reader, voice, &line).unwrap();
            assert_eq!((output[0].at, output[0].length), (3, 1));
            assert_eq!(output[0].ways[0], [japanese_label(composed).unwrap()]);
        }
    }

    #[test]
    fn xlsr_japanese_checks_working_set_before_loading_weights() {
        let voice = Voice::Wav2vecJapanese;
        let max = score_capacity(JA_LONGEST, voice).unwrap();
        assert_eq!(max, 27001 * 2341);
        assert!(max * size_of::<f32>() < MAX_SCORE_BYTES);
        for excess in [JA_LONGEST + 1, LONGEST, usize::MAX] {
            assert_eq!(score_capacity(excess, voice), Err("too-long".into()));
        }
        for other in [Voice::Hubert, Voice::Mms, Voice::Wav2vecEnglish] {
            assert!(score_capacity(LONGEST, other).is_ok());
        }
        assert!(Scores::speech(voice, vec![0.0; 2340]).is_err());
        assert!(Scores::speech(voice, vec![f32::NAN; 2341]).is_err());
    }

    #[test]
    fn xlsr_japanese_respects_word_breaks_and_frame_time() {
        let reader = Reader::new().unwrap();
        let voice = Voice::Wav2vecJapanese;
        let ids: Vec<usize> = [0; 50]
            .into_iter()
            .chain([466; 5])
            .chain([WORD_BREAK; 15])
            .chain([1195; 5])
            .chain([0; 50])
            .collect();
        let mut rows = vec![-20.0; ids.len() * voice.labels()];
        for (frame, id) in ids.iter().enumerate() {
            rows[frame * voice.labels() + *id] = 0.0;
        }
        let scores = Scores::speech(voice, rows).unwrap();
        let result = timing::lay(&reader, &scores, &["君 歌".into()], None).unwrap();
        assert_eq!(result.lines[0].start, 1_000);
        assert_eq!(result.lines[0].words[1].start, 1_400);
        assert_eq!(result.lines[0].words[1].at, 2);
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
            assert!(!other.anchored);
        }
    }
}
