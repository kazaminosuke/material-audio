// SPDX-License-Identifier: GPL-3.0-or-later

//! Local Japanese pronunciation paths for TIFA. No dictionary or weights from
//! the model package are embedded. Never align a silently truncated reading.

use crate::{kana, reading::Reader};
use serde::{Deserialize, Serialize};
use unicode_normalization::UnicodeNormalization;

#[derive(Debug, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Override {
    pub at: usize,
    pub length: usize,
    pub kana: String,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct Range {
    /// At/length refer to the original line, in Qt UTF-16 units.
    pub at: usize,
    pub length: usize,
    /// [first, after) in the primary phone sequence.
    pub first: usize,
    pub after: usize,
}

#[derive(Debug, Clone, Serialize)]
pub struct Alternative {
    /// Replace this entire word, never freely mix phones between readings.
    pub word: usize,
    pub phones: Vec<String>,
}

#[derive(Default, Debug, Clone, Serialize)]
pub struct Prepared {
    pub phones: Vec<String>,
    pub words: Vec<Range>,
    /// Only exact written mora ranges: never apportion kanji by character count.
    pub morae: Vec<Range>,
    pub alternatives: Vec<Alternative>,
}

fn utf16(text: &str) -> usize {
    text.encode_utf16().count()
}

fn pronounce(sound: &str) -> Result<(Vec<String>, Vec<Range>), String> {
    let mut phones = Vec::new();
    let mut morae: Vec<Range> = Vec::new();
    let mut at = 0;
    for mora in kana::morae(sound) {
        let length = utf16(&mora.kana);
        if mora.kana == "ー" {
            // A prolonged vowel takes time, not a second TIFA token.
            morae.last_mut().ok_or("tifa-long-vowel")?.length += length;
        } else {
            let first = phones.len();
            if !mora.onset.is_empty() {
                // fy is a valid romaji onset but not in either TIFA vocabulary.
                if mora.onset == "fy" {
                    return Err("tifa-unsupported-onset".into());
                }
                phones.push(format!("ja/{}", mora.onset));
            }
            phones.push(format!("ja/{}", mora.vowel));
            morae.push(Range {
                at,
                length,
                first,
                after: phones.len(),
            });
        }
        at += length;
    }
    if phones.is_empty() || at != utf16(sound) {
        return Err("tifa-unreadable".into());
    }
    Ok((phones, morae))
}

fn acronym(text: &str) -> Option<String> {
    const NAMES: [&str; 26] = [
        "えー",
        "びー",
        "しー",
        "でぃー",
        "いー",
        "えふ",
        "じー",
        "えいち",
        "あい",
        "じぇー",
        "けー",
        "える",
        "えむ",
        "えぬ",
        "おー",
        "ぴー",
        "きゅー",
        "あーる",
        "えす",
        "てぃー",
        "ゆー",
        "ぶい",
        "だぶりゅー",
        "えっくす",
        "わい",
        "ぜっと",
    ];
    ((1..=5).contains(&text.len()) && text.bytes().all(|b| b.is_ascii_uppercase()))
        .then(|| text.bytes().map(|b| NAMES[usize::from(b - b'A')]).collect())
}

fn gap(text: &str) -> Result<(), String> {
    if text.chars().all(|c| {
        c.is_whitespace() || ".,!?;:()[]'’‘“”\"「」『』【】（）！？、。…・〜～‐-―♪♫♬".contains(c)
    }) {
        Ok(())
    } else {
        Err("tifa-unsupported-symbol".into())
    }
}

impl Prepared {
    fn append(&mut self, at: usize, source: &str, phones: Vec<String>) {
        let first = self.phones.len();
        self.phones.extend(phones);
        self.words.push(Range {
            at,
            length: utf16(source),
            first,
            after: self.phones.len(),
        });
    }

    fn natural(
        &mut self,
        reader: &Reader,
        text: &str,
        base: usize,
        english: &impl Fn(&str) -> Option<Vec<String>>,
    ) -> Result<(), String> {
        let mut cursor = 0;
        let mut at = base;
        // IPADIC sometimes isolates small kana and a final prolonged mark.
        // Reunite the written mora before phonemization, but never across
        // whitespace, punctuation or an override.
        let mut tokens: Vec<crate::reading::Word> = Vec::new();
        for word in reader.words(text)? {
            if let Some(prev) = tokens.last_mut()
                && prev.end == word.start
                && !prev.sound.is_empty()
                && word
                    .sound
                    .starts_with(['ー', 'ゃ', 'ゅ', 'ょ', 'ぁ', 'ぃ', 'ぅ', 'ぇ', 'ぉ'])
            {
                prev.end = word.end;
                prev.sound.push_str(&word.sound);
                prev.reading.push_str(&word.reading);
            } else {
                tokens.push(word);
            }
        }
        for mut word in tokens {
            let space = &text[cursor..word.start];
            gap(space)?;
            at += utf16(space);
            let source = &text[word.start..word.end];
            let normalized: String = source.nfkc().collect();
            // IPA may pronounce an interjection like ああ as アー. These
            // written repeats often fall on distinct notes: keep a phone for
            // each, and offer the spoken contraction only as an alternative.
            if source.chars().all(kana::is_kana)
                && !source.contains('ー')
                && word.sound.contains('ー')
                && !word.reading.is_empty()
            {
                std::mem::swap(&mut word.sound, &mut word.reading);
            }
            let sound = if !word.sound.is_empty() {
                word.sound
            } else if let Some(kana) = acronym(&normalized) {
                kana
            } else if normalized.is_ascii()
                && let Some(phones) = english(&normalized.to_ascii_lowercase())
                && !phones.is_empty()
            {
                self.append(at, source, phones);
                cursor = word.end;
                at += utf16(source);
                continue;
            } else {
                return Err("tifa-unknown-word".into());
            };
            let (phones, morae) = pronounce(&sound)?;
            if source.chars().all(kana::is_kana) && utf16(source) == utf16(&sound) {
                let first = self.phones.len();
                self.morae.extend(morae.into_iter().map(|m| Range {
                    at: at + m.at,
                    length: m.length,
                    first: first + m.first,
                    after: first + m.after,
                }));
            }
            let word_id = self.words.len();
            if self.alternatives.len() < 32 {
                let mut variants = reader.other_sounds(source);
                if word.reading != sound && !word.reading.is_empty() {
                    variants.insert(0, word.reading);
                }
                if normalized.len() > 1 && normalized.bytes().all(|b| b.is_ascii_digit()) {
                    variants.push(
                        normalized
                            .chars()
                            .map(|d| kana::number(&d.to_string()))
                            .collect(),
                    );
                }
                let start = self.alternatives.len();
                for reading in variants {
                    if let Ok((candidate, _)) = pronounce(&reading)
                        && candidate != phones
                        && !self.alternatives[start..]
                            .iter()
                            .any(|alt| alt.phones == candidate)
                    {
                        self.alternatives.push(Alternative {
                            word: word_id,
                            phones: candidate,
                        });
                        if self.alternatives.len() == 32 || self.alternatives.len() - start == 3 {
                            break;
                        }
                    }
                }
            }
            self.append(at, source, phones);
            cursor = word.end;
            at += utf16(source);
        }
        gap(&text[cursor..])
    }
}

pub fn prepare(reader: &Reader, line: &str, overrides: &[Override]) -> Result<Prepared, String> {
    prepare_with_english(reader, line, overrides, |_| None)
}

pub fn prepare_with_english(
    reader: &Reader,
    line: &str,
    overrides: &[Override],
    english: impl Fn(&str) -> Option<Vec<String>>,
) -> Result<Prepared, String> {
    if utf16(line) > 2048 || overrides.len() > 64 {
        return Err("tifa-line-size".into());
    }
    let mut result = Prepared::default();
    let mut at = 0usize;
    let mut remaining = line;
    for edit in overrides {
        if edit.at < at
            || edit.length == 0
            || utf16(&edit.kana) > 128
            || !edit.kana.chars().all(kana::is_kana)
        {
            return Err("tifa-invalid-reading".into());
        }
        let offset = remaining
            .char_indices()
            .chain(std::iter::once((remaining.len(), ' ')))
            .scan(at, |pos, (byte, c)| {
                let before = *pos;
                *pos += c.len_utf16();
                Some((before, byte))
            })
            .collect::<Vec<_>>();
        let byte = |pos| {
            offset
                .binary_search_by_key(&pos, |v| v.0)
                .map(|i| offset[i].1)
                .map_err(|_| "tifa-reading-range")
        };
        let after = edit
            .at
            .checked_add(edit.length)
            .ok_or("tifa-reading-range")?;
        let (left, right) = (byte(edit.at)?, byte(after)?);
        let source = &remaining[left..right];
        if source.trim().is_empty() {
            return Err("tifa-empty-source".into());
        }
        result.natural(reader, &remaining[..left], at, &english)?;
        result.append(edit.at, source, pronounce(&edit.kana)?.0);
        at = after;
        remaining = &remaining[right..];
    }
    result.natural(reader, remaining, at, &english)?;
    if result.phones.is_empty() || result.phones.len() > 4096 {
        return Err("tifa-phone-count".into());
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn local_paths_preserve_text_and_provide_variants() {
        let reader = Reader::new().unwrap();
        let prepared = prepare(&reader, "空は青い", &[]).unwrap();
        assert_eq!(
            prepared.phones,
            [
                "ja/s", "ja/o", "ja/r", "ja/a", "ja/w", "ja/a", "ja/a", "ja/o", "ja/i"
            ]
        );
        assert_eq!((prepared.words[0].at, prepared.words[0].length), (0, 1));
        assert_eq!(prepared.morae.len(), 1); // no invented per-kanji timing
        assert!(
            prepared
                .alternatives
                .iter()
                .any(|x| x.word == 0 && x.phones == ["ja/k", "ja/a", "ja/r", "ja/a"])
        );
        let digits = prepare(&reader, "１２３ ＡＩ", &[]).unwrap();
        assert_eq!(digits.words[1].at, 4);
        assert!(
            digits
                .phones
                .ends_with(&["ja/e".into(), "ja/a".into(), "ja/i".into()])
        );
        assert!(digits.alternatives.iter().any(|x| x.word == 0));
    }

    #[test]
    fn exact_kana_never_loses_a_held_vowel_or_closure() {
        let reader = Reader::new().unwrap();
        for text in [
            "ぶるー",
            "ブルー",
            "はっぴー",
            "きゃー",
            "めろでいー",
            "んー",
        ] {
            let out = prepare(&reader, text, &[]).unwrap();
            assert_eq!(
                out.morae.iter().map(|m| m.length).sum::<usize>(),
                utf16(text)
            );
            assert_eq!(out.morae.last().unwrap().after, out.phones.len());
        }
        assert_eq!(
            prepare(&reader, "キャット", &[]).unwrap().phones,
            ["ja/ky", "ja/a", "ja/cl", "ja/t", "ja/o"]
        );
        assert!(
            prepare(&reader, &"あ".repeat(513), &[])
                .unwrap()
                .phones
                .len()
                > 512
        );
    }

    #[test]
    fn special_reading_is_per_occurrence_and_utf16_safe() {
        let reader = Reader::new().unwrap();
        let edit = |at, length, kana: &str| Override {
            at,
            length,
            kana: kana.into(),
        };
        let out = prepare(
            &reader,
            "🌠 宇宙 宇宙",
            &[edit(0, 2, "ほし"), edit(3, 2, "そら")],
        )
        .unwrap();
        assert_eq!(
            out.words[1],
            Range {
                at: 3,
                length: 2,
                first: 4,
                after: 8
            }
        );
        assert_eq!(&out.phones[4..8], ["ja/s", "ja/o", "ja/r", "ja/a"]);
        assert!(out.alternatives.iter().all(|x| x.word >= 2));
        assert_ne!(&out.phones[8..], &out.phones[4..8]);
        assert!(prepare(&reader, "🌠", &[edit(0, 1, "ほし")]).is_err());
        assert!(prepare(&reader, "星", &[edit(0, 1, "星")]).is_err());
        assert!(prepare(&reader, "星", &[edit(0, 1, "ほし"), edit(0, 1, "あ")]).is_err());
        assert!(prepare(&reader, "星", &[edit(1, usize::MAX, "ほし")]).is_err());
    }

    #[test]
    fn do_not_drop_unreadable_words_or_guess_english() {
        let reader = Reader::new().unwrap();
        for line in ["♪", "ー", "風♡海", "歌 hello", "音 العربية"] {
            assert!(prepare(&reader, line, &[]).is_err());
        }
        let out = prepare_with_english(&reader, "歌 hello", &[], |s| {
            (s == "hello").then(|| {
                vec![
                    "en/hh".into(),
                    "en/eh".into(),
                    "en/l".into(),
                    "en/ow".into(),
                ]
            })
        })
        .unwrap();
        assert_eq!(out.words.last().unwrap().at, 2);
        assert_eq!(out.phones.last().unwrap(), "en/ow");
    }
}
