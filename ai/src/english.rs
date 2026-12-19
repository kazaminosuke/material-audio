// SPDX-License-Identifier: GPL-3.0-or-later

//! Compact local CMUDict lookup and singing pronunciation alternates.
//!
//! Uses `ai/data/cmudict.txt` (derived from CMU Pronouncing Dictionary,
//! BSD-2-Clause, see `packaging/licenses/cmudict.LICENSE`) via zero-allocation
//! binary search to produce verified `en/*` phones for TIFA and two-path
//! English/katakana-English phoneme sequences for HuBERT v4.

use std::sync::OnceLock;

/// Exact 39 ARPABET symbols verified present under `en/*` in TIFA 1.0-ST.
const TIFA_EN_PHONES: [&str; 39] = [
    "aa", "ae", "ah", "ao", "aw", "ay", "b", "ch", "d", "dh", "eh", "er", "ey", "f", "g", "hh",
    "ih", "iy", "jh", "k", "l", "m", "n", "ng", "ow", "oy", "p", "r", "s", "sh", "t", "th", "uh",
    "uw", "v", "w", "y", "z", "zh",
];

fn entries() -> &'static [(&'static str, &'static str)] {
    static ENTRIES: OnceLock<Vec<(&'static str, &'static str)>> = OnceLock::new();
    ENTRIES.get_or_init(|| {
        include_str!("../data/cmudict.txt")
            .lines()
            .filter(|line| !line.is_empty() && !line.starts_with('#'))
            .filter_map(|line| line.split_once('\t'))
            .collect()
    })
}

fn find_exact(word: &str) -> Option<&'static str> {
    let table = entries();
    table
        .binary_search_by_key(&word, |&(entry, _)| entry)
        .ok()
        .map(|index| table[index].1)
}

fn is_tifa_phone(phone: &str) -> bool {
    TIFA_EN_PHONES.binary_search(&phone).is_ok()
}

fn is_vowel(phone: &str) -> bool {
    matches!(
        phone,
        "aa" | "ae"
            | "ah"
            | "ao"
            | "aw"
            | "ay"
            | "eh"
            | "er"
            | "ey"
            | "ih"
            | "iy"
            | "ow"
            | "oy"
            | "uh"
            | "uw"
    )
}

fn normalize(word: &str) -> String {
    let cleaned: String = word
        .chars()
        .map(|c| {
            if c == '’' {
                '\''
            } else {
                c.to_ascii_lowercase()
            }
        })
        .filter(|c| c.is_ascii_alphabetic() || *c == '\'')
        .collect();
    cleaned.trim_end_matches('\'').to_owned()
}

fn parse_variants(raw: &str) -> Vec<Vec<&'static str>> {
    // Entries come from &'static str inside include_str!, so keep static slices
    // by mapping through TIFA_EN_PHONES (which also guarantees vocab safety).
    raw.split('|')
        .filter_map(|variant| {
            let phones: Option<Vec<&'static str>> = variant
                .split_whitespace()
                .map(|p| {
                    TIFA_EN_PHONES
                        .binary_search(&p)
                        .ok()
                        .map(|idx| TIFA_EN_PHONES[idx])
                })
                .collect();
            phones.filter(|list| !list.is_empty())
        })
        .collect()
}

/// Look up ARPABET pronunciations for an English word (exact match, plus safe
/// possessive `'s` and singing `-in'` -> `-ing` fallbacks).
pub fn arpabet_ways(word: &str) -> Vec<Vec<&'static str>> {
    let plain = normalize(word);
    if plain.is_empty() {
        return Vec::new();
    }
    if let Some(found) = find_exact(&plain) {
        return parse_variants(found);
    }
    let trimmed = plain.trim_start_matches('\'');
    if trimmed != plain
        && let Some(found) = find_exact(trimmed)
    {
        return parse_variants(found);
    }
    if let Some(stem) = trimmed.strip_suffix("'s")
        && let Some(found) = find_exact(stem)
    {
        return parse_variants(found)
            .into_iter()
            .map(|mut phones| {
                match phones.last().copied() {
                    Some("s" | "z" | "sh" | "zh" | "ch" | "jh") => {
                        phones.push("ih");
                        phones.push("z");
                    }
                    Some("p" | "t" | "k" | "f" | "th") => phones.push("s"),
                    _ => phones.push("z"),
                }
                phones
            })
            .collect();
    }
    // Singing dropped-g form (e.g. "runnin'", "flyin'")
    if word.ends_with(['\'', '’'])
        && trimmed.ends_with("in")
        && let Some(found) = find_exact(&format!("{trimmed}g"))
    {
        return parse_variants(found)
            .into_iter()
            .map(|mut phones| {
                if let Some(last) = phones.last_mut()
                    && *last == "ng"
                {
                    *last = "n";
                }
                phones
            })
            .collect();
    }
    Vec::new()
}

/// Primary verified `en/<phone>` sequence for TIFA 1.0-ST, or `None` if OOV.
pub fn tifa_phones(word: &str) -> Option<Vec<String>> {
    let first = arpabet_ways(word).into_iter().next()?;
    if first.iter().copied().all(is_tifa_phone) {
        Some(first.into_iter().map(|p| format!("en/{p}")).collect())
    } else {
        None
    }
}

fn push_hubert_phone(out: &mut Vec<&'static str>, phone: &str, next: Option<&str>, katakana: bool) {
    let coda = next.is_none_or(|n| !is_vowel(n));
    let mapped: &[&'static str] = match phone {
        "aa" | "ae" | "ah" | "er" => &["a"],
        "ao" => &["o"],
        "aw" => &["a", "u"],
        "ay" => &["a", "i"],
        "eh" => &["e"],
        "ey" => &["e", "i"],
        "ih" | "iy" => &["i"],
        "ow" => &["o", "u"],
        "oy" => &["o", "i"],
        "uh" | "uw" => &["u"],
        "b" => &["b"],
        "ch" => &["ch"],
        "d" => &["d"],
        "dh" => &["z"],
        "f" => &["f"],
        "g" => &["g"],
        "hh" => &["h"],
        "jh" | "zh" => &["j"],
        "k" => &["k"],
        "l" | "r" => &["r"],
        "m" => &["m"],
        "n" => {
            if coda {
                &["N"]
            } else {
                &["n"]
            }
        }
        "ng" => &["N"],
        "p" => &["p"],
        "s" => &["s"],
        "sh" => &["sh"],
        "t" => &["t"],
        "th" => &["s"],
        "v" => {
            if katakana {
                &["b"]
            } else {
                &["v"]
            }
        }
        "w" => &["w"],
        "y" => &["y"],
        "z" => &["z"],
        _ => &[],
    };
    out.extend_from_slice(mapped);
    if katakana && coda && !is_vowel(phone) {
        let epenthetic = match phone {
            "t" | "d" => Some("o"),
            "ch" | "sh" | "jh" | "zh" => Some("i"),
            "b" | "p" | "k" | "g" | "f" | "v" | "s" | "z" | "th" | "dh" | "m" | "l" => Some("u"),
            _ => None,
        };
        if let Some(vowel) = epenthetic {
            out.push(vowel);
        }
    }
}

/// Up to 3 HuBERT v4 phoneme paths for a CMUDict word (compact English-sung
/// primary + katakana-English epenthetic alternate + secondary CMUDict variant).
/// Returns empty when OOV so callers fall back cleanly to rule-based G2P.
pub fn hubert_ways(word: &str) -> Vec<Vec<&'static str>> {
    let variants = arpabet_ways(word);
    if variants.is_empty() {
        return Vec::new();
    }
    let mut ways: Vec<Vec<&'static str>> = Vec::new();
    let mut push = |candidate: Vec<&'static str>| {
        if !candidate.is_empty() && !ways.contains(&candidate) && ways.len() < 3 {
            ways.push(candidate);
        }
    };
    for phones in &variants {
        let mut compact = Vec::with_capacity(phones.len() * 2);
        for (idx, &p) in phones.iter().enumerate() {
            push_hubert_phone(&mut compact, p, phones.get(idx + 1).copied(), false);
        }
        push(compact);
    }
    if let Some(primary) = variants.first() {
        let mut kata = Vec::with_capacity(primary.len() * 2);
        for (idx, &p) in primary.iter().enumerate() {
            push_hubert_phone(&mut kata, p, primary.get(idx + 1).copied(), true);
        }
        push(kata);
    }
    ways
}

/// Curated secondary poetic/lyric readings for common Japanese song homographs.
/// Never overrides primary contextual readings or manual user edits.
pub fn singing_alternates(written: &str) -> &'static [&'static str] {
    match written {
        "明日" => &["あす", "あした"],
        "永遠" => &["とわ", "えいえん"],
        "運命" => &["さだめ", "うんめい"],
        "私" => &["あたし", "わたし"],
        "瞬間" => &["とき", "しゅんかん"],
        "時間" => &["じかん", "とき"],
        "地球" => &["ほし", "ちきゅう"],
        "宇宙" => &["そら", "うちゅう"],
        "何" => &["なん", "なに"],
        "本当" => &["ほんとう", "ほんと"],
        "言葉" => &["ことば", "ことのは"],
        _ => &[],
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cmudict_table_is_sorted_and_uses_only_verified_tifa_phones() {
        let table = entries();
        assert!(table.len() >= 10_000);
        for pair in table.windows(2) {
            assert!(
                pair[0].0 < pair[1].0,
                "unsorted cmudict entries: {} vs {}",
                pair[0].0,
                pair[1].0
            );
        }
        for &(word, raw) in table {
            let ways = parse_variants(raw);
            assert!(!ways.is_empty(), "invalid phones for {word}");
            for way in ways {
                assert!(way.iter().copied().all(is_tifa_phone));
            }
        }
    }

    #[test]
    fn tifa_and_hubert_lookups_handle_common_lyric_words_and_variants() {
        assert_eq!(
            tifa_phones("hello").unwrap(),
            ["en/hh", "en/ah", "en/l", "en/ow"]
        );
        assert_eq!(
            tifa_phones("Future").unwrap(),
            ["en/f", "en/y", "en/uw", "en/ch", "en/er"]
        );
        assert!(tifa_phones("don't").is_some());
        assert!(tifa_phones("world's").is_some());
        assert!(tifa_phones("flyin'").is_some());
        assert!(tifa_phones("xyzzyq").is_none());

        let world = hubert_ways("world");
        assert!(world.len() >= 2);
        assert!(world.iter().any(|w| w == &["w", "a", "r", "d"]));
        assert!(world.iter().any(|w| w == &["w", "a", "r", "u", "d", "o"]));

        let live = hubert_ways("live");
        assert!(live.len() >= 2);
        assert!(live.iter().any(|w| w == &["r", "a", "i", "v"]));
        assert!(live.iter().any(|w| w == &["r", "i", "v"]));
    }

    #[test]
    fn singing_alternates_provide_secondary_lyric_homographs() {
        assert!(singing_alternates("明日").contains(&"あす"));
        assert!(singing_alternates("永遠").contains(&"とわ"));
        assert!(singing_alternates("運命").contains(&"さだめ"));
        assert!(singing_alternates("地球").contains(&"ほし"));
        assert!(singing_alternates("宇宙").contains(&"そら"));
        assert!(singing_alternates("普通の単語").is_empty());
    }
}
