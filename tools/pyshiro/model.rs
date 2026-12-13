// SPDX-License-Identifier: GPL-3.0-only
// Derived from wavtechyukky's pyshiro (model.py, features.py, align.py and
// checkpoint/pyshiro-jp-v2_phonemap.json), revision 49851cd4701d300eaf310b274f7c3b3e594d3824.
// https://github.com/wavtechyukky/pyshiro/tree/49851cd4701d300eaf310b274f7c3b3e594d3824
// Upstream: wavtechyukky and contributors, SHIRO/liblrhsmm by Kanru Hua.
// Modified 2026-12-13: bounded Rust v2 reader, reuse Swiftify's FFT, monotone
// first pass and narrow, rolling-row second pass. No upstream weights embedded.

use crate::sound;
use std::collections::VecDeque;
use std::f64::consts::PI;

pub const BYTES: usize = 498_599;
pub const MAX_SAMPLES: usize = 40 * 16_000;
const STATES: usize = 123;
const DIM: usize = 12;
const MIXES: usize = 4;
const FILTERS: usize = 36;
const STRIDE: usize = 80;
const MAX_PHONES: usize = 256;
const WINDOW: usize = 60; // 300 ms either side of the first pass
const BAD: &str = "expected the unmodified pyshiro-jp-v2 checkpoint";
const NO_PATH: &str = "no complete alignment";

type Vector = [f64; DIM];
type Features = [Vector; 3];
type Answer<T> = Result<T, &'static str>;

/// This format has no dictionary and only a few fixed dimensions. Match the
/// pinned MessagePack schema exactly, without allocating from file lengths.
struct Reader<'a>(&'a [u8]);

impl Reader<'_> {
    fn expect(&mut self, bytes: &[u8]) -> Answer<()> {
        self.0 = self.0.strip_prefix(bytes).ok_or(BAD)?;
        Ok(())
    }

    fn scalar(&mut self) -> Answer<f64> {
        self.expect(&[0xcb])?;
        let (bytes, rest) = self.0.split_first_chunk().ok_or(BAD)?;
        self.0 = rest;
        let value = f64::from_be_bytes(*bytes);
        if value.abs() > 1e8 || !value.is_finite() {
            Err(BAD)
        } else {
            Ok(value)
        }
    }
}

#[derive(Clone, Copy, Default)]
struct Component {
    constant: f64,
    center: Vector,
    precision: Vector,
}

impl Component {
    fn score(&self, x: &Vector) -> f64 {
        (0..DIM).fold(self.constant, |sum, i| {
            let diff = x[i] - self.center[i];
            sum - self.precision[i] * diff * diff
        })
    }
}

#[derive(Clone, Copy, Default)]
struct Mixture([Component; MIXES]);

impl Mixture {
    fn read(r: &mut Reader) -> Answer<Self> {
        // [component count, dimension, weights, flattened (mean, variance, floor)]
        r.expect(&[0x94, MIXES as u8, DIM as u8, 0x94])?;
        let mut data = Self::default();
        let mut sum = 0.0;
        for gaussian in &mut data.0 {
            let weight = r.scalar()?;
            if !(0.0 < weight && weight <= 1.0) {
                return Err(BAD);
            }
            sum += weight;
            gaussian.constant = weight.ln();
        }
        if (sum - 1.0).abs() > 1e-4 {
            return Err(BAD);
        }
        r.expect(&[0xdc, 0, (DIM * MIXES * 3) as u8])?;
        for gaussian in &mut data.0 {
            for i in 0..DIM {
                gaussian.center[i] = r.scalar()?;
                let v = r.scalar()?;
                let _training_floor = r.scalar()?;
                if v < 1e-6 {
                    return Err(BAD);
                }
                gaussian.precision[i] = 0.5 / v;
                gaussian.constant -= 0.5 * (2.0 * PI * v).ln();
            }
        }
        Ok(data)
    }

    fn score(&self, x: &Vector) -> f64 {
        let log_terms = self.0.each_ref().map(|g| g.score(x));
        let peak = log_terms.iter().copied().fold(f64::NEG_INFINITY, f64::max);
        peak + log_terms
            .iter()
            .map(|term| (term - peak).exp())
            .sum::<f64>()
            .ln()
    }
}

pub struct Model {
    // acoustic state -> stream -> four components
    emissions: Vec<[Mixture; 3]>,
    lengths: Vec<(f64, f64)>,
}

impl Model {
    pub fn parse(bytes: &[u8]) -> Answer<Self> {
        if bytes.len() != BYTES {
            return Err(BAD);
        }
        let mut r = Reader(bytes);
        r.expect(&[0x92, 0x93])?;
        let mut emissions = vec![[Mixture::default(); 3]; STATES];
        for stream in 0..3 {
            r.expect(&[0x92])?;
            if r.scalar()? != 1.0 {
                return Err(BAD);
            }
            r.expect(&[0xdc, 0, STATES as u8])?;
            for state in &mut emissions {
                state[stream] = Mixture::read(&mut r)?;
            }
        }
        r.expect(&[0xdc, 0, 144])?;
        let mut lengths = Vec::with_capacity(144);
        for _ in 0..144 {
            r.expect(&[0x96])?;
            let (mean, variance) = (r.scalar()?, r.scalar()?);
            if mean < 0.0 || variance < 1e-6 {
                return Err(BAD);
            }
            r.expect(&[0xff; 3])?;
            let _training_floor = r.scalar()?;
            lengths.push((mean, 0.5 / variance));
        }
        if !r.0.is_empty() {
            return Err(BAD);
        }
        Ok(Self { emissions, lengths })
    }

    /// Known phonemes, no reference times. Returns consecutive end points
    /// (milliseconds from the start of the untrimmed input).
    pub fn align(&self, pcm: &[i16], phones: &[&str]) -> Answer<Vec<u32>> {
        if phones.is_empty() || phones.len() > MAX_PHONES || pcm.len() > MAX_SAMPLES {
            return Err("limits: 1–256 phones, 1–40 seconds at 16 kHz");
        }
        if pcm.len() < 16_000 || pcm.iter().all(|&s| s == pcm[0]) {
            return Err("missing or constant audio");
        }
        let mut states = Vec::with_capacity(phones.len() * 3);
        for name in phones {
            let (out, dur, min, max) = phone(name)?;
            for i in 0..3 {
                let (mean, precision) = self.lengths[dur + i];
                states.push(State {
                    out: out + i,
                    min,
                    max,
                    mean,
                    precision,
                });
            }
        }
        let frames = pcm.len() / STRIDE;
        if states.iter().map(|s| s.min).sum::<usize>() > frames {
            return Err(NO_PATH);
        }
        let observations = features(pcm);
        let mut prefix = vec![Vec::new(); STATES];
        for state in &states {
            let scores = &mut prefix[state.out];
            if !scores.is_empty() {
                continue;
            }
            let components = &self.emissions[state.out];
            scores.reserve(frames + 1);
            let mut sum = 0.0;
            scores.push(sum);
            for frame in &observations {
                for (gmm, input) in components.iter().zip(frame) {
                    sum += gmm.score(input);
                }
                scores.push(sum);
            }
        }
        let initial = boundaries(&states, &prefix, frames, None)?;
        let best = boundaries(&states, &prefix, frames, Some(&initial))?;
        Ok(best.chunks_exact(3).map(|s| s[2] as u32 * 5).collect())
    }
}

// Indexing the v2 checkpoint is *not* one state index for both sets of
// parameters. Some phone variants share the acoustic and duration states.
fn phone(label: &str) -> Answer<(usize, usize, usize, usize)> {
    const ORDER: [&str; 41] = [
        "pau",
        "cl",
        "GlottalStop",
        "Edge",
        "a",
        "i",
        "u",
        "e",
        "o",
        "N",
        "b",
        "ch",
        "d",
        "f",
        "g",
        "h",
        "j",
        "k",
        "m",
        "n",
        "p",
        "r",
        "s",
        "sh",
        "t",
        "ts",
        "v",
        "w",
        "y",
        "z",
        "by",
        "dy",
        "gy",
        "hy",
        "ky",
        "my",
        "ny",
        "py",
        "ry",
        "ty",
        "br",
    ];
    let canonical = match label {
        "sil" => "pau",
        "fy" => "f",
        "vy" => "v",
        "A" => "a",
        "I" => "i",
        "U" => "u",
        "E" => "e",
        "O" => "o",
        x => x,
    };
    let index = ORDER
        .iter()
        .position(|&x| x == canonical)
        .ok_or("unsupported phone")?;
    let dur = index
        + match index {
            0..=9 => 0,
            10..=31 => 5,
            32..=39 => 6,
            _ => 7,
        };
    let min = match label {
        "a" | "i" | "u" | "e" | "o" | "N" | "br" => 3,
        "w" | "y" => 4,
        _ => 1,
    };
    let max = match label {
        "r" => 9,
        "b" => 13,
        "by" | "dy" => 15,
        "gy" => 17,
        "fy" | "vy" => MAX_SAMPLES / STRIDE,
        _ if matches!(index, 1 | 2 | 10..=39) => 20,
        _ => MAX_SAMPLES / STRIDE,
    };
    Ok((index * 3, dur * 3, min, max))
}

/// Blackman-windowed 512-point magnitudes, 36 overlapping mel triangles and
/// orthogonal DCT-II (omit C0). These are *not* the w2v-BERT mel features.
fn features(samples: &[i16]) -> Vec<Features> {
    let taps: Vec<f32> = (0..512)
        .map(|i| {
            let x = 2.0 * PI * i as f64 / 511.0;
            ((0.42 - 0.5 * x.cos() + 0.08 * (2.0 * x).cos()) / 32768.0) as f32
        })
        .collect();
    let turns: Vec<_> = (0..256)
        .map(|i| {
            let angle = -PI * i as f64 / 256.0;
            (angle.cos() as f32, angle.sin() as f32)
        })
        .collect();
    // Uniform steps in log(f + 700); ensure 400 Hz on each side of a peak.
    let edge = |i: usize| 750.0 * (8700.0f64 / 750.0).powf(i as f64 / FILTERS as f64) - 700.0;
    let bin = |f: f64| f * 257.0 / 8000.0;
    let bank: Vec<_> = (0..FILTERS)
        .map(|i| {
            let center = edge(i);
            let start =
                bin(edge(i.saturating_sub(1)).min(center - 400.0).max(0.0)).floor() as usize;
            let stop = (bin(edge(i + 1).max(center + 400.0)).ceil() as usize).min(257);
            let peak = bin(center).round_ties_even() as usize;
            let coefficients: Vec<_> = (start..stop)
                .map(|j| {
                    if j < peak {
                        (j - start + 1) as f64 / (peak - start) as f64
                    } else {
                        (stop - j) as f64 / (stop - peak) as f64
                    }
                })
                .collect();
            (start, coefficients)
        })
        .collect();
    let dct: [[f64; FILTERS]; DIM] = std::array::from_fn(|k| {
        std::array::from_fn(|i| {
            (2.0 / FILTERS as f64).sqrt()
                * (PI * (k + 1) as f64 * (i as f64 + 0.5) / FILTERS as f64).cos()
        })
    });
    let frames = samples.len() / STRIDE;
    let mut cepstra = vec![[0.0; DIM]; frames + 4];
    for (t, frame) in cepstra[2..2 + frames].iter_mut().enumerate() {
        let mut real = [0f32; 512];
        let mut imag = [0f32; 512];
        let center = t * STRIDE;
        let pad = 256usize.saturating_sub(center);
        for ((target, &s), &tap) in real[pad..]
            .iter_mut()
            .zip(&samples[center.saturating_sub(256)..])
            .zip(&taps[pad..])
        {
            *target = s as f32 * tap;
        }
        sound::transform(&mut real, &mut imag, &turns);
        let mag: [f64; 257] = std::array::from_fn(|k| (real[k] as f64).hypot(imag[k] as f64));
        let log_mel: [f64; FILTERS] = std::array::from_fn(|i| {
            let (start, coeffs) = &bank[i];
            let power: f64 = coeffs.iter().zip(&mag[*start..]).map(|(w, m)| w * m).sum();
            power.max(1.0 / 32768.0).log2()
        });
        for (c, weights) in frame.iter_mut().zip(&dct) {
            *c = log_mel.iter().zip(weights).map(|(l, w)| l * w).sum();
        }
    }
    cepstra
        .windows(5)
        .map(|f| {
            [
                f[2],
                std::array::from_fn(|i| (f[3][i] - f[1][i]) / 2.0),
                std::array::from_fn(|i| (f[0][i] + f[4][i] - 2.0 * f[2][i]) / 4.0),
            ]
        })
        .collect()
}

struct State {
    out: usize,
    min: usize,
    max: usize,
    mean: f64,
    precision: f64,
}

/// All states are mandatory. Given prefix-summed acoustic scores P, the
/// initial (duration-free) recurrence for state exit at t is
///     P[t] + max_{t-max <= b <= t-min}(previous[b] - P[b]).
/// A decreasing deque lets us compute all exits in linear time. On the
/// second pass score a Gaussian duration only near the previous boundaries;
/// its normalization is constant across paths. Keep two rows and compact
/// back pointers. The largest accepted input needs <12 MiB for backtracking.
fn boundaries(
    states: &[State],
    prefix: &[Vec<f64>],
    frames: usize,
    first: Option<&[usize]>,
) -> Answer<Vec<usize>> {
    let mut previous = vec![f64::NEG_INFINITY; frames + 1];
    let mut row = previous.clone();
    previous[0] = 0.0;
    let mut back = Vec::with_capacity(states.len());
    let mut reachable = 0..=0;
    let mut deque = VecDeque::<(usize, f64)>::new();
    for (n, s) in states.iter().enumerate() {
        let scores = &prefix[s.out];
        let mut lower = reachable.start() + s.min;
        let mut upper = (reachable.end() + s.max).min(frames);
        if let Some(anchors) = first {
            lower = lower.max(anchors[n].saturating_sub(WINDOW));
            upper = upper.min(anchors[n] + WINDOW);
        }
        if lower > upper {
            return Err(NO_PATH);
        }
        let mut exits = Vec::with_capacity(upper - lower + 1);
        deque.clear();
        row.fill(f64::NEG_INFINITY);
        for t in lower..=upper {
            let start = t.saturating_sub(s.max).max(*reachable.start());
            let stop = (t - s.min).min(*reachable.end());
            if first.is_some() {
                let mut best = f64::NEG_INFINITY;
                let mut choice = 0;
                for b in start..=stop {
                    let error = (t - b) as f64 - s.mean;
                    let value = previous[b] - scores[b] - error * error * s.precision;
                    if value >= best {
                        best = value;
                        choice = b;
                    }
                }
                row[t] = scores[t] + best;
                exits.push(choice as u16);
            } else {
                let enter = t - s.min;
                if enter <= *reachable.end() {
                    let value = previous[enter] - scores[enter];
                    while deque.back().is_some_and(|&(_, score)| score <= value) {
                        deque.pop_back();
                    }
                    deque.push_back((enter, value));
                }
                while deque.front().is_some_and(|&(index, _)| index < start) {
                    deque.pop_front();
                }
                let &(b, score) = deque.front().ok_or(NO_PATH)?;
                row[t] = scores[t] + score;
                exits.push(b as u16);
            }
        }
        back.push((lower, exits));
        reachable = lower..=upper;
        std::mem::swap(&mut previous, &mut row);
    }
    if !previous[frames].is_finite() {
        return Err(NO_PATH);
    }
    let mut result = vec![0; states.len()];
    let mut t = frames;
    for (i, (low, pointers)) in back.iter().enumerate().rev() {
        result[i] = t;
        t = pointers[t - low] as usize;
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn exact_model_structure_and_input_caps() {
        assert!(Model::parse(&[]).is_err());
        assert!(Model::parse(&vec![0; BYTES]).is_err());
        assert!(Model::parse(&vec![0; BYTES + 1]).is_err());
        assert!(phone("unknown").is_err());
        assert_eq!(phone("br").unwrap(), (120, 141, 3, 8000));
        assert_eq!(phone("b").unwrap(), (30, 45, 1, 13));
        assert_eq!(phone("U").unwrap(), (18, 18, 1, 8000));
        assert_eq!(phone("py").unwrap(), (111, 129, 1, 20));
    }

    #[test]
    fn hard_bounds_and_duration_preference() {
        let state = |mean, max| State {
            out: 0,
            min: 1,
            max,
            mean,
            precision: 1.0,
        };
        let scores = [vec![0.0; 21]];
        let s = [state(7.0, 20), state(13.0, 20)];
        let initial = boundaries(&s, &scores, 20, None).unwrap();
        assert_eq!(initial, [19, 20]);
        assert_eq!(
            boundaries(&s, &scores, 20, Some(&initial)).unwrap(),
            [7, 20]
        );
        let short = [state(1.0, 3), state(1.0, 4)];
        assert_eq!(boundaries(&short, &scores, 20, None), Err(NO_PATH));
    }

    #[test]
    fn duration_free_matches_exhaustive() {
        for seed in 1..=32 {
            let frames = 17;
            let scores: Vec<_> = (0..3)
                .map(|n| {
                    (0..=frames)
                        .map(|t| ((t + 1) * (n + 1) * seed % 31) as f64)
                        .collect::<Vec<_>>()
                })
                .collect();
            let states: Vec<_> = (0..3)
                .map(|out| State {
                    out,
                    min: 2,
                    max: 7 + out,
                    mean: 3.0,
                    precision: 1.0,
                })
                .collect();
            let cost = |a, b| {
                scores[0][a] - scores[0][0] + scores[1][b] - scores[1][a] + scores[2][frames]
                    - scores[2][b]
            };
            let mut best = f64::NEG_INFINITY;
            for a in 2..=7 {
                for b in a + 2..=a + 8 {
                    if (2..=9).contains(&(frames - b)) {
                        best = best.max(cost(a, b));
                    }
                }
            }
            let actual = boundaries(&states, &scores, frames, None).unwrap();
            assert_eq!(cost(actual[0], actual[1]), best);
        }
    }

    #[test]
    fn log_domain_mixture_does_not_favour_wrong_frames() {
        let mut m = Mixture::default();
        m.0.fill(Component {
            constant: -5000.0,
            ..Component::default()
        });
        let score = m.score(&[0.0; DIM]);
        assert!((score + 5000.0 - 4.0_f64.ln()).abs() < 1e-8);
    }
}
