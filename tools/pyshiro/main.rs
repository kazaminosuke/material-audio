// SPDX-License-Identifier: GPL-3.0-only
//! Offline boundary evaluator, not a speech recognizer. Accept no reference
//! timestamps, paths to recordings, network requests, or dynamic model code.
#[allow(dead_code)]
#[path = "../../ai/src/kana.rs"]
mod kana;
mod model;
#[allow(dead_code)]
#[path = "../../ai/src/sound.rs"]
mod sound;
use std::{
    fs::File,
    io::{self, BufRead, Read},
};

#[derive(Debug, PartialEq)]
struct Unit {
    line: usize,
    at: usize,
    length: usize,
    first: usize,
    end: usize,
}

struct Plan {
    phones: Vec<&'static str>,
    units: Vec<Unit>,
}

/// Reject a mixed/unsupported label instead of timing its Japanese fragment
/// against all the audio. Lines imply one pause, spaces only mark word gaps.
fn pronounce(text: &str) -> Result<Plan, &'static str> {
    let mut phones = vec!["pau"];
    let mut units = Vec::new();
    for (line, label) in text.split('|').enumerate() {
        let mut offset = 0;
        if label.trim().is_empty() {
            return Err("empty line");
        }
        for word in label.split(' ') {
            if !word.chars().all(kana::is_kana) {
                return Err("unsupported script");
            }
            let start = offset;
            for mora in kana::morae(word) {
                let first = phones.len();
                if !mora.onset.is_empty() {
                    phones.push(mora.onset);
                }
                phones.push(mora.vowel);
                let length = mora.kana.encode_utf16().count();
                units.push(Unit {
                    line,
                    at: offset,
                    length,
                    first,
                    end: phones.len(),
                });
                offset += length;
            }
            if offset - start != word.encode_utf16().count() {
                return Err("incomplete pronunciation");
            }
            offset += 1;
        }
        phones.push("pau");
    }
    Ok(Plan { phones, units })
}

fn run() -> Result<(), &'static str> {
    let mut args = std::env::args_os().skip(1);
    let first = args.next().ok_or("usage: align [--kana] MODEL.hsmm")?;
    let using_kana = first == "--kana";
    let path = if using_kana {
        args.next().ok_or("expected model")?
    } else {
        first
    };
    if args.next().is_some() {
        return Err("expected one checkpoint");
    }
    let mut binary = Vec::new();
    File::open(path)
        .map_err(|_| "cannot open model")?
        .take(model::BYTES as u64 + 1)
        .read_to_end(&mut binary)
        .map_err(|_| "reading model")?;
    let model = model::Model::parse(&binary)?;
    let mut input = io::stdin().lock();
    let mut labels = String::new();
    input
        .by_ref()
        .take(4096)
        .read_line(&mut labels)
        .map_err(|_| "reading phones")?;
    if !labels.ends_with('\n') {
        return Err("missing or excessive phone line");
    }
    let plan = if using_kana {
        Some(pronounce(labels.trim_end_matches(['\r', '\n']))?)
    } else {
        None
    };
    let phones: Vec<_> = match &plan {
        Some(p) => p.phones.clone(),
        None => labels.split_ascii_whitespace().collect(),
    };
    let mut bytes = Vec::new();
    input
        .take((2 * model::MAX_SAMPLES + 1) as u64)
        .read_to_end(&mut bytes)
        .map_err(|_| "reading audio")?;
    if !bytes.len().is_multiple_of(2) {
        return Err("invalid or excessive PCM");
    }
    let pcm: Vec<_> = bytes
        .chunks_exact(2)
        .map(|b| i16::from_le_bytes([b[0], b[1]]))
        .collect();
    let ends = model.align(&pcm, &phones)?;
    if let Some(p) = plan {
        for u in p.units {
            println!(
                "{} {} {} {} {}",
                u.line,
                u.at,
                u.length,
                ends[u.first - 1],
                ends[u.end - 1]
            );
        }
    } else {
        for ms in ends {
            println!("{ms}");
        }
    }
    Ok(())
}

fn main() {
    if let Err(message) = run() {
        eprintln!("{message}");
        std::process::exit(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn kana_no_reference_times() {
        let plan = pronounce("きゃ ん|おー").unwrap();
        assert_eq!(plan.phones, ["pau", "ky", "a", "N", "pau", "o", "o", "pau"]);
        assert_eq!(
            plan.units[1],
            Unit {
                line: 0,
                at: 3,
                length: 1,
                first: 3,
                end: 4
            }
        );
        assert_eq!(plan.units[2].at, 0);
        for label in ["aあ", "あ||い", "ーう", "未", "け\u{3099}"] {
            assert!(pronounce(label).is_err());
        }
    }
}
