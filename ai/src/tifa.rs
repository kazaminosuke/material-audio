// SPDX-License-Identifier: GPL-3.0-or-later
//! Optional, second-pass Japanese singing boundaries. Treat the music
//! alignment as immutable evidence: never feed a refined clock back into
//! planning the next clip. No result from a failed worker is committed.

#[cfg(target_os = "linux")]
mod worker;
#[cfg(target_os = "linux")]
pub use worker::Pool;

#[cfg(not(target_os = "linux"))]
#[derive(Default)]
pub struct Pool;

#[cfg(not(target_os = "linux"))]
impl Pool {
    pub fn clear(&mut self) {}
    pub fn reap_if_stale(&mut self) {}
}

use crate::{
    kana::{is_kana, is_kanji},
    reading::Reader,
    tifa_reading::{self, Prepared, Range},
    timing::{Timed, TimedLine, TimedWord},
};
use serde_json::{Value, json};
use std::path::Path;

const PAD: u32 = 700;
const WINDOW: u32 = 30_000;
const PHONES: usize = 512;
const MAX_LINES: usize = 512;
const MAX_WINDOWS: usize = 128;
const MAX_ALT_RETRIES: usize = 16;
const MIN_COARSE_CONF: f32 = 0.30;
// Same noticeable-change threshold as the preview in LyricsTools.
const NOTICEABLE: u32 = 120;

fn base_end(line: &TimedLine) -> u32 {
    if line.raw_end > line.start {
        line.raw_end
    } else {
        line.end
    }
}

#[derive(Debug, Clone, Copy)]
struct Span {
    start: u32,
    end: u32,
    mean: f32,
}

#[derive(Debug, PartialEq)]
struct Window {
    first: usize,
    after: usize,
    start: u32,
    end: u32,
}

fn plan(lines: &[TimedLine], counts: &[usize], duration: u32) -> Vec<Window> {
    let mut result = Vec::new();
    let mut i = 0;
    while i < lines.len() && result.len() < MAX_WINDOWS {
        let start = lines[i].start.saturating_sub(PAD);
        let mut end = start;
        let mut phones = 0;
        let mut after = i;
        while after < lines.len() {
            let line = &lines[after];
            let count = counts[after];
            let next = line.end.saturating_add(PAD).min(duration);
            if count == 0
                || phones + count > PHONES
                || !line.heard
                || line.confidence < MIN_COARSE_CONF
                || line.words.is_empty()
                || line.start >= line.end
                || line.end > duration
                || next.saturating_sub(start) > WINDOW
                || (after > i
                    && (line.start <= lines[after - 1].start
                        || line.end < lines[after - 1].end
                        || line.start > end + 1800))
            {
                break;
            }
            phones += count;
            end = next;
            after += 1;
        }
        if after > i && end - start >= 100 && (end - start) as usize >= phones * 10 {
            result.push(Window {
                first: i,
                after,
                start,
                end,
            });
        }
        // Overlap by a complete occurrence, not by matching lyric strings.
        // Never run a final singleton twice or get stuck at an invalid row.
        let shares = after < lines.len()
            && after >= i + 2
            && counts[after] != 0
            && counts[after] + counts[after - 1] <= PHONES
            && lines[after].start <= end + 1800
            && lines[after]
                .end
                .saturating_add(PAD)
                .saturating_sub(lines[after - 1].start.saturating_sub(PAD))
                <= WINDOW;
        i = if shares { after - 1 } else { after.max(i + 1) };
    }
    result
}

fn project(ranges: &[Range], spans: &[Span]) -> Vec<TimedWord> {
    ranges
        .iter()
        .map(|r| TimedWord {
            at: r.at,
            length: r.length,
            start: spans[r.first].start,
            end: spans[r.after - 1].end,
        })
        .collect()
}

struct Candidate {
    line: TimedLine,
    clarity: f32,
    detail: Value,
}

fn candidate(
    coarse: &TimedLine,
    reading: &Prepared,
    spans: &[Span],
    details: bool,
) -> Option<Candidate> {
    let first = spans.first()?;
    let clarity = spans.iter().map(|s| s.mean).sum::<f32>() / spans.len() as f32;
    let weak_phones = spans.iter().filter(|s| s.mean < 0.08).count();
    let strong_tifa_onset =
        clarity >= 0.45 && first.mean >= 0.25 && weak_phones * 10 <= spans.len();
    // Keep TIFA's sharper 10 ms singing onset whenever TIFA has strong onset
    // clarity; only pin back to coarse.start when w2v is confident AND TIFA's
    // initial phone is weak/ambiguous.
    let mut anchored;
    let spans = if coarse.confidence >= crate::timing::CLEAR && !strong_tifa_onset {
        if first.start.abs_diff(coarse.start) > NOTICEABLE
            || first.end.saturating_sub(coarse.start) < 10
        {
            return None;
        }
        anchored = spans.to_vec();
        anchored[0].start = coarse.start;
        &anchored[..]
    } else {
        spans
    };
    let start = spans.first()?.start;
    let end = spans.last()?.end;
    // Forced paths can exist even over rests. Similarity isn't a calibrated
    // confidence. Require acoustic support AND coarse clock agreement; keep
    // the whole original row when a middle word or terminal vowel drifts.
    // Do not enforce a blanket 250 ms veto when TIFA has strong, clean acoustic
    // support across the line (common on UTAU/Vocaloid), and avoid any hard
    // coarse-confidence cliff between Pass 1 and Pass 2.
    let start_limit = if clarity >= 0.50
        && spans.first().is_some_and(|s| s.mean >= 0.25)
        && weak_phones * 10 <= spans.len()
    {
        520
    } else {
        250
    };
    if !coarse.heard
        || coarse.confidence < MIN_COARSE_CONF
        || start.abs_diff(coarse.start) > start_limit
        || end < base_end(coarse).saturating_sub(900)
        || end > coarse.end.saturating_add(900)
        || end.saturating_sub(start) < 60
        || !clarity.is_finite()
        || clarity < 0.35
        || spans
            .iter()
            .any(|s| s.end <= s.start || s.end - s.start > 3200)
        || weak_phones * 5 > spans.len()
        || spans
            .windows(2)
            .any(|w| w[0].end > w[1].start || w[1].start - w[0].end > 2000)
    {
        return None;
    }
    // Preserve exact kana/mora resolution where available and whole grapheme
    // ranges elsewhere. A dictionary reading does not locate individual kanji.
    let mut units = Vec::new();
    for word in &reading.words {
        let exact = reading
            .morae
            .iter()
            .filter(|m| m.first >= word.first && m.after <= word.after);
        let before = units.len();
        units.extend(exact.cloned());
        if units.len() == before {
            units.push(word.clone());
        }
    }
    let words = project(&units, spans);
    let word_limit = start_limit + 150;
    for word in &words {
        if let Some(base) = coarse.words.iter().find(|w| w.at == word.at)
            && word.start.abs_diff(base.start) > word_limit
        {
            return None;
        }
    }
    let detail = if details {
        json!({
            "spans": spans.iter().map(|s| [s.start, s.end]).collect::<Vec<_>>(),
            "morae":project(&reading.morae, spans),
            "words":project(&reading.words, spans),
        })
    } else {
        Value::Null
    };
    Some(Candidate {
        line: TimedLine {
            start,
            end,
            clarity: Some(clarity),
            words,
            ..coarse.clone()
        },
        clarity,
        detail,
    })
}

fn reconcile(left: Option<Candidate>, right: Option<Candidate>) -> Option<Candidate> {
    let (a, b) = (left?, right?);
    if a.line.words.len() != b.line.words.len()
        || a.line
            .words
            .iter()
            .zip(&b.line.words)
            .any(|(a, b)| a.start.abs_diff(b.start) > 120 || a.end.abs_diff(b.end) > 120)
    {
        return None;
    }
    Some(if a.clarity >= b.clarity { a } else { b })
}

// Reject digital silence and very low-level noise before forced alignment.
// An existing acoustic path by itself is not evidence for the supplied phones.
fn audible(samples: &[i16]) -> bool {
    let power: i64 = samples.iter().map(|s| i64::from(*s).pow(2)).sum();
    power > 64 * samples.len() as i64
}

fn refine(
    coarse: &mut [TimedLine],
    readings: &[Option<Prepared>],
    alt_readings: &[Vec<Prepared>],
    audio: &[i16],
    details: bool,
    mut infer: impl FnMut(&[i16], &[&str]) -> std::io::Result<Vec<Span>>,
    progress: impl Fn(f32),
) -> std::io::Result<Value> {
    let duration = (audio.len() / 16) as u32;
    let counts: Vec<_> = readings
        .iter()
        .map(|r| r.as_ref().map_or(0, |r| r.phones.len()))
        .collect();
    let windows = plan(coarse, &counts, duration);
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(180);
    let mut chosen: Vec<Option<Candidate>> = (0..coarse.len()).map(|_| None).collect();
    let mut seen = vec![false; coarse.len()];
    for (n, w) in windows.iter().enumerate() {
        let names: Vec<_> = readings[w.first..w.after]
            .iter()
            .flatten()
            .flat_map(|r| r.phones.iter().map(String::as_str))
            .collect();
        let samples = &audio[16 * w.start as usize..16 * w.end as usize];
        if std::time::Instant::now() >= deadline {
            return Err(std::io::ErrorKind::TimedOut.into());
        }
        if audible(samples) {
            let mut spans = infer(samples, &names)?;
            if spans.len() != names.len() {
                return Err(std::io::ErrorKind::InvalidData.into());
            }
            for span in &mut spans {
                span.start += w.start;
                span.end += w.start;
            }
            let mut cursor = 0;
            for i in w.first..w.after {
                let reading = readings[i]
                    .as_ref()
                    .ok_or(std::io::ErrorKind::InvalidData)?;
                let next = cursor + counts[i];
                let found =
                    candidate(&coarse[i], reading, &spans[cursor..next], details).filter(|c| {
                        audible(&audio[16 * c.line.start as usize..16 * c.line.end as usize])
                    });
                chosen[i] = if seen[i] {
                    reconcile(chosen[i].take(), found)
                } else {
                    found
                };
                seen[i] = true;
                cursor = next;
            }
        }
        progress((n + 1) as f32 / windows.len() as f32);
    }
    // Bounded single-line retry using Stage-1 winning reading hints and
    // tifa_reading alternatives (homographs, katakana-English) on missed or
    // low-clarity lines only.
    let mut alt_tries = 0usize;
    for i in 0..coarse.len() {
        if alt_tries >= MAX_ALT_RETRIES {
            break;
        }
        let Some(alts) = alt_readings.get(i).filter(|list| !list.is_empty()) else {
            continue;
        };
        if chosen[i].as_ref().is_some_and(|c| c.clarity >= 0.55) {
            continue;
        }
        if !coarse[i].heard
            || coarse[i].confidence < MIN_COARSE_CONF
            || coarse[i].words.is_empty()
            || coarse[i].start >= coarse[i].end
            || coarse[i].end > duration
        {
            continue;
        }
        let w_start = coarse[i].start.saturating_sub(PAD);
        let w_end = coarse[i].end.saturating_add(PAD).min(duration);
        let clip_ms = w_end.saturating_sub(w_start);
        if !(100..=WINDOW).contains(&clip_ms) {
            continue;
        }
        let samples = &audio[16 * w_start as usize..16 * w_end as usize];
        if !audible(samples) {
            continue;
        }
        for alt in alts {
            if alt_tries >= MAX_ALT_RETRIES {
                break;
            }
            if alt.phones.is_empty()
                || alt.phones.len() > PHONES
                || (clip_ms as usize) < alt.phones.len() * 10
            {
                continue;
            }
            if std::time::Instant::now() >= deadline {
                return Err(std::io::ErrorKind::TimedOut.into());
            }
            alt_tries += 1;
            let names: Vec<&str> = alt.phones.iter().map(String::as_str).collect();
            let mut spans = infer(samples, &names)?;
            if spans.len() != names.len() {
                return Err(std::io::ErrorKind::InvalidData.into());
            }
            for span in &mut spans {
                span.start += w_start;
                span.end += w_start;
            }
            let found = candidate(&coarse[i], alt, &spans, details)
                .filter(|c| audible(&audio[16 * c.line.start as usize..16 * c.line.end as usize]));
            if let Some(alt_cand) = found {
                let better = match &chosen[i] {
                    None => alt_cand.clarity >= 0.45,
                    Some(cur) => alt_cand.clarity > cur.clarity + 0.05,
                };
                if better {
                    let clear = alt_cand.clarity >= 0.65;
                    chosen[i] = Some(alt_cand);
                    if clear {
                        break;
                    }
                }
            }
        }
    }
    // Right-to-left feasibility pass: check each refined line's end against its
    // successor's accepted start (not the stale unrefined coarse successor).
    let mut feasible = vec![false; chosen.len()];
    let mut next_start = u32::MAX;
    for i in (0..chosen.len()).rev() {
        if let Some(found) = &chosen[i]
            && found.line.end <= next_start
        {
            feasible[i] = true;
            next_start = found.line.start;
        } else {
            next_start = coarse[i].start;
        }
    }
    let mut accepted = 0;
    let mut refined = vec![false; coarse.len()];
    let mut rows = Vec::new();
    for i in 0..coarse.len() {
        let mut detail = Value::Null;
        if feasible[i]
            && let Some(found) = chosen[i].take()
        {
            let fits_prev = if i == 0 || coarse[i - 1].end <= found.line.start {
                true
            } else if !refined[i - 1]
                && found.line.start > coarse[i - 1].start
                && found.line.start >= base_end(&coarse[i - 1]).saturating_sub(120)
                && coarse[i - 1]
                    .words
                    .last()
                    .is_none_or(|w| w.start < found.line.start)
            {
                // Trim unrefined predecessor's synthetic hold()/TAIL_MS tail.
                coarse[i - 1].end = found.line.start;
                for word in &mut coarse[i - 1].words {
                    if word.end > found.line.start {
                        word.end = found.line.start;
                    }
                }
                true
            } else {
                false
            };
            if fits_prev {
                accepted += 1;
                refined[i] = true;
                coarse[i] = found.line;
                detail = found.detail;
            }
        }
        if details {
            rows.push(detail);
        }
    }
    Ok(json!({"accepted":accepted, "windows":windows.len(), "lines":rows}))
}

// A weak free alignment forced against both file edges provides no
// independent evidence of the intro/outro. This is an abstention, not
// an attempt to reconstruct those missing anchors from the same clock.
fn suspect_clock(timed: &Timed, duration: u32) -> bool {
    !timed.anchored
        && timed.lines.len() >= 4
        && timed.confidence < 0.6
        && timed
            .lines
            .first()
            .is_some_and(|line| line.start <= NOTICEABLE)
        && timed
            .lines
            .last()
            .is_some_and(|line| duration.saturating_sub(line.end) <= NOTICEABLE)
}

pub struct Options<'a> {
    pub archive: Option<&'a Path>,
    pub threads: usize,
    pub details: bool,
}

pub fn apply(
    reader: &Reader,
    pool: &mut Pool,
    text: &[String],
    timed: &mut Timed,
    audio: &[i16],
    options: Options<'_>,
    progress: impl Fn(f32),
) -> Value {
    let Options {
        archive,
        threads,
        details,
    } = options;
    let ignored = || json!({"accepted":0, "windows":0, "lines":[], "state":"skipped"});
    if text.is_empty()
        || text.len() > MAX_LINES
        || text.len() != timed.lines.len()
        || timed.confidence < MIN_COARSE_CONF
        || !text.iter().any(|line| line.chars().any(is_kana))
    {
        return ignored();
    }
    if suspect_clock(timed, (audio.len() / 16) as u32) {
        return json!({"accepted":0, "windows":0, "lines":[], "state":"unreliable"});
    }
    let readings = text
        .iter()
        .map(|line| {
            if line.len() > 4096
                || !line
                    .chars()
                    .any(|c| is_kana(c) || is_kanji(c) || c.is_ascii_alphabetic())
            {
                return None;
            }
            let parsed = tifa_reading::prepare_with_english(
                reader,
                line,
                &[],
                crate::english::tifa_phones_with_fallback,
            )
            .ok()?;
            (parsed.phones.len() <= PHONES && !parsed.words.is_empty()).then_some(parsed)
        })
        .collect::<Vec<_>>();
    let alt_readings: Vec<Vec<Prepared>> = text
        .iter()
        .enumerate()
        .map(|(i, line)| {
            let Some(primary) = readings[i].as_ref() else {
                return Vec::new();
            };
            let mut alts: Vec<Prepared> = Vec::new();
            let push_alt = |alts: &mut Vec<Prepared>, cand: Prepared| {
                if !cand.phones.is_empty()
                    && cand.phones.len() <= PHONES
                    && cand.phones != primary.phones
                    && !alts.iter().any(|existing| existing.phones == cand.phones)
                    && alts.len() < 2
                {
                    alts.push(cand);
                }
            };
            if !timed.lines[i].reading_hints.is_empty()
                && let Ok(hinted) = tifa_reading::prepare_with_english(
                    reader,
                    line,
                    &timed.lines[i].reading_hints,
                    crate::english::tifa_phones_with_fallback,
                )
            {
                push_alt(&mut alts, hinted);
            }
            for alt in &primary.alternatives {
                if alts.len() >= 2 {
                    break;
                }
                if let Some(spliced) = primary.with_alternative(alt) {
                    push_alt(&mut alts, spliced);
                }
            }
            alts
        })
        .collect();
    #[cfg(target_os = "linux")]
    {
        // Lazy: no worker, archive, or second model unless a window passes all
        // input guards. Reuse the pool's bounded warm worker across songs and
        // confirmation passes.
        let spawns_before = pool.spawns();
        let mut used = false;
        let infer = |clip: &[i16], phones: &[&str]| {
            let archive = archive.ok_or(std::io::ErrorKind::NotFound)?;
            used = true;
            pool.infer(archive, threads, clip, phones)
        };
        let outcome = refine(
            &mut timed.lines,
            &readings,
            &alt_readings,
            audio,
            details,
            infer,
            progress,
        );
        match outcome {
            Ok(mut result) => {
                pool.finish_song();
                // Silent windows and rejected anchors do not call the worker.
                if used {
                    result["backend"] = json!("ort-cpu");
                    result["reused"] = json!(pool.spawns() == spawns_before);
                }
                result
            }
            Err(_) => {
                pool.clear();
                json!({"accepted":0, "windows":0, "lines":[], "state":"fallback"})
            }
        }
    }
    #[cfg(not(target_os = "linux"))]
    {
        let _ = (
            pool,
            readings,
            alt_readings,
            audio,
            archive,
            threads,
            details,
            progress,
        );
        ignored()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn line(start: u32, end: u32) -> TimedLine {
        TimedLine {
            start,
            end,
            confidence: 0.8,
            clarity: None,
            heard: true,
            words: vec![TimedWord {
                at: 0,
                length: 1,
                start,
                end,
            }],
            raw_end: end,
            reading_hints: Vec::new(),
        }
    }

    fn vowel() -> Prepared {
        Prepared {
            phones: vec!["ja/a".into()],
            words: vec![Range {
                at: 0,
                length: 1,
                first: 0,
                after: 1,
            }],
            ..Prepared::default()
        }
    }

    fn span(start: u32, end: u32) -> Span {
        Span {
            start,
            end,
            mean: 0.65,
        }
    }

    #[test]
    fn splits_by_phones_time_and_rests_without_truncating_occurrences() {
        let lines: Vec<_> = (0..72)
            .map(|i| {
                let start = 13_000 + 1200 * i + if i >= 36 { 25_000 } else { 0 };
                line(start, start + 900)
            })
            .collect();
        for count in [10, 34] {
            let windows = plan(&lines, &[count; 72], 150_000);
            assert!(windows.len() > 2);
            assert!(windows.iter().all(|w| w.end - w.start <= WINDOW
                && (w.after - w.first) * count <= PHONES
                && !(w.first < 36 && w.after > 36)));
            assert!(windows.iter().all(|w| w.start > 10_000 && w.end < 130_000));
            assert!((0..72).all(|i| windows.iter().any(|w| (w.first..w.after).contains(&i))));
            assert!(windows.windows(2).any(|w| w[0].after == w[1].first + 1));
        }
    }

    #[test]
    fn unsupported_weak_unheard_and_single_oversize_lines_are_skipped() {
        let mut lines = vec![
            line(0, 1000),
            line(1200, 1900),
            line(3000, 4000),
            line(4100, 5000),
            line(5100, 43_000),
            line(43_500, 44_500),
        ];
        lines[0].heard = false;
        lines[1].confidence = 0.25;
        let plan = plan(&lines, &[1, 1, 513, 0, 20, 8], 45_000);
        assert_eq!(
            plan,
            vec![Window {
                first: 5,
                after: 6,
                start: 42_800,
                end: 45_000
            }]
        );
    }

    #[test]
    fn reject_low_support_and_disputed_edges() {
        let baseline = line(550, 1100);
        let row = vowel();
        let result = |s| candidate(&baseline, &row, &[s], false);
        assert!(result(span(0, 700)).is_none());
        assert!(result(span(550, 560)).is_none());
        assert!(result(span(550, 2030)).is_none());
        assert!(
            result(Span {
                mean: 0.1,
                ..span(550, 1100)
            })
            .is_none()
        );
        assert!(reconcile(result(span(390, 1100)), result(span(570, 1090))).is_none());
        assert!(reconcile(result(span(550, 1100)), None).is_none());
        assert!(reconcile(result(span(530, 1100)), result(span(570, 1090))).is_some());
    }

    #[test]
    fn skip_silence_and_low_level_noise_before_opening_any_model() {
        let baseline = vec![line(100, 500)];
        for amplitude in [0, 1, 4] {
            let mut lines = baseline.clone();
            let info = refine(
                &mut lines,
                &[Some(vowel())],
                &[Vec::new()],
                &vec![amplitude; 16_000],
                false,
                |_, _| panic!("silent input cannot be evidence"),
                |_| {},
            )
            .unwrap();
            assert_eq!(info["accepted"], 0);
            assert_eq!(lines, baseline);
        }
    }

    #[test]
    fn absolute_clock_keeps_repeated_lyrics_and_aborts_transaction_on_eof() {
        let baseline = vec![line(1000, 1550), line(34_000, 34_550)];
        let readings = vec![Some(vowel()), Some(vowel())];
        let audio = vec![100; 16 * 36_000];
        let mut lines = baseline.clone();
        let mut n = 0;
        let bad = refine(
            &mut lines,
            &readings,
            &[Vec::new(), Vec::new()],
            &audio,
            true,
            |_, _| {
                n += 1;
                if n == 1 {
                    Ok(vec![span(750, 1200)])
                } else {
                    Err(std::io::ErrorKind::UnexpectedEof.into())
                }
            },
            |_| {},
        );
        assert!(bad.is_err());
        assert_eq!(lines, baseline);
        let good = refine(
            &mut lines,
            &readings,
            &[Vec::new(), Vec::new()],
            &audio,
            true,
            |_, _| Ok(vec![span(750, 1200)]),
            |_| {},
        )
        .unwrap();
        assert_eq!(good["accepted"], 2);
        assert_eq!(good["lines"][0]["spans"][0], json!([1050, 1500]));
        assert_eq!(good["lines"][1]["spans"][0], json!([34_050, 34_500]));
    }

    #[test]
    fn high_clarity_tifa_refines_onset_and_weak_onset_falls_back_to_coarse() {
        let base = TimedLine {
            confidence: 0.95,
            ..line(500, 1300)
        };
        // Strong TIFA onset (mean 0.65) keeps its sharper 10 ms boundary (420).
        let sharp = candidate(&base, &vowel(), &[span(420, 950)], true).unwrap();
        assert_eq!(sharp.line.start, 420);
        assert_eq!(sharp.line.words[0].start, 420);
        assert_eq!(sharp.detail["spans"][0], json!([420, 950]));
        assert_eq!(sharp.line.end, 950);
        // Weak TIFA onset (mean 0.20) on a strong coarse line still pins coarse.start.
        let weak_first = Span {
            start: 420,
            end: 950,
            mean: 0.40,
        };
        let pinned = candidate(&base, &vowel(), &[weak_first], true).unwrap();
        assert_eq!(pinned.line.start, 500);
        // Catastrophic jump (> 520 ms), too-short line (< 60 ms), or weak onset
        // pinned past the first phone's end are all rejected.
        let wide = TimedLine {
            confidence: 0.95,
            ..line(1000, 1800)
        };
        assert!(candidate(&wide, &vowel(), &[span(450, 1400)], true).is_none());
        assert!(candidate(&base, &vowel(), &[span(450, 500)], true).is_none());
        assert!(
            candidate(
                &base,
                &vowel(),
                &[Span {
                    start: 440,
                    end: 500,
                    mean: 0.40
                }],
                true
            )
            .is_none()
        );
    }

    #[test]
    fn inflated_coarse_end_tail_trimming_and_alternatives_rescue_lines() {
        // 1. Inflated hold() end (3200 ms vs raw_end 1300 ms) no longer vetoes TIFA's true 1400 ms release.
        let inflated = TimedLine {
            raw_end: 1300,
            ..line(500, 3200)
        };
        let shortened = candidate(&inflated, &vowel(), &[span(500, 1400)], false).unwrap();
        assert_eq!(shortened.line.end, 1400);

        // 2. Trimming unrefined predecessor's synthetic tail + checking refined successor start.
        let mut lines = vec![
            TimedLine {
                raw_end: 1400,
                ..line(500, 2000) // unrefined (readings[0] = None), synthetic tail touches 2000
            },
            line(2000, 2900), // refined to 1900..3100 (moves earlier into pred tail, ends past old 3000)
            line(3000, 3800), // refined to 3150..3700 (moved later so line 1 fits!)
        ];
        let readings = vec![None, Some(vowel()), Some(vowel())];
        let audio = vec![100; 16 * 5000];
        let info = refine(
            &mut lines,
            &readings,
            &[Vec::new(), Vec::new(), Vec::new()],
            &audio,
            false,
            |_clip, phones| {
                assert_eq!(phones.len(), 2);
                // window starts at 2000 - 700 = 1300
                Ok(vec![span(600, 1800), span(1850, 2400)])
            },
            |_| {},
        )
        .unwrap();
        assert_eq!(info["accepted"], 2);
        assert_eq!(lines[0].end, 1900); // synthetic tail trimmed cleanly
        assert_eq!(lines[1].start, 1900);
        assert_eq!(lines[1].end, 3100);
        assert_eq!(lines[2].start, 3150);

        // 3. Alternative pronunciation rescues a line whose primary reading failed clarity.
        let mut alt_lines = vec![line(1000, 1600)];
        let alt_prep = Prepared {
            phones: vec!["ja/o".into()],
            ..vowel()
        };
        let info = refine(
            &mut alt_lines,
            &[Some(vowel())],
            &[vec![alt_prep]],
            &audio,
            false,
            |_clip, phones| {
                // window starts at 1000 - 700 = 300
                if phones == ["ja/a"] {
                    Ok(vec![Span {
                        start: 700,
                        end: 1300,
                        mean: 0.20, // rejected (< 0.35)
                    }])
                } else {
                    Ok(vec![Span {
                        start: 700,
                        end: 1250,
                        mean: 0.72, // alternate succeeds!
                    }])
                }
            },
            |_| {},
        )
        .unwrap();
        assert_eq!(info["accepted"], 1);
        assert_eq!(alt_lines[0].end, 1550);
        assert_eq!(alt_lines[0].clarity, Some(0.72));
    }

    #[test]
    fn strong_tifa_support_can_move_uncertain_coarse_onset_beyond_250ms() {
        let uncertain = TimedLine {
            confidence: 0.60,
            ..line(1000, 1600)
        };
        let accepted = candidate(&uncertain, &vowel(), &[span(620, 1200)], false).unwrap();
        assert_eq!(accepted.line.start, 620);
        assert_eq!(accepted.line.clarity, Some(0.65));
        // Weak TIFA clarity still enforces the 250 ms cap
        assert!(
            candidate(
                &uncertain,
                &vowel(),
                &[Span {
                    start: 620,
                    end: 1200,
                    mean: 0.42
                }],
                false
            )
            .is_none()
        );
        // Beyond 520 ms is still rejected
        assert!(candidate(&uncertain, &vowel(), &[span(400, 1200)], false).is_none());
        // No 0.72 coarse-confidence cliff: a 0.74 line with strong TIFA clarity
        // and a 480 ms onset refinement stays consistent across Pass 1 and Pass 2.
        let borderline = TimedLine {
            confidence: 0.74,
            ..line(1000, 1600)
        };
        let refined = candidate(&borderline, &vowel(), &[span(520, 1200)], false).unwrap();
        assert_eq!(refined.line.start, 520);
        // Sub-0.40 Pass-2 dips (>= 0.30) still enter TIFA planning and refinement.
        let pass2_dip = TimedLine {
            confidence: 0.35,
            ..line(1000, 1600)
        };
        assert_eq!(plan(std::slice::from_ref(&pass2_dip), &[1], 5000).len(), 1);
        assert!(candidate(&pass2_dip, &vowel(), &[span(980, 1550)], false).is_some());
    }

    #[test]
    fn weak_free_alignment_filling_both_edges_has_no_reliable_clock() {
        let mut clock = Timed {
            lines: vec![
                line(30, 1000),
                line(1100, 2000),
                line(2100, 3000),
                line(3100, 3950),
            ],
            confidence: 0.55,
            agreement: 0.0,
            anchored: false,
            offset: None,
        };
        assert!(suspect_clock(&clock, 4000));
        assert!(!suspect_clock(&clock, 4500));
        clock.anchored = true;
        assert!(!suspect_clock(&clock, 4000));
        clock.anchored = false;
        clock.confidence = 0.85;
        assert!(!suspect_clock(&clock, 4000));
    }

    /// Offline benchmark only. Reuse a *predicted* first pass so the exact
    /// same PCM and clock can be compared without rerunning the large model.
    #[test]
    #[ignore = "requires a precomputed alignment, model and PCM on stdin"]
    fn replay() {
        use std::io::{BufRead, Read};
        #[derive(serde::Deserialize)]
        struct Fixture {
            coarse: Vec<TimedLine>,
            lines: Vec<String>,
            confidence: f32,
            #[serde(default)]
            anchored: bool,
            refiner: std::path::PathBuf,
            samples: usize,
        }
        let mut input = std::io::stdin().lock();
        let mut json = String::new();
        input
            .by_ref()
            .take(8 * 1024 * 1024)
            .read_line(&mut json)
            .unwrap();
        let f: Fixture = serde_json::from_str(&json).unwrap();
        assert!(f.samples <= crate::timing::LONGEST);
        let mut pcm = vec![0; 2 * f.samples];
        input.read_exact(&mut pcm).unwrap();
        let audio: Vec<i16> = pcm
            .as_chunks()
            .0
            .iter()
            .map(|b| i16::from_le_bytes(*b))
            .collect();
        let mut timed = Timed {
            lines: f.coarse,
            confidence: f.confidence,
            agreement: 0.0,
            anchored: f.anchored,
            offset: None,
        };
        let opts = Options {
            archive: Some(&f.refiner),
            details: true,
            threads: 3,
        };
        let mut pool = Pool::default();
        let info = apply(
            &Reader::new().unwrap(),
            &mut pool,
            &f.lines,
            &mut timed,
            &audio,
            opts,
            |_| {},
        );
        println!("\nREPLAY:{}", json!({"tifa":info,"lines":timed.lines}));
    }
}
