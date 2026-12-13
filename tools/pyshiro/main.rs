// SPDX-License-Identifier: GPL-3.0-only
//! Offline boundary evaluator, not a speech recognizer. Accept no reference
//! timestamps, paths to recordings, network requests, or dynamic model code.
mod model;
#[allow(dead_code)]
#[path = "../../ai/src/sound.rs"]
mod sound;
use std::{
    fs::File,
    io::{self, BufRead, Read},
};

fn run() -> Result<(), &'static str> {
    let mut args = std::env::args_os().skip(1);
    let path = args.next().ok_or("usage: align MODEL.hsmm")?;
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
    let phones: Vec<_> = labels.split_ascii_whitespace().collect();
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
    for ms in model.align(&pcm, &phones)? {
        println!("{ms}");
    }
    Ok(())
}

fn main() {
    if let Err(message) = run() {
        eprintln!("{message}");
        std::process::exit(1);
    }
}
