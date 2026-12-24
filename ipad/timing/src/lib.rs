// SPDX-License-Identifier: GPL-3.0-or-later
//! The PC helper's lyric timing (`ai/src`) as a library, so that an iPad runs
//! the very same reading, listening and laying out. The modules are compiled
//! from where they are: nothing of them is copied or changed here. Only the
//! models that RTen runs are reached, Japanese HuBERT and MMS; they need no
//! graphics card, no llama.cpp and no other process, which iPadOS would not
//! allow.
//!
//! The C interface is in `include/swiftify_timing.h`.

// What the PC uses of these modules and the iPad does not.
#[allow(dead_code)]
#[path = "../../../ai/src/english.rs"]
mod english;
#[allow(dead_code)]
#[path = "../../../ai/src/kana.rs"]
mod kana;
#[allow(dead_code)]
#[path = "../../../ai/src/lattice.rs"]
mod lattice;
#[allow(dead_code)]
#[path = "../../../ai/src/reading.rs"]
mod reading;
#[allow(dead_code)]
#[path = "../../../ai/src/scores.rs"]
mod scores;
#[allow(dead_code)]
#[path = "../../../ai/src/sound.rs"]
mod sound;
#[allow(dead_code)]
#[path = "../../../ai/src/speech.rs"]
mod speech;
#[allow(dead_code)]
#[path = "../../../ai/src/speech_cache.rs"]
mod speech_cache;
#[allow(dead_code)]
#[path = "../../../ai/src/spelling.rs"]
mod spelling;
#[allow(dead_code)]
#[path = "../../../ai/src/tifa_reading.rs"]
mod tifa_reading;
#[allow(dead_code)]
#[path = "../../../ai/src/timing.rs"]
mod timing;

mod capi;

use std::{
    panic::{AssertUnwindSafe, catch_unwind, resume_unwind},
    path::PathBuf,
    sync::{
        Mutex, PoisonError,
        atomic::{AtomicBool, Ordering},
    },
};

use serde::Deserialize;
use serde_json::{Value, json};

#[derive(Deserialize)]
struct TimingRequest {
    model: PathBuf,
    /// which one that is, by the PC's names; Japanese HuBERT when left out
    #[serde(rename = "modelId")]
    model_id: Option<String>,
    lines: Vec<String>,
    /// when each line starts by the lyrics' own account, in milliseconds
    known: Option<Vec<u32>>,
    #[serde(default)]
    threads: usize,
}

#[derive(Deserialize)]
struct LinesRequest {
    lines: Vec<String>,
}

/// The model and the dictionary, which the second look at a song uses again.
#[derive(Default)]
struct Engine {
    model: speech_cache::Cache,
    reader: Option<reading::Reader>,
}

impl Engine {
    fn reader(&mut self) -> Result<&reading::Reader, String> {
        if self.reader.is_none() {
            self.reader = Some(reading::Reader::new()?);
        }
        self.reader.as_ref().ok_or_else(|| "reader".to_owned())
    }
}

/// Unwinds out of the listening loop when its song is no longer wanted.
struct Stopped;

/// The work on one song. Dropping it gives all of its memory back.
#[derive(Default)]
pub struct Timing {
    cancelled: AtomicBool,
    engine: Mutex<Engine>,
}

impl Timing {
    /// Ends a run under way at its next 12 s of song, and any later one at once.
    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::Relaxed);
    }

    fn check(&self) -> Result<(), String> {
        if self.cancelled.load(Ordering::Relaxed) {
            return Err("cancelled".to_owned());
        }
        Ok(())
    }

    /// Runs timing (default / `"job":"timing"`), readings (`"job":"readings"`),
    /// or spelling (`"job":"spelling"`), returning the PC helper's JSON shape.
    pub fn run(&self, request: &str, pcm: &[i16], mut progress: impl FnMut(f32)) -> Result<Value, String> {
        let envelope: Value = serde_json::from_str(request).map_err(|_| "request".to_owned())?;
        let job = envelope
            .get("job")
            .and_then(Value::as_str)
            .unwrap_or("timing");
        match job {
            "readings" => {
                let request: LinesRequest = serde_json::from_value(envelope).map_err(|_| "request".to_owned())?;
                self.check()?;
                let mut engine = self.engine.lock().unwrap_or_else(PoisonError::into_inner);
                let reader = engine.reader()?;
                let lines = request
                    .lines
                    .iter()
                    .map(|line| Ok(json!({"romaji": reader.romaji(line)?, "ruby": reader.ruby(line)?})))
                    .collect::<Result<Vec<_>, String>>()?;
                Ok(json!({ "lines": lines }))
            }
            "spelling" => {
                let request: LinesRequest = serde_json::from_value(envelope).map_err(|_| "request".to_owned())?;
                self.check()?;
                let mut engine = self.engine.lock().unwrap_or_else(PoisonError::into_inner);
                let reader = engine.reader()?;
                let changes = spelling::changes(reader, &request.lines)?;
                Ok(json!({ "changes": changes }))
            }
            "timing" => {
                let request: TimingRequest = serde_json::from_value(envelope).map_err(|_| "request".to_owned())?;
                let voice = match request.model_id.as_deref() {
                    None | Some("hubert-ja") => speech::Voice::Hubert,
                    Some("mms-300m") => speech::Voice::Mms,
                    Some(_) => return Err("model: unknown timing model".to_owned()),
                };
                if pcm.len() > timing::LONGEST {
                    return Err("too-long".to_owned());
                }
                let threads = request.threads.clamp(1, 8);
                let mut engine = self.engine.lock().unwrap_or_else(PoisonError::into_inner);
                let work = || -> Result<Value, String> {
                    self.check()?;
                    progress(0.1);
                    let scores = speech::listen(
                        &mut engine.model,
                        &request.model,
                        voice,
                        pcm,
                        threads,
                        |part| {
                            if self.cancelled.load(Ordering::Relaxed) {
                                resume_unwind(Box::new(Stopped));
                            }
                            progress(0.1 + 0.85 * part);
                        },
                    )?;
                    // as on the PC: only the small model waits for the next song
                    if !engine.model.can_retain() {
                        engine.model = speech_cache::Cache::default();
                    }
                    let reader = engine.reader()?;
                    self.check()?;
                    let timed = timing::lay(reader, &scores, &request.lines, request.known.as_deref())?;
                    self.check()?;
                    let mut result = serde_json::to_value(timed).map_err(|error| error.to_string())?;
                    result["backend"] = json!("rten-cpu");
                    Ok(result)
                };
                match catch_unwind(AssertUnwindSafe(work)) {
                    Ok(result) => result,
                    Err(payload) => {
                        // whatever was half done is not used again
                        *engine = Engine::default();
                        Err(if payload.is::<Stopped>() { "cancelled" } else { "crashed" }.to_owned())
                    }
                }
            }
            _ => Err("request".to_owned()),
        }
    }
}

#[cfg(test)]
mod library {
    use super::*;

    fn request(model: &str, extra: Value) -> String {
        let mut request = json!({"model": model, "lines": ["君は"], "threads": 2});
        for (key, value) in extra.as_object().unwrap() {
            request[key] = value.clone();
        }
        request.to_string()
    }

    #[test]
    fn refuses_what_the_helper_refuses() {
        let timing = Timing::default();
        let run = |request: &str, samples: usize| timing.run(request, &vec![0; samples], |_| {}).unwrap_err();
        assert_eq!(run("{}", 16_000), "request");
        assert_eq!(run(&request("missing", json!({})), 100), "too-short");
        assert_eq!(run(&request("missing", json!({})), timing::LONGEST + 1), "too-long");
        for id in ["hubert-ja", "mms-300m", "w2v-bert-lyrics", "tifa-ja-st"] {
            let refused = run(&request("missing", json!({"modelId": id})), 16_000);
            assert!(refused.starts_with("model"), "{refused}");
            let known = matches!(id, "hubert-ja" | "mms-300m");
            assert_eq!(refused != "model: unknown timing model", known, "{id}");
        }
        assert!(run(&request("missing", json!({})), 16_000).starts_with("model"));
        timing.cancel();
        assert_eq!(run(&request("missing", json!({})), 16_000), "cancelled");
    }

    #[test]
    fn readings_and_spelling_match_pc_helper() {
        let timing = Timing::default();
        let readings = timing
            .run(
                &json!({"job": "readings", "lines": ["君は空へ", "夜空に輝く星", "Only English"]}).to_string(),
                &[],
                |_| {},
            )
            .unwrap();
        let lines = readings["lines"].as_array().unwrap();
        assert_eq!(lines.len(), 3);
        assert_eq!(lines[0]["romaji"].as_str(), Some("kimi wa sora e"));
        assert!(!lines[1]["ruby"].as_array().unwrap().is_empty());
        assert_eq!(lines[2]["romaji"].as_str(), Some(""));

        let spelling = timing
            .run(
                &json!({"job": "spelling", "lines": ["君を爱してる", "夢が叶うまで"]}).to_string(),
                &[],
                |_| {},
            )
            .unwrap();
        let changes = spelling["changes"].as_array().unwrap();
        assert_eq!(changes.len(), 1);
        assert_eq!(changes[0]["line"].as_u64(), Some(0));
        assert_eq!(changes[0]["text"].as_str(), Some("君を愛してる"));
    }

    /// With SWIFTIFY_TIMING_MODEL (a file the app downloads),
    /// SWIFTIFY_TIMING_PCM (16 kHz mono s16le) and SWIFTIFY_TIMING_REQUEST
    /// (JSON `lines`, optional `known` and `modelId`): prints what the PC helper
    /// would say, for comparing the two, how long it took and, on Linux, the
    /// most memory the process has had by then.
    #[test]
    #[ignore = "needs a model and a song"]
    fn times_a_song() {
        let env = |name: &str| std::env::var(name).unwrap_or_else(|_| panic!("{name} is not set"));
        let pcm: Vec<i16> = std::fs::read(env("SWIFTIFY_TIMING_PCM")).unwrap()
            .chunks_exact(2).map(|pair| i16::from_le_bytes([pair[0], pair[1]])).collect();
        let mut asked: Value = serde_json::from_str(&std::fs::read_to_string(env("SWIFTIFY_TIMING_REQUEST")).unwrap()).unwrap();
        asked["model"] = json!(env("SWIFTIFY_TIMING_MODEL"));
        asked["threads"] = json!(3);
        let timing = Timing::default();
        let mut last = 0.0;
        let began = std::time::Instant::now();
        let result = timing.run(&asked.to_string(), &pcm, |value| {
            assert!(value >= last);
            last = value;
        }).unwrap();
        println!("TIMED {result}");
        let peak = std::fs::read_to_string("/proc/self/status").unwrap_or_default();
        let peak = peak.lines().find(|line| line.starts_with("VmHWM")).unwrap_or("VmHWM: unknown").to_owned();
        println!("TOOK {:.1} s for {:.1} s of song, {peak}", began.elapsed().as_secs_f64(), pcm.len() as f64 / 16_000.0);
        // stopped part way, it says so and can be asked nothing more
        let mut seen = 0;
        let stopped = timing.run(&asked.to_string(), &pcm, |_| {
            seen += 1;
            if seen == 2 { timing.cancel() }
        });
        assert_eq!(stopped.unwrap_err(), "cancelled");
        assert!(seen <= 3, "{seen}");
    }
}
