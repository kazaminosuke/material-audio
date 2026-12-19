// SPDX-License-Identifier: GPL-3.0-or-later

//! What was heard in a song, and the letters it was heard in.

use std::{collections::HashMap, sync::OnceLock};

use unicode_normalization::UnicodeNormalization;

use crate::speech::Voice;

/// how many are told apart
pub const LETTERS: usize = 921;
/// no letter at all
pub const NOTHING: u16 = 0;
/// the space between words, and what is sung that isn't words
pub const SPACE: u16 = 1;
/// one that isn't among them
pub const UNKNOWN: u16 = 2;
/// the first that is a letter
pub const FIRST: u16 = 3;

fn known() -> &'static HashMap<char, u16> {
    static KNOWN: OnceLock<HashMap<char, u16>> = OnceLock::new();
    KNOWN.get_or_init(|| {
        include_str!("../data/letters.txt")
            .lines()
            .find(|line| !line.starts_with('#'))
            .unwrap_or_default()
            .chars()
            .zip(FIRST..)
            .collect()
    })
}

/// kana the model spells otherwise
fn other_kana(c: char) -> Option<char> {
    Some(match c {
        'ゅ' => 'ゆ',
        'ぁ' => 'あ',
        'ぃ' => 'い',
        'ぅ' => 'う',
        'ぇ' | 'ゑ' => 'え',
        'ぉ' => 'お',
        'ゎ' => 'わ',
        'ゐ' => 'い',
        'ぢ' => 'じ',
        'ぞ' => 'そ',
        'ぴ' => 'ピ',
        'ぷ' => 'プ',
        'ぺ' => 'へ',
        'ゔ' => 'ぶ',
        'ゕ' => 'か',
        'ゖ' => 'け',
        'ァ' => 'ア',
        'ォ' => 'オ',
        'ヴ' => 'ブ',
        'ヂ' => 'ジ',
        'ヅ' => 'ズ',
        _ => return None,
    })
}

fn letter(c: char) -> Option<u16> {
    let known = known();
    known
        .get(&c)
        .or_else(|| known.get(&other_kana(c)?))
        .or_else(|| known.get(&crate::kana::hiragana(c)))
        .or_else(|| known.get(&other_kana(crate::kana::hiragana(c))?))
        .copied()
}

/// what `text` is heard as, letter by letter, without those not known
pub fn letters(text: &str) -> Vec<u16> {
    let mut found = Vec::new();
    for c in text.nfkc().flat_map(char::to_lowercase) {
        let c = if c == '’' { '\'' } else { c };
        if let Some(letter) = letter(c) {
            found.push(letter);
            continue;
        }
        // a letter without its accent, and Hangul by its parts
        found.extend(std::iter::once(c).nfd().filter_map(letter));
    }
    found
}

/// how likely each letter is, frame by frame, as natural logarithms; and
/// whether anything is sung
pub struct Scores {
    letters: Vec<f32>,
    pub speech: Option<Voice>,
    /// 0 to 1
    pub voice: Vec<f32>,
}

impl Scores {
    pub fn new(frames: usize) -> Self {
        Self {
            letters: Vec::with_capacity(frames * LETTERS),
            speech: None,
            voice: Vec::with_capacity(frames),
        }
    }

    /// ONNX speech models have their own CTC vocabulary but no vocal activity head.
    pub fn speech(voice: Voice, letters: Vec<f32>) -> Result<Self, String> {
        if letters.iter().any(|value| !value.is_finite()) {
            return Err("model: not a number".into());
        }
        Self {
            letters,
            speech: Some(voice),
            voice: Vec::new(),
        }
        .finish()
    }

    fn width(&self) -> usize {
        self.speech.map_or(LETTERS, Voice::labels)
    }

    /// adds frames as the model gives them
    pub fn add(&mut self, letters: &[f32], voice: &[f32]) {
        self.letters.extend_from_slice(letters);
        self.voice
            .extend(voice.iter().map(|value| 1.0 / (1.0 + (-value).exp())));
    }

    /// makes logarithms of probabilities of what the model gave
    pub fn finish(mut self) -> Result<Self, String> {
        let width = self.width();
        if self.letters.is_empty() || !self.letters.len().is_multiple_of(width) {
            return Err("model: incomplete output".into());
        }
        for frame in self.letters.chunks_exact_mut(width) {
            let most = frame.iter().copied().fold(f32::NEG_INFINITY, f32::max);
            let total: f32 = frame.iter().map(|value| (value - most).exp()).sum();
            let log = most + total.ln();
            if !log.is_finite() {
                return Err("model: not a number".into());
            }
            frame.iter_mut().for_each(|value| *value -= log);
        }
        Ok(self)
    }

    pub fn frames(&self) -> usize {
        self.letters.len() / self.width()
    }

    pub fn frame(&self, index: usize) -> &[f32] {
        let width = self.width();
        &self.letters[index * width..(index + 1) * width]
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn letters_are_those_the_model_knows() {
        assert_eq!(known().len(), LETTERS - usize::from(FIRST));
        assert!(
            known()
                .values()
                .all(|&letter| usize::from(letter) < LETTERS)
        );
        assert_eq!(letters("Ab"), [known()[&'a'], known()[&'b']]);
        // full width, and an apostrophe that isn't one
        assert_eq!(letters("Ｉ’ｍ"), letters("i'm"));
        assert_eq!(letters("きゅう"), letters("きゆう"));
        assert_eq!(letters("ヌ"), letters("ぬ"));
        // kana absent in hiragana map to exact katakana or nearest valid tokens
        assert_eq!(letters("よぞら").len(), 3);
        assert_eq!(letters("ぴぷぺ").len(), 3);
        assert_eq!(letters("ぴ"), letters("ピ"));
        assert_eq!(letters("ぷ"), letters("プ"));
        assert_eq!(letters("ゔ"), letters("ぶ"));
        assert_eq!(letters("ゕゖ").len(), 2);
        assert_eq!(letters("ゾペ").len(), 2);
        // Hangul is heard by its parts
        assert_eq!(letters("한").len(), 3);
        assert!(letters("♪ ！").is_empty());
    }
}
