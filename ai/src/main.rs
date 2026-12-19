// SPDX-License-Identifier: GPL-3.0-or-later

//! Swiftify's helper for what is worked out by machine learning, all of it on
//! this computer: when lyrics are sung, how they are read, and what they mean
//! in another language. It is started when first needed and stopped when no
//! longer, so that the player carries none of it.
//!
//! Requests come in on standard input, a JSON object to a line, and what comes
//! of them goes out on standard output the same way. A request with "samples"
//! is followed by that many 16-bit little-endian mono samples at 16 kHz.

mod cards;
mod ear;
mod english;
mod kana;
mod language;
mod lattice;
mod reading;
mod scores;
mod sound;
mod speech;
mod speech_cache;
mod spelling;
mod tifa;
mod tifa_reading;
mod timing;

use std::{
    io::{self, BufRead, Read, Write},
    path::PathBuf,
};

use serde::Deserialize;
use serde_json::{Value, json};

use reading::Reader;

#[derive(Deserialize)]
struct Request {
    #[serde(default)]
    id: u64,
    #[serde(default)]
    threads: usize,
    #[serde(flatten)]
    job: Job,
}

#[derive(Deserialize)]
#[serde(tag = "job", rename_all = "lowercase")]
enum Job {
    /// what this helper can do here
    About,
    /// The controller abandoned the remainder of a lookahead batch.
    Release,
    /// when each word of `lines` is sung in the song that follows
    Timing {
        model: PathBuf,
        // Older clients only send the w2v-BERT data file.
        #[serde(rename = "modelId")]
        model_id: Option<String>,
        /// Only for a prepared, adjacent HuBERT lookahead job.
        #[serde(default, rename = "retainModel")]
        retain_model: bool,
        /// Optional second-pass Japanese singing model, explicitly selected.
        refiner: Option<PathBuf>,
        #[serde(default)]
        details: bool,
        #[serde(default)]
        device: cards::Device,
        lines: Vec<String>,
        /// when each line starts by the lyrics' own account, in milliseconds
        known: Option<Vec<u32>>,
        samples: usize,
    },
    /// the romaji and furigana of `lines`
    Readings { lines: Vec<String> },
    /// which of `lines` are spelled with Chinese forms of kanji
    Spelling { lines: Vec<String> },
    /// `lines` in the language `to`
    Translate {
        model: PathBuf,
        device: cards::Device,
        lines: Vec<String>,
        to: String,
    },
}

struct Helper {
    reader: Option<Reader>,
    engine: Option<language::Engine>,
    ear: Option<ear::Ear>,
    speech: speech_cache::Cache,
    tifa: tifa::Pool,
}

impl Helper {
    fn reader(&mut self) -> Result<&Reader, String> {
        if self.reader.is_none() {
            self.reader = Some(Reader::new()?);
        }
        self.reader.as_ref().ok_or_else(|| "reader".to_owned())
    }

    fn engine(&mut self) -> Result<&mut language::Engine, String> {
        if self.engine.is_none() {
            self.engine = Some(language::Engine::new()?);
        }
        self.engine.as_mut().ok_or_else(|| "engine".to_owned())
    }

    fn run(&mut self, request: Request, input: &mut impl Read) -> Result<Value, String> {
        let id = request.id;
        let threads = match request.threads {
            0 => std::thread::available_parallelism()
                .map_or(2, |count| (count.get() / 2).clamp(1, 6)),
            count => count.min(64),
        };
        // Reap any idle-expired or over-RSS singing worker on every request.
        self.tifa.reap_if_stale();
        // Every other job, including Release, drops the previous speech
        // model before allocating anything. Errors also end the batch.
        let mut warm = std::mem::take(&mut self.speech);
        if !matches!(&request.job, Job::Timing { model_id: Some(id), .. } if id == "hubert-ja") {
            warm = speech_cache::Cache::default();
        }
        match request.job {
            Job::About => self.about(),
            Job::Release => {
                self.tifa.clear();
                Ok(json!({}))
            }
            Job::Timing {
                model,
                model_id,
                retain_model,
                refiner,
                details,
                device,
                lines,
                known,
                samples,
            } => {
                if samples > timing::LONGEST {
                    // The samples still follow the request, so read past
                    // them or they would be taken for the next requests.
                    skip(input, samples)?;
                    return Err("too-long".into());
                }
                let mut pcm = Vec::with_capacity(samples);
                let mut chunk = [0u8; 32 * 1024];
                let mut remaining = samples * 2;
                while remaining > 0 {
                    let take = remaining.min(chunk.len());
                    input
                        .read_exact(&mut chunk[..take])
                        .map_err(|error| error.to_string())?;
                    pcm.extend(
                        chunk[..take]
                            .as_chunks::<2>()
                            .0
                            .iter()
                            .map(|pair| i16::from_le_bytes(*pair)),
                    );
                    remaining -= take;
                }
                // Release translation weights before timing so a 5 GiB GGUF
                // model cannot starve w2v-BERT VRAM on an 8 GiB GPU.
                if let Some(engine) = &mut self.engine {
                    engine.unload();
                }
                let speech = match model_id.as_deref() {
                    None | Some("w2v-bert-lyrics" | "tifa-ja-st") => None,
                    Some("hubert-ja") => Some(speech::Voice::Hubert),
                    Some("mms-300m") => Some(speech::Voice::Mms),
                    Some(_) => return Err("model: unknown timing model".into()),
                };
                let singing = model_id.as_deref() == Some("tifa-ja-st")
                    || (speech == Some(speech::Voice::Hubert) && refiner.is_some());
                let share = if singing { 0.65 } else { 0.85 };
                let progress = |part: f32| say(&json!({"id": id, "progress": 0.1 + share * part}));
                let (scores, backend, fallback) = if let Some(voice) = speech {
                    // A direct GPU request is not permission to use a CPU-only
                    // engine. The app identifies these models explicitly as CPU.
                    if device == cards::Device::Gpu {
                        return Err("no-gpu".into());
                    }
                    self.ear = None;
                    if !singing {
                        self.tifa.clear();
                    }
                    say(&json!({"id": id, "progress": 0.1, "device": null}));
                    let scores = speech::listen(&mut warm, &model, voice, &pcm, threads, progress)?;
                    if !retain_model || voice != speech::Voice::Hubert || !warm.can_retain() {
                        warm = speech_cache::Cache::default();
                    }
                    (scores, "rten-cpu", None)
                } else {
                    let retained = self
                        .ear
                        .take()
                        .and_then(|mut ear| ear.reuse(&model, device, threads).then_some(ear));
                    let ear = match retained {
                        Some(ear) => ear,
                        None => {
                            if device == cards::Device::Cpu {
                                self.tifa.clear();
                            }
                            ear::Ear::load(&model, device, threads)?
                        }
                    };
                    say(
                        &json!({"id": id, "progress": 0.1, "device": ear.card, "fallback": ear.fallback}),
                    );
                    let (ear, scores) = ear.listen(&pcm, threads, progress)?;
                    let backend = ear.backend_name();
                    let fallback = match ear.fallback {
                        Some("no-gpu")
                            if cfg!(all(target_os = "linux", not(feature = "vulkan"))) =>
                        {
                            Some("no-vulkan")
                        }
                        reason => reason,
                    };
                    say(
                        &json!({"id": id, "progress": 0.1 + share, "device": ear.card, "fallback": fallback}),
                    );
                    self.ear = Some(ear);
                    (scores, backend, fallback)
                };
                let mut timed = timing::lay(self.reader()?, &scores, &lines, known.as_deref())?;
                drop(scores);
                let mut diagnostics = None;
                if singing && (known.is_none() || timed.anchored || timed.confidence >= 0.3) {
                    // On CPU, drop the coarse weights before spawning the CPU-only
                    // second pass to keep peak RAM bounded. On GPU, the coarse
                    // weights live in VRAM while TIFA runs on CPU, so keeping
                    // both `self.ear` and `self.tifa` warm avoids reloads across
                    // sequential lookahead tracks and rechecks.
                    let ear_on_cpu = self.ear.as_ref().is_some_and(|ear| ear.card.is_none());
                    if ear_on_cpu {
                        self.ear = None;
                    }
                    let update =
                        |part: f32| say(&json!({"id": id, "progress": 0.75 + 0.20 * part}));
                    if self.reader.is_none() {
                        self.reader = Some(Reader::new()?);
                    }
                    let reader = self.reader.as_ref().ok_or_else(|| "reader".to_owned())?;
                    diagnostics = Some(tifa::apply(
                        reader,
                        &mut self.tifa,
                        &lines,
                        &mut timed,
                        &pcm,
                        tifa::Options {
                            archive: refiner.as_deref(),
                            threads,
                            details,
                        },
                        update,
                    ));
                    if ear_on_cpu {
                        self.tifa.clear();
                    }
                }
                let mut result = serde_json::to_value(timed).map_err(|error| error.to_string())?;
                if warm.can_retain() {
                    self.speech = warm;
                    result["retainedModel"] = json!(true);
                }
                // Report only an engine that actually processed the audio.
                result["backend"] = json!(backend);
                if let Some(reason) = fallback {
                    result["fallback"] = json!(reason);
                }
                if let Some(info) = diagnostics {
                    result["tifa"] = info;
                }
                Ok(result)
            }
            Job::Readings { lines } => {
                let reader = self.reader()?;
                let lines = lines
                    .iter()
                    .map(|line| {
                        Ok(json!({"romaji": reader.romaji(line)?, "ruby": reader.ruby(line)?}))
                    })
                    .collect::<Result<Vec<_>, String>>()?;
                Ok(json!({ "lines": lines }))
            }
            Job::Spelling { lines } => {
                let changes = spelling::changes(self.reader()?, &lines)?;
                Ok(json!({ "changes": changes }))
            }
            Job::Translate {
                model,
                device,
                lines,
                to,
            } => {
                // Release timing weights before loading a translation LLM.
                self.ear = None;
                self.tifa.clear();
                let engine = self.engine()?;
                let card = engine.load(&model, device)?;
                say(&json!({"id": id, "progress": 0.0, "device": card}));
                let total = lines.len().max(1);
                let speed = engine.translate(&lines, &to, threads as i32, |index, text| {
                    say(&json!({"id": id, "line": index, "text": text, "progress": (index + 1) as f32 / total as f32}));
                })?;
                serde_json::to_value(speed).map_err(|error| error.to_string())
            }
        }
    }

    fn about(&self) -> Result<Value, String> {
        cards::hush();
        Ok(json!({ "gpus": cards::cards(), "vulkan": cfg!(feature = "vulkan") }))
    }
}

fn say(value: &Value) {
    let mut output = io::stdout().lock();
    // nobody left to tell: the app has gone
    if writeln!(output, "{value}")
        .and_then(|()| output.flush())
        .is_err()
    {
        std::process::exit(0);
    }
}

/// Reads and drops `samples` 16-bit samples from the request stream.
fn skip(input: &mut impl Read, samples: usize) -> Result<(), String> {
    let bytes = u64::try_from(samples).unwrap_or(u64::MAX).saturating_mul(2);
    let skipped =
        io::copy(&mut input.take(bytes), &mut io::sink()).map_err(|error| error.to_string())?;
    if skipped == bytes {
        Ok(())
    } else {
        Err("input ended".into())
    }
}

fn main() {
    if let Some(mode @ ("--probe-vulkan" | "--probe-cpu")) = std::env::args().nth(1).as_deref() {
        if let Err(error) = ear::probe_backend(mode == "--probe-vulkan") {
            eprintln!("{mode}: {error}");
            std::process::exit(1);
        }
        println!("{mode} ok");
        return;
    }
    // the music comes first
    #[cfg(unix)]
    unsafe {
        libc::setpriority(libc::PRIO_PROCESS, 0, 10);
    }
    let mut helper = Helper {
        reader: None,
        engine: None,
        ear: None,
        speech: speech_cache::Cache::default(),
        tifa: tifa::Pool::default(),
    };
    let mut input = io::stdin().lock();
    let mut line = String::new();
    loop {
        line.clear();
        match input.read_line(&mut line) {
            Ok(0) | Err(_) => return,
            Ok(_) => {}
        }
        if line.trim().is_empty() {
            continue;
        }
        match serde_json::from_str::<Request>(&line) {
            Ok(request) => {
                let id = request.id;
                match helper.run(request, &mut input) {
                    Ok(result) => say(&json!({"id": id, "result": result})),
                    Err(error) => say(&json!({"id": id, "error": error})),
                }
            }
            Err(error) => {
                // A request that names samples is followed by them even when
                // the rest of it cannot be read; skip them to stay in step.
                let reply = |id: u64| say(&json!({"id": id, "error": format!("request: {error}")}));
                let loose = serde_json::from_str::<Value>(&line).ok();
                let id = loose
                    .as_ref()
                    .and_then(|value| value["id"].as_u64())
                    .unwrap_or(0);
                let samples = loose.as_ref().and_then(|value| value["samples"].as_u64());
                if let Some(samples) = samples
                    && skip(&mut input, usize::try_from(samples).unwrap_or(usize::MAX)).is_err()
                {
                    reply(id);
                    return;
                }
                reply(id);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_refused_timing_request_still_reads_past_its_samples() {
        let samples = timing::LONGEST + 1;
        let mut stream = vec![0u8; samples * 2];
        stream.extend_from_slice(b"{\"id\":2,\"job\":\"release\"}\n");
        let mut input = io::Cursor::new(stream);
        let mut helper = Helper {
            reader: None,
            engine: None,
            ear: None,
            speech: speech_cache::Cache::default(),
            tifa: tifa::Pool::default(),
        };
        let request = serde_json::from_value::<Request>(json!({
            "id": 1, "job": "timing", "model": "m", "lines": ["a"], "samples": samples,
        }))
        .unwrap();
        assert_eq!(helper.run(request, &mut input).unwrap_err(), "too-long");
        let mut next = String::new();
        input.read_line(&mut next).unwrap();
        assert_eq!(next, "{\"id\":2,\"job\":\"release\"}\n");
    }

    #[test]
    fn skipping_samples_reports_a_short_stream() {
        let mut input = io::Cursor::new(vec![0u8; 6]);
        assert!(skip(&mut input, 2).is_ok());
        assert_eq!(input.position(), 4);
        assert!(skip(&mut input, 2).is_err());
    }
}
