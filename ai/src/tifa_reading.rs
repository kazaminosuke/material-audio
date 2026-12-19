// SPDX-License-Identifier: GPL-3.0-or-later

//! Local Japanese pronunciation paths for TIFA. No dictionary or weights from
//! the model package are embedded. Never align a silently truncated reading.

use crate::{kana, reading::Reader};
use serde::{Deserialize, Serialize};
use unicode_normalization::UnicodeNormalization;

#[derive(Clone, Debug, Default, Deserialize, PartialEq, Eq)]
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
                // TIFA has ja/f and ja/y separately rather than a fused ja/fy symbol.
                if mora.onset == "fy" {
                    phones.push("ja/f".into());
                    phones.push("ja/y".into());
                } else {
                    phones.push(format!("ja/{}", mora.onset));
                }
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
    crate::english::acronym_kana(text)
}

fn prefer_acronym(word: &str) -> bool {
    matches!(word.len(), 1..=2)
        && word.bytes().all(|b| b.is_ascii_uppercase())
        && !matches!(
            word,
            "I" | "AM"
                | "AN"
                | "AS"
                | "AT"
                | "BE"
                | "BY"
                | "DO"
                | "GO"
                | "HE"
                | "HI"
                | "IF"
                | "IN"
                | "IS"
                | "IT"
                | "ME"
                | "MY"
                | "NO"
                | "OF"
                | "OH"
                | "ON"
                | "OR"
                | "SO"
                | "TO"
                | "UP"
                | "US"
                | "WE"
        )
}

fn gap(text: &str) -> Result<(), String> {
    if text.chars().all(|c| {
        c.is_whitespace()
            || ".,!?;:()[]'’‘“”\"「」『』【】（）！？、。…・〜～~‐-―—–−/／×÷*＊&＆+＋=＝%％♡♥★☆《》〈〉〔〕≪≫#@_|｜゛゜\u{3099}\u{309A}♪♫♬♩♭♯◦●○◆◇■□△▲▽▼※→←↑↓"
                .contains(c)
    }) {
        Ok(())
    } else {
        Err("tifa-unsupported-symbol".into())
    }
}

fn isolated_people(line: &str, start: usize, end: usize) -> Option<&'static str> {
    kana::isolated_people(line, start, end)
}

impl Prepared {
    /// Build a variant `Prepared` with one whole word replaced by `alt.phones`.
    pub fn with_alternative(&self, alt: &Alternative) -> Option<Self> {
        let target = self.words.get(alt.word)?;
        if alt.phones.is_empty() {
            return None;
        }
        let old_len = target.after - target.first;
        let new_len = alt.phones.len();
        let mut phones = Vec::with_capacity(self.phones.len() - old_len + new_len);
        phones.extend_from_slice(&self.phones[..target.first]);
        phones.extend_from_slice(&alt.phones);
        phones.extend_from_slice(&self.phones[target.after..]);
        let shift = |idx: usize| -> usize { idx - old_len + new_len };
        let words = self
            .words
            .iter()
            .enumerate()
            .map(|(i, w)| {
                if i < alt.word {
                    w.clone()
                } else if i == alt.word {
                    Range {
                        at: w.at,
                        length: w.length,
                        first: w.first,
                        after: w.first + new_len,
                    }
                } else {
                    Range {
                        at: w.at,
                        length: w.length,
                        first: shift(w.first),
                        after: shift(w.after),
                    }
                }
            })
            .collect();
        // Keep exact mora ranges outside the replaced word; inside it fall back
        // to the word range since the alternate phone count may differ.
        let morae = self
            .morae
            .iter()
            .filter_map(|m| {
                if m.after <= target.first {
                    Some(m.clone())
                } else if m.first >= target.after {
                    Some(Range {
                        at: m.at,
                        length: m.length,
                        first: shift(m.first),
                        after: shift(m.after),
                    })
                } else {
                    None
                }
            })
            .collect();
        Some(Self {
            phones,
            words,
            morae,
            alternatives: Vec::new(),
        })
    }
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
        line: &str,
        fragment: std::ops::Range<usize>,
        english: &impl Fn(&str) -> Option<Vec<String>>,
    ) -> Result<(), String> {
        let mut cursor = 0;
        let mut at = utf16(&line[..fragment.start]);
        let text = &line[fragment.clone()];
        // Reunite adjacent tokens, never across a gap or an override.
        let mut tokens: Vec<crate::reading::Word> = Vec::new();
        for word in reader.words(text)? {
            if let Some(prev) = tokens.last_mut()
                && prev.end == word.start
                && &text[word.start..word.end] == "人"
                && let Some(counter) =
                    isolated_people(line, fragment.start + prev.start, fragment.start + word.end)
            {
                // IPADIC splits 一/人 as いち/にん. Retain its actual
                // pronunciation as a competing, whole-word reading.
                prev.end = word.end;
                prev.reading = std::mem::replace(&mut prev.sound, counter.into());
                prev.reading.push_str(&word.sound);
            } else if let Some(prev) = tokens.last_mut()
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
            let ascii = normalized.replace('’', "'");
            let lower = ascii.to_ascii_lowercase();
            let acronym_candidate = acronym(&normalized);
            // Prefer exact dictionary English for uppercase real words like LOVE,
            // but spell out OOV uppercase acronyms like BPM/SOS/BGM before fallback.
            let try_english_before_acronym =
                acronym_candidate.is_none() || crate::english::tifa_phones(&lower).is_some();
            let sound = if !word.sound.is_empty() {
                word.sound
            } else if prefer_acronym(&normalized)
                && let Some(kana) = acronym_candidate
            {
                kana
            } else if ascii.is_ascii()
                && try_english_before_acronym
                && let Some(phones) = english(&lower)
                && !phones.is_empty()
            {
                let word_id = self.words.len();
                if self.alternatives.len() < 32
                    && phones.iter().all(|p| p.starts_with("en/"))
                    && let Some(kata) = crate::english::tifa_katakana_phones(&lower)
                    && kata != phones
                {
                    self.alternatives.push(Alternative {
                        word: word_id,
                        phones: kata,
                    });
                }
                self.append(at, source, phones);
                cursor = word.end;
                at += utf16(source);
                continue;
            } else if let Some(kana) = acronym_candidate {
                kana
            } else if ascii.is_ascii()
                && let Some(phones) = english(&lower)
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
                let mut variants: Vec<String> = crate::english::singing_alternates(source)
                    .iter()
                    .map(|&s| s.to_owned())
                    .collect();
                for alt in reader.other_sounds(source) {
                    if !variants.contains(&alt) {
                        variants.push(alt);
                    }
                }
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

#[cfg(test)]
fn prepare(reader: &Reader, line: &str, overrides: &[Override]) -> Result<Prepared, String> {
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
        let start = line.len() - remaining.len();
        result.natural(reader, line, start..start + left, &english)?;
        result.append(edit.at, source, pronounce(&edit.kana)?.0);
        at = after;
        remaining = &remaining[right..];
    }
    result.natural(
        reader,
        line,
        line.len() - remaining.len()..line.len(),
        &english,
    )?;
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
    fn isolated_people_keep_previous_reading_and_exact_utf16_range() {
        let reader = Reader::new().unwrap();
        for (source, primary, fallback) in [
            ("一人", "ひとり", "いちにん"),
            ("二人", "ふたり", "ににん"),
            ("1人", "ひとり", "いちひと"),
            ("2人", "ふたり", "にひと"),
            ("１人", "ひとり", "いちひと"),
            ("２人", "ふたり", "にひと"),
        ] {
            let edit = Override {
                at: 0,
                length: 2,
                kana: "ほし".into(),
            };
            let result = prepare(&reader, &format!("🌠 {source} 歩く"), &[edit]).unwrap();
            assert_eq!(
                result.words[1],
                Range {
                    at: 3,
                    length: 2,
                    first: 4,
                    after: 10
                }
            );
            assert_eq!(result.words[2].at, 6);
            assert_eq!(result.phones[4..10], pronounce(primary).unwrap().0);
            assert_eq!(result.alternatives[0].word, 1);
            assert_eq!(
                result.alternatives[0].phones,
                pronounce(fallback).unwrap().0
            );
            assert_eq!(
                prepare(&reader, source, &[]).unwrap().phones,
                result.phones[4..10]
            );
        }
    }

    #[test]
    fn people_counters_do_not_rewrite_compounds_or_cross_override_edges() {
        let reader = Reader::new().unwrap();
        for line in [
            "一人称",
            "二人称",
            "二人三脚",
            "一人前",
            "十一人",
            "11人",
            "2人前",
        ] {
            let expected: Vec<_> = reader
                .words(line)
                .unwrap()
                .into_iter()
                .flat_map(|word| pronounce(&word.sound).unwrap().0)
                .collect();
            assert_eq!(
                prepare(&reader, line, &[]).unwrap().phones,
                expected,
                "{line}"
            );
        }
        let edit = Override {
            at: 2,
            length: 1,
            kana: "しょう".into(),
        };
        let result = prepare(&reader, "一人称", &[edit]).unwrap();
        assert!(result.phones.starts_with(&pronounce("いちにん").unwrap().0));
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
        for line in ["♪", "ー", "風§海", "歌 hello", "音 العربية"] {
            assert!(prepare(&reader, line, &[]).is_err());
        }
        // Common Vocaloid/J-Pop punctuation & symbols are ignored cleanly.
        for line in [
            "風♡海",
            "君×僕",
            "星★☆夢",
            "恋〜愛",
            "100% 歌",
            "フューチャー",
        ] {
            assert!(prepare(&reader, line, &[]).is_ok(), "{line}");
        }
        assert_eq!(
            prepare(&reader, "ふゅ", &[]).unwrap().phones,
            ["ja/f", "ja/y", "ja/u"]
        );
        // Spaceless Japanese counters (一人で / 二人の) resolve cleanly.
        let alone = prepare(&reader, "一人で歩く", &[]).unwrap();
        assert!(alone.phones.starts_with(&pronounce("ひとり").unwrap().0));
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

    #[test]
    fn cmudict_english_and_singing_homographs_work_in_mixed_lines() {
        let reader = Reader::new().unwrap();
        let out = prepare_with_english(
            &reader,
            "永遠の don’t LOVE BPM vocaloid miku ＡＩ",
            &[],
            crate::english::tifa_phones_with_fallback,
        )
        .unwrap();
        assert!(
            out.alternatives
                .iter()
                .any(|x| x.word == 0 && x.phones == ["ja/t", "ja/o", "ja/w", "ja/a"])
        );
        // LOVE gets both en/* primary and katakana-English ja/* alternative.
        assert!(out.phones.iter().any(|p| p == "en/l"));
        assert!(out.phones.iter().any(|p| p == "en/v"));
        assert!(
            out.alternatives
                .iter()
                .any(|x| x.phones == ["ja/r", "ja/a", "ja/b", "ja/u"])
        );
        assert!(out.phones.iter().any(|p| p == "en/d"));
        assert!(
            out.phones
                .ends_with(&["ja/e".into(), "ja/a".into(), "ja/i".into()])
        );
        // Splicing an alternative preserves total word count and updates phone indices.
        let alt = out
            .alternatives
            .iter()
            .find(|x| x.word == 0)
            .cloned()
            .unwrap();
        let spliced = out.with_alternative(&alt).unwrap();
        assert_eq!(spliced.words.len(), out.words.len());
        assert_eq!(&spliced.phones[..4], ["ja/t", "ja/o", "ja/w", "ja/a"]);
        assert_eq!(spliced.words.last().unwrap().after, spliced.phones.len());
    }
}
