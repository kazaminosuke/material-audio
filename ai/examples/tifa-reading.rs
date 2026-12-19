// SPDX-License-Identifier: GPL-3.0-or-later

//! Private stdin/stdout probe; never reads the player or the network.
#[allow(dead_code)]
#[path = "../src/english.rs"]
mod english;
#[allow(dead_code)]
#[path = "../src/kana.rs"]
mod kana;
#[allow(dead_code)]
#[path = "../src/reading.rs"]
mod reading;
#[allow(dead_code)]
#[path = "../src/tifa_reading.rs"]
mod tifa_reading;
use serde::Deserialize;
use serde_json::json;
use std::collections::HashMap;
use std::io::Read;

#[derive(Deserialize)]
#[serde(untagged)]
enum Entry {
    Plain(String),
    Special {
        text: String,
        overrides: Vec<tifa_reading::Override>,
    },
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut dictionary = HashMap::new();
    if let Some(path) = std::env::args_os().nth(1) {
        let mut tsv = String::new();
        std::fs::File::open(path)?
            .take(4_000_001)
            .read_to_string(&mut tsv)?;
        if tsv.len() > 4_000_000 {
            return Err("oversized dictionary".into());
        }
        for row in tsv.lines() {
            if let Some((word, symbols)) = row.split_once('\t') {
                let phones: Vec<_> = symbols
                    .split_ascii_whitespace()
                    .map(|p| format!("en/{p}"))
                    .collect();
                if (1..=64).contains(&phones.len()) && phones.iter().all(|p| p.len() <= 8) {
                    dictionary.insert(word.to_owned(), phones);
                }
            }
        }
    }
    let reader = reading::Reader::new()?;
    let mut bytes = Vec::new();
    std::io::stdin().take(1_048_577).read_to_end(&mut bytes)?;
    if bytes.len() > 1_048_576 {
        return Err("oversized input".into());
    }
    let items: Vec<Entry> = serde_json::from_slice(&bytes)?;
    if items.len() > 4096 {
        return Err("too many lines".into());
    }
    let results: Vec<_> = items
        .into_iter()
        .map(|item| {
            let (text, edits) = match item {
                Entry::Plain(line) => (line, vec![]),
                Entry::Special { text, overrides } => (text, overrides),
            };
            let value = if dictionary.is_empty() {
                tifa_reading::prepare_with_english(
                    &reader,
                    &text,
                    &edits,
                    english::tifa_phones_with_fallback,
                )
            } else {
                tifa_reading::prepare_with_english(&reader, &text, &edits, |word| {
                    dictionary.get(word).cloned()
                })
            };
            match value {
                Ok(v) => json!(v),
                Err(code) => json!({"error":code}),
            }
        })
        .collect();
    serde_json::to_writer(std::io::stdout(), &results)?;
    Ok(())
}
