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

/// Exact 40 Japanese phoneme symbols verified present under `ja/*` in TIFA 1.0-ST.
const TIFA_JA_PHONES: [&str; 40] = [
    "N", "a", "b", "by", "ch", "cl", "d", "dy", "e", "f", "g", "gw", "gy", "h", "hy", "i", "j",
    "k", "kw", "ky", "m", "my", "n", "ny", "o", "p", "py", "r", "ry", "s", "sh", "t", "ts", "ty",
    "u", "um", "v", "w", "y", "z",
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

fn is_tifa_ja_phone(phone: &str) -> bool {
    TIFA_JA_PHONES.binary_search(&phone).is_ok()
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

/// Japanese letter names for short uppercase acronyms (e.g. `AI`, `BPM`, `SOS`).
pub fn acronym_kana(text: &str) -> Option<String> {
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

/// Katakana-English `ja/*` TIFA pronunciation for a CMUDict word (e.g. `love`
/// -> `ja/r ja/a ja/b ja/u`), used as a singing alternate in mixed JP-EN lines.
pub fn tifa_katakana_phones(word: &str) -> Option<Vec<String>> {
    let primary = arpabet_ways(word).into_iter().next()?;
    let mut kata = Vec::with_capacity(primary.len() * 2);
    for (idx, &p) in primary.iter().enumerate() {
        push_hubert_phone(&mut kata, p, primary.get(idx + 1).copied(), true);
    }
    if !kata.is_empty() && kata.iter().copied().all(is_tifa_ja_phone) {
        Some(kata.into_iter().map(|p| format!("ja/{p}")).collect())
    } else {
        None
    }
}

/// Katakana-English romaji spelling for w2v-BERT on English words sung inside
/// Japanese lyrics (e.g. `world` -> `warudo`, `love` -> `rabu`).
pub fn katakana_romaji(word: &str) -> Option<String> {
    let primary = arpabet_ways(word).into_iter().next()?;
    let mut kata = Vec::with_capacity(primary.len() * 2);
    for (idx, &p) in primary.iter().enumerate() {
        push_hubert_phone(&mut kata, p, primary.get(idx + 1).copied(), true);
    }
    if kata.is_empty() {
        return None;
    }
    let mut out = String::new();
    for p in kata {
        out.push_str(if p == "N" { "n" } else { p });
    }
    (!out.is_empty()).then_some(out)
}

fn is_romaji_vowel(b: u8) -> bool {
    matches!(b, b'a' | b'i' | b'u' | b'e' | b'o')
}

fn romaji_vowel_str(b: u8) -> Option<&'static str> {
    Some(match b {
        b'a' => "a",
        b'i' => "i",
        b'u' => "u",
        b'e' => "e",
        b'o' => "o",
        _ => return None,
    })
}

/// Parse an ASCII word as Japanese Hepburn/Kunrei romaji into verified `ja/*`
/// TIFA phones (e.g. `kimi`, `miku`, `suki`, `sekai`, `teto`, `kafu`).
pub fn romaji_ja_phones(word: &str) -> Option<Vec<String>> {
    let plain = normalize(word);
    if plain.len() < 2 {
        return None;
    }
    let bytes = plain.as_bytes();
    let mut phones: Vec<&'static str> = Vec::with_capacity(bytes.len());
    let mut at = 0usize;
    let mut vowels = 0usize;
    while at < bytes.len() {
        let rest = &bytes[at..];
        if rest[0] == b'\'' {
            at += 1;
            continue;
        }
        if rest.len() >= 4
            && matches!(&[rest[0], rest[1], rest[2]], b"cch" | b"tch")
            && let Some(v) = romaji_vowel_str(rest[3])
        {
            phones.extend_from_slice(&["cl", "ch", v]);
            vowels += 1;
            at += 4;
            continue;
        }
        if rest.len() >= 3
            && let Some(v) = romaji_vowel_str(rest[2])
        {
            let onset = match &[rest[0], rest[1]] {
                b"sh" => Some("sh"),
                b"ch" => Some("ch"),
                b"ts" => Some("ts"),
                b"ky" if matches!(v, "a" | "u" | "o") => Some("ky"),
                b"gy" if matches!(v, "a" | "u" | "o") => Some("gy"),
                b"ny" if matches!(v, "a" | "u" | "o") => Some("ny"),
                b"hy" if matches!(v, "a" | "u" | "o") => Some("hy"),
                b"by" if matches!(v, "a" | "u" | "o") => Some("by"),
                b"py" if matches!(v, "a" | "u" | "o") => Some("py"),
                b"my" if matches!(v, "a" | "u" | "o") => Some("my"),
                b"ry" if matches!(v, "a" | "u" | "o") => Some("ry"),
                b"ty" if matches!(v, "a" | "u" | "o") => Some("ty"),
                b"dy" if matches!(v, "a" | "u" | "o") => Some("dy"),
                b"jy" | b"zy" if matches!(v, "a" | "u" | "o") => Some("j"),
                b"kw" if v == "a" => Some("kw"),
                b"gw" if v == "a" => Some("gw"),
                _ => None,
            };
            if let Some(onset) = onset {
                phones.push(onset);
                phones.push(v);
                vowels += 1;
                at += 3;
                continue;
            }
        }
        if rest.len() >= 2
            && rest[0] == rest[1]
            && matches!(
                rest[0],
                b'k' | b'g' | b's' | b'z' | b't' | b'd' | b'h' | b'b' | b'p' | b'r' | b'f' | b'j'
            )
        {
            phones.push("cl");
            at += 1;
            continue;
        }
        if rest.len() >= 2
            && let Some(v) = romaji_vowel_str(rest[1])
        {
            let pair: Option<&[&'static str]> = match (rest[0], v) {
                (b's', "i") => Some(&["sh", "i"]),
                (b't', "i") => Some(&["ch", "i"]),
                (b't', "u") => Some(&["ts", "u"]),
                (b'z' | b'j' | b'd', "i") => Some(&["j", "i"]),
                (b'd', "u") => Some(&["z", "u"]),
                (b'h', "u") => Some(&["f", "u"]),
                (b'k', _) => Some(&["k", v]),
                (b'g', _) => Some(&["g", v]),
                (b's', _) => Some(&["s", v]),
                (b'z', _) => Some(&["z", v]),
                (b't', _) => Some(&["t", v]),
                (b'd', _) => Some(&["d", v]),
                (b'n', _) => Some(&["n", v]),
                (b'h', _) => Some(&["h", v]),
                (b'b', _) => Some(&["b", v]),
                (b'p', _) => Some(&["p", v]),
                (b'm', _) => Some(&["m", v]),
                (b'r', _) => Some(&["r", v]),
                (b'f', _) => Some(&["f", v]),
                (b'j', _) => Some(&["j", v]),
                (b'y', "a" | "u" | "o") => Some(&["y", v]),
                (b'w', "a" | "i" | "e" | "o") => Some(&["w", v]),
                _ => None,
            };
            if let Some(pair) = pair {
                phones.extend_from_slice(pair);
                vowels += 1;
                at += 2;
                continue;
            }
        }
        if rest[0] == b'n' {
            if rest.get(1) == Some(&b'\'') {
                phones.push("N");
                at += 2;
                continue;
            }
            if !rest
                .get(1)
                .is_some_and(|&next| is_romaji_vowel(next) || next == b'y')
            {
                phones.push("N");
                at += 1;
                continue;
            }
        }
        if let Some(v) = romaji_vowel_str(rest[0]) {
            phones.push(v);
            vowels += 1;
            at += 1;
            continue;
        }
        return None;
    }
    if vowels == 0 || phones.is_empty() || !phones.iter().copied().all(is_tifa_ja_phone) {
        return None;
    }
    Some(phones.into_iter().map(|p| format!("ja/{p}")).collect())
}

fn is_ja_vowel(phone: &str) -> bool {
    matches!(phone, "a" | "i" | "u" | "e" | "o")
}

/// Rule-based English-to-`ja/*` fallback for OOV ASCII words in Vocaloid/J-Pop
/// lyrics (e.g. `vocaloid`, `overdrive`, `rewind`, `dystopia`, `cuz`, `aah`).
pub fn english_fallback_ja_phones(word: &str) -> Option<Vec<String>> {
    let plain = normalize(word);
    let stripped: String = plain.chars().filter(|c| *c != '\'').collect();
    if stripped.is_empty() {
        return None;
    }
    let preset: Option<&[&'static str]> = match stripped.as_str() {
        "cuz" | "cos" => Some(&["k", "a", "z", "u"]),
        "aah" | "aaah" | "ahhh" | "ahh" => Some(&["a"]),
        "ooh" | "oooh" | "oohh" => Some(&["u"]),
        "ohh" | "ohhh" => Some(&["o"]),
        "eeh" | "eeeh" => Some(&["e"]),
        "hmm" | "hmmm" | "mmm" => Some(&["N"]),
        "yeahh" => Some(&["y", "e", "a"]),
        _ => None,
    };
    let raw: Vec<&'static str> = if let Some(list) = preset {
        list.to_vec()
    } else {
        let letters: Vec<char> = stripped.chars().collect();
        let mut sounds: Vec<&'static str> = Vec::with_capacity(letters.len() * 2);
        let mut at = 0usize;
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
                ('t', Some('h')) => (2, &["s"]),
                ('p', Some('h')) => (2, &["f"]),
                ('c', Some('k')) => (2, &["k"]),
                ('w', Some('h')) => (2, &["w"]),
                ('n', Some('g')) => (2, &["N"]),
                ('g', Some('h')) => (2, &[]),
                ('e', Some('r')) => (2, &["a"]),
                ('e', Some('e' | 'a')) => (2, &["i"]),
                ('o', Some('o')) => (2, &["u"]),
                ('o', Some('u' | 'w')) => (2, &["a", "u"]),
                ('a', Some('i' | 'y')) => (2, &["e", "i"]),
                ('o', Some('i' | 'y')) => (2, &["o", "i"]),
                ('l', Some('l')) => (2, &["r"]),
                ('e', None) if letters.len() > 2 => (1, &[]),
                ('i', Some(_)) if at + 3 == letters.len() && letters[at + 2] == 'e' => {
                    (1, &["a", "i"])
                }
                ('y', None) if letters.len() <= 3 => (1, &["a", "i"]),
                ('y', None) => (1, &["i"]),
                ('y', Some(next)) if !matches!(next, 'a' | 'e' | 'i' | 'o' | 'u') => (1, &["i"]),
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
                ('u', _) => (1, &["u"]),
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
        let mut with_vowels: Vec<&'static str> = Vec::with_capacity(sounds.len() * 2);
        for (idx, &p) in sounds.iter().enumerate() {
            let next = sounds.get(idx + 1).copied();
            let coda = next.is_none_or(|n| !is_ja_vowel(n));
            if p == "n" && coda {
                with_vowels.push("N");
                continue;
            }
            with_vowels.push(p);
            if coda && !is_ja_vowel(p) && p != "N" {
                let epenthetic = match p {
                    "t" | "d" => Some("o"),
                    "ch" | "sh" | "j" => Some("i"),
                    "b" | "p" | "k" | "g" | "f" | "v" | "s" | "z" | "m" | "r" => Some("u"),
                    _ => None,
                };
                if let Some(vowel) = epenthetic {
                    with_vowels.push(vowel);
                }
            }
        }
        with_vowels
    };
    if raw.is_empty() || !raw.iter().copied().all(is_tifa_ja_phone) {
        return None;
    }
    Some(raw.into_iter().map(|p| format!("ja/{p}")).collect())
}

/// TIFA phones for an ASCII word: CMUDict `en/*` primary, falling back to
/// Hepburn/Kunrei romaji `ja/*` and rule-based English `ja/*` for OOV words.
pub fn tifa_phones_with_fallback(word: &str) -> Option<Vec<String>> {
    tifa_phones(word)
        .or_else(|| romaji_ja_phones(word))
        .or_else(|| english_fallback_ja_phones(word))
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
        "今日" => &["きょう", "いま"],
        "永遠" => &["とわ", "えいえん"],
        "運命" => &["さだめ", "うんめい"],
        "私" => &["あたし", "わたし", "わたくし"],
        "瞬間" => &["とき", "しゅんかん"],
        "時間" => &["じかん", "とき"],
        "時代" => &["とき", "じだい"],
        "刹那" => &["せつな", "とき"],
        "地球" => &["ほし", "ちきゅう"],
        "宇宙" => &["そら", "うちゅう", "せかい"],
        "世界" => &["せかい", "そら"],
        "空" => &["そら", "から", "くう"],
        "何" => &["なん", "なに"],
        "本当" => &["ほんとう", "ほんと"],
        "言葉" => &["ことば", "ことのは"],
        "行く" => &["ゆく", "いく"],
        "行こう" => &["ゆこう", "いこう"],
        "行って" => &["いって", "ゆって"],
        "言う" => &["ゆう", "いう"],
        "辛い" => &["つらい", "からい"],
        "零" => &["ぜろ", "れい"],
        "零れる" => &["こぼれる"],
        "零れ" => &["こぼれ"],
        "歪む" => &["ひずむ", "ゆがむ"],
        "歪んだ" => &["ひずんだ", "ゆがんだ"],
        "解く" => &["ほどく", "とく"],
        "未来" => &["あした", "みらい"],
        "現実" => &["りある", "げんじつ", "いま"],
        "心臓" => &["はーと", "しんぞう"],
        "心" => &["こころ", "はーと"],
        "人間" => &["ひと", "にんげん"],
        "紅" => &["くれない", "べに"],
        "傀儡" => &["くぐつ", "かいらい"],
        "貴方" => &["あなた"],
        "何処" => &["どこ", "いずこ"],
        "何時" => &["いつ", "なんじ"],
        "何故" => &["なぜ"],
        "此処" => &["ここ"],
        "其処" => &["そこ"],
        "彼方" => &["かなた"],
        "旋律" => &["めろでぃ", "せんりつ"],
        "音色" => &["ねいろ", "おんしょく"],
        "瞳" => &["ひとみ", "め"],
        "翼" => &["つばさ", "はね"],
        "羽" => &["はね", "つばさ"],
        "愛しい" => &["いとしい", "かなしい"],
        "寂しい" => &["さみしい", "さびしい"],
        "嗚呼" => &["ああ"],
        "全て" => &["すべて"],
        "一人" => &["ひとり", "いちにん"],
        "二人" => &["ふたり", "ににん"],
        "独り" => &["ひとり"],
        "光" => &["ひかり", "こう"],
        "痛み" => &["いたみ", "きず"],
        "記憶" => &["きおく", "おもいで"],
        "夜" => &["よる", "よ"],
        "理由" => &["わけ", "りゆう"],
        "意味" => &["いみ", "わけ"],
        "真実" => &["ほんとう", "しんじつ"],
        "感情" => &["こころ", "かんじょう"],
        "頬" => &["ほほ", "ほお"],
        "炎" => &["ほのお", "ひ"],
        "刃" => &["やいば", "は"],
        "扉" => &["とびら", "どあ"],
        "景色" => &["けしき", "せかい"],
        "色彩" => &["いろ", "しきさい"],
        "歌声" => &["うたごえ", "こえ"],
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
        assert!(singing_alternates("行く").contains(&"ゆく"));
        assert!(singing_alternates("零").contains(&"ぜろ"));
        assert!(singing_alternates("未来").contains(&"あした"));
        assert!(singing_alternates("現実").contains(&"りある"));
        assert!(singing_alternates("傀儡").contains(&"くぐつ"));
        assert!(singing_alternates("普通の単語").is_empty());
    }

    #[test]
    fn tifa_fallback_handles_oov_english_romaji_and_katakana_alternates() {
        for pair in TIFA_JA_PHONES.windows(2) {
            assert!(pair[0] < pair[1], "unsorted TIFA_JA_PHONES: {pair:?}");
        }
        assert_eq!(
            romaji_ja_phones("miku").unwrap(),
            ["ja/m", "ja/i", "ja/k", "ja/u"]
        );
        assert_eq!(
            romaji_ja_phones("sekai").unwrap(),
            ["ja/s", "ja/e", "ja/k", "ja/a", "ja/i"]
        );
        assert_eq!(
            romaji_ja_phones("zutto").unwrap(),
            ["ja/z", "ja/u", "ja/cl", "ja/t", "ja/o"]
        );
        assert!(romaji_ja_phones("vocaloid").is_none());
        for oov in [
            "vocaloid",
            "overdrive",
            "rewind",
            "dystopia",
            "melancholy",
            "cuz",
            "aah",
            "kimi",
            "teto",
        ] {
            let phones = tifa_phones_with_fallback(oov).unwrap();
            assert!(!phones.is_empty(), "{oov}");
            assert!(
                phones
                    .iter()
                    .all(|p| p.strip_prefix("ja/").is_some_and(is_tifa_ja_phone)),
                "{oov}: {phones:?}"
            );
        }
        assert_eq!(
            tifa_katakana_phones("love").unwrap(),
            ["ja/r", "ja/a", "ja/b", "ja/u"]
        );
        assert_eq!(katakana_romaji("world").unwrap(), "warudo");
        assert!(tifa_phones_with_fallback("日本語").is_none());
    }
}
