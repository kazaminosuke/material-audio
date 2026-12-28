// SPDX-License-Identifier: GPL-3.0-or-later
/*
 * Swiftify, a spotify player for desktop
 * Copyright (C) 2026  Swiftify contributors
 *
 * Audio fingerprinting and Shazam-compatible signature serialization adapted
 * from marin-m/SongRec (rev 64801755b296, GPL-3.0-or-later):
 *   https://github.com/marin-m/SongRec
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

//! Acoustic song recognition from transient in-memory microphone PCM.
//!
//! Resamples arbitrary mono `f32` audio to 16 kHz mono `i16`, builds a
//! Shazam-compatible 2048-point Hanning / 128-hop FFT peak fingerprint, encodes
//! it as a CRC32-protected TLV binary signature URI, and queries Shazam's
//! public discovery endpoint using an honest `Swiftify/<version>` User-Agent.
//! Captured audio is never written to disk.

use std::{
    f64::consts::PI,
    sync::OnceLock,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use base64::{Engine as _, engine::general_purpose::STANDARD as BASE64_STANDARD};
use reqwest::{
    Client, StatusCode,
    header::{CONTENT_LANGUAGE, CONTENT_TYPE},
};
use rustfft::{FftPlanner, num_complex::Complex};
use serde_json::{Value, json};

use crate::hearing;

/// Target sample rate for Shazam-compatible fingerprinting.
pub(crate) const TARGET_SAMPLE_RATE: u32 = hearing::RATE;
const MIN_SAMPLE_RATE: u32 = 8_000;
const MAX_SAMPLE_RATE: u32 = 192_000;
/// Maximum audio window kept and fingerprinted (12 seconds at 16 kHz).
const MAX_DURATION_SECS: usize = 12;
const MAX_16K_SAMPLES: usize = TARGET_SAMPLE_RATE as usize * MAX_DURATION_SECS;
/// Minimum samples required so at least one peak-recognition pass executes
/// (46 hops of 128 samples + 2048 window = 7,936 samples, ~0.5 s).
const MIN_16K_SAMPLES: usize = 8_000;

const FFT_SIZE: usize = 2048;
const HOP_SIZE: usize = 128;
const HALF_FFT_BINS: usize = FFT_SIZE / 2 + 1; // 1025
const RING_HISTORY: usize = 256;

const HEADER_MAGIC_1: u32 = 0xcafe_2580;
const HEADER_MAGIC_2: u32 = 0x9411_9c00;
const HEADER_FIXED_VALUE: u32 = (15 << 19) + 0x4_0000;
const FIRST_CHUNK_MAGIC: u32 = 0x4000_0000;
const FIRST_BAND_ID: u32 = 0x6003_0040;
const HEADER_BYTES: usize = 48;

const MAX_RESPONSE_BYTES: usize = 512 * 1024;
const CONNECT_TIMEOUT: Duration = Duration::from_secs(6);
const REQUEST_TIMEOUT: Duration = Duration::from_secs(10);

const USER_AGENT: &str = concat!(
    "Swiftify/",
    env!("CARGO_PKG_VERSION"),
    " (https://github.com/kazaminosuke/material-audio)"
);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct FrequencyPeak {
    pub(crate) fft_pass_number: u32,
    pub(crate) peak_magnitude: u16,
    pub(crate) corrected_peak_frequency_bin: u16,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct DecodedSignature {
    pub(crate) sample_rate_hz: u32,
    pub(crate) number_samples: u32,
    pub(crate) frequency_band_to_sound_peaks: [Vec<FrequencyPeak>; 4],
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct RecognitionOutcome {
    pub(crate) matched: bool,
    pub(crate) title: String,
    pub(crate) artist: String,
    pub(crate) cover_url: String,
    pub(crate) share_url: String,
    pub(crate) query: String,
    pub(crate) retry_ms: Option<u64>,
}

impl RecognitionOutcome {
    fn to_json_string(&self) -> String {
        let mut obj = json!({
            "matched": self.matched,
            "title": self.title,
            "artist": self.artist,
            "coverUrl": self.cover_url,
            "shareUrl": self.share_url,
            "query": self.query,
        });
        if let Some(retry_ms) = self.retry_ms {
            obj["retryMs"] = json!(retry_ms);
        }
        obj.to_string()
    }
}

/// 2048-point symmetric Hanning window with leading and trailing zeros omitted,
/// matching SongRec's `HANNING_WINDOW_2048_MULTIPLIERS`.
fn hanning_window() -> &'static [f32; FFT_SIZE] {
    static WINDOW: OnceLock<[f32; FFT_SIZE]> = OnceLock::new();
    WINDOW.get_or_init(|| {
        let mut w = [0.0f32; FFT_SIZE];
        for (i, slot) in w.iter_mut().enumerate() {
            let phase = 2.0 * PI * (i + 1) as f64 / (FFT_SIZE + 1) as f64;
            *slot = (0.5 * (1.0 - phase.cos())) as f32;
        }
        w
    })
}

/// Standard IEEE 802.3 CRC-32 (reflected polynomial `0xEDB88320`).
fn crc32_ieee(bytes: &[u8]) -> u32 {
    static TABLE: OnceLock<[u32; 256]> = OnceLock::new();
    let table = TABLE.get_or_init(|| {
        let mut t = [0u32; 256];
        for (i, entry) in t.iter_mut().enumerate() {
            let mut c = i as u32;
            for _ in 0..8 {
                c = if c & 1 != 0 {
                    0xedb8_8320 ^ (c >> 1)
                } else {
                    c >> 1
                };
            }
            *entry = c;
        }
        t
    });
    let mut crc = 0xffff_ffffu32;
    for &b in bytes {
        crc = table[((crc ^ u32::from(b)) & 0xff) as usize] ^ (crc >> 8);
    }
    !crc
}

fn sample_rate_code(sample_rate_hz: u32) -> Result<u32, String> {
    match sample_rate_hz {
        8_000 => Ok(1),
        11_025 => Ok(2),
        16_000 => Ok(3),
        32_000 => Ok(4),
        44_100 => Ok(5),
        48_000 => Ok(6),
        other => Err(format!("unsupported signature sample rate: {other}")),
    }
}

#[cfg(test)]
fn sample_rate_from_code(code: u32) -> Result<u32, String> {
    match code {
        1 => Ok(8_000),
        2 => Ok(11_025),
        3 => Ok(16_000),
        4 => Ok(32_000),
        5 => Ok(44_100),
        6 => Ok(48_000),
        other => Err(format!("unsupported signature sample rate code: {other}")),
    }
}

/// Resamples mono `f32` audio at `sample_rate` to 16 kHz mono `i16`, bounded to
/// at most 12 seconds (keeping the most recent samples if longer).
pub(crate) fn prepare_pcm16(samples: &[f32], sample_rate: u32) -> Result<Vec<i16>, String> {
    if !(MIN_SAMPLE_RATE..=MAX_SAMPLE_RATE).contains(&sample_rate) {
        return Err(format!("unsupported sample rate: {sample_rate} Hz"));
    }
    if samples.is_empty() {
        return Err("no audio samples provided".to_owned());
    }
    let max_input = (sample_rate as usize).saturating_mul(MAX_DURATION_SECS);
    let slice = if samples.len() > max_input {
        &samples[samples.len() - max_input..]
    } else {
        samples
    };

    let mut pcm = if sample_rate == TARGET_SAMPLE_RATE {
        let mut out = Vec::with_capacity(slice.len().min(MAX_16K_SAMPLES));
        for &s in slice {
            let finite = if s.is_finite() { s } else { 0.0 };
            out.push((finite * 32_768.0).round().clamp(-32_768.0, 32_767.0) as i16);
        }
        out
    } else {
        let mut converter = hearing::Converter::new(sample_rate);
        let expected = ((slice.len() as u64 * u64::from(TARGET_SAMPLE_RATE))
            / u64::from(sample_rate)) as usize;
        let mut out = Vec::with_capacity(expected.min(MAX_16K_SAMPLES) + 64);
        let mut block = Vec::with_capacity(8_192);
        for chunk in slice.chunks(8_192) {
            block.clear();
            block.extend(chunk.iter().map(|&s| if s.is_finite() { s } else { 0.0 }));
            converter.push(&block, &mut out);
        }
        converter.finish(&mut out);
        out
    };

    if pcm.len() > MAX_16K_SAMPLES {
        let excess = pcm.len() - MAX_16K_SAMPLES;
        pcm.drain(..excess);
    }
    if pcm.len() < MIN_16K_SAMPLES {
        return Err("audio clip is too short to recognize".to_owned());
    }
    Ok(pcm)
}

/// Generates a Shazam-compatible fingerprint from 16 kHz mono `i16` PCM.
pub(crate) fn fingerprint_pcm16(samples: &[i16]) -> DecodedSignature {
    let mut ring_samples = [0i16; FFT_SIZE];
    let mut ring_pos: usize = 0;

    let mut fft_outputs = vec![[0.0f32; HALF_FFT_BINS]; RING_HISTORY];
    let mut fft_pos: u8 = 0;

    let mut spread_outputs = vec![[0.0f32; HALF_FFT_BINS]; RING_HISTORY];
    let mut spread_pos: u8 = 0;
    let mut num_spread_ffts_done: u32 = 0;

    let mut bands: [Vec<FrequencyPeak>; 4] = Default::default();

    let window = hanning_window();
    let mut planner = FftPlanner::<f32>::new();
    let fft = planner.plan_fft_forward(FFT_SIZE);
    let mut fft_buf = vec![Complex::new(0.0f32, 0.0f32); FFT_SIZE];
    let mut scratch = vec![Complex::new(0.0f32, 0.0f32); fft.get_inplace_scratch_len()];

    let mut samples_processed: u32 = 0;

    for chunk in samples.chunks_exact(HOP_SIZE) {
        // 1. Copy 128 samples into the 2048-sample ring buffer and advance index.
        ring_samples[ring_pos..ring_pos + HOP_SIZE].copy_from_slice(chunk);
        ring_pos = (ring_pos + HOP_SIZE) & (FFT_SIZE - 1);
        samples_processed = samples_processed.saturating_add(HOP_SIZE as u32);

        // 2. Reorder (oldest at 0, latest 128 at end), apply Hanning window, run 2048-pt FFT.
        for (i, &mult) in window.iter().enumerate() {
            let sample = ring_samples[(i + ring_pos) & (FFT_SIZE - 1)] as f32;
            fft_buf[i] = Complex::new(sample * mult, 0.0);
        }
        fft.process_with_scratch(&mut fft_buf, &mut scratch);

        let real_fft = &mut fft_outputs[fft_pos as usize];
        for (out, c) in real_fft.iter_mut().zip(fft_buf.iter().take(HALF_FFT_BINS)) {
            *out = ((c.re * c.re + c.im * c.im) / ((1u32 << 17) as f32)).max(1e-10);
        }
        fft_pos = fft_pos.wrapping_add(1);

        // 3. Peak spreading in frequency and time.
        let latest_fft = fft_outputs[fft_pos.wrapping_sub(1) as usize];
        let mut spread_row = latest_fft;
        for pos in 0..=1022 {
            spread_row[pos] = spread_row[pos]
                .max(spread_row[pos + 1])
                .max(spread_row[pos + 2]);
        }
        spread_outputs[spread_pos as usize] = spread_row;
        for former in [1u8, 3, 6] {
            let former_row = &mut spread_outputs[spread_pos.wrapping_sub(former) as usize];
            for pos in 0..HALF_FFT_BINS {
                if spread_row[pos] > former_row[pos] {
                    former_row[pos] = spread_row[pos];
                }
            }
        }
        spread_pos = spread_pos.wrapping_add(1);
        num_spread_ffts_done += 1;

        // 4. Peak recognition once 46 spread frames are available.
        if num_spread_ffts_done >= 46 {
            let fft_minus_46 = &fft_outputs[fft_pos.wrapping_sub(46) as usize];
            let fft_minus_49 = &spread_outputs[spread_pos.wrapping_sub(49) as usize];

            for bin in 10..=1014usize {
                let candidate = fft_minus_46[bin];
                if candidate < 1.0 / 64.0 || candidate < fft_minus_49[bin - 1] {
                    continue;
                }

                let mut max_neighbor = 0.0f32;
                for offset in [-10i32, -7, -4, -3, 1, 2, 5, 8] {
                    let idx = (bin as i32 + offset) as usize;
                    max_neighbor = max_neighbor.max(fft_minus_49[idx]);
                }
                if candidate <= max_neighbor {
                    continue;
                }

                let mut max_time_neighbor = max_neighbor;
                for offset in [
                    -53i32, -45, 165, 172, 179, 186, 193, 200, 214, 221, 228, 235, 242, 249,
                ] {
                    let slot = ((spread_pos as i32 + offset) & 255) as usize;
                    max_time_neighbor = max_time_neighbor.max(spread_outputs[slot][bin - 1]);
                }
                if candidate <= max_time_neighbor {
                    continue;
                }

                let fft_pass_number = num_spread_ffts_done - 46;
                let peak_mag = candidate.ln().max(1.0 / 64.0) * 1477.3 + 6144.0;
                let peak_before = fft_minus_46[bin - 1].ln().max(1.0 / 64.0) * 1477.3 + 6144.0;
                let peak_after = fft_minus_46[bin + 1].ln().max(1.0 / 64.0) * 1477.3 + 6144.0;

                let variation_1 = peak_mag * 2.0 - peak_before - peak_after;
                if !variation_1.is_finite() || variation_1 <= 0.0 {
                    continue;
                }
                let variation_2 = (peak_after - peak_before) * 32.0 / variation_1;
                let corrected_bin_i32 = (bin as i32 * 64) + (variation_2 as i32);
                if !(0..=i32::from(u16::MAX)).contains(&corrected_bin_i32) {
                    continue;
                }
                let corrected_bin = corrected_bin_i32 as u16;
                let frequency_hz =
                    f32::from(corrected_bin) * (16_000.0 / 2.0 / 1024.0 / 64.0);

                let band_idx = match frequency_hz as i32 {
                    250..=519 => 0,
                    520..=1449 => 1,
                    1450..=3499 => 2,
                    3500..=5500 => 3,
                    _ => continue,
                };

                bands[band_idx].push(FrequencyPeak {
                    fft_pass_number,
                    peak_magnitude: peak_mag.clamp(0.0, f32::from(u16::MAX)) as u16,
                    corrected_peak_frequency_bin: corrected_bin,
                });
            }
        }
    }

    DecodedSignature {
        sample_rate_hz: TARGET_SAMPLE_RATE,
        number_samples: samples_processed,
        frequency_band_to_sound_peaks: bands,
    }
}

impl DecodedSignature {
    pub(crate) fn sample_ms(&self) -> u32 {
        if self.sample_rate_hz == 0 {
            return 0;
        }
        ((u64::from(self.number_samples) * 1000) / u64::from(self.sample_rate_hz)) as u32
    }

    pub(crate) fn peak_count(&self) -> usize {
        self.frequency_band_to_sound_peaks.iter().map(Vec::len).sum()
    }

    /// Serializes the signature into Shazam's CRC32-protected little-endian TLV format.
    pub(crate) fn encode_to_binary(&self) -> Result<Vec<u8>, String> {
        let sr_code = sample_rate_code(self.sample_rate_hz)?;
        let mut out = Vec::with_capacity(2048);

        // 48-byte fixed header (CRC32 and size_minus_header are backfilled at the end).
        out.extend_from_slice(&HEADER_MAGIC_1.to_le_bytes());
        out.extend_from_slice(&0u32.to_le_bytes()); // crc32 placeholder
        out.extend_from_slice(&0u32.to_le_bytes()); // size_minus_header placeholder
        out.extend_from_slice(&HEADER_MAGIC_2.to_le_bytes());
        out.extend_from_slice(&0u32.to_le_bytes()); // void1[0]
        out.extend_from_slice(&0u32.to_le_bytes()); // void1[1]
        out.extend_from_slice(&0u32.to_le_bytes()); // void1[2]
        out.extend_from_slice(&(sr_code << 27).to_le_bytes());
        out.extend_from_slice(&0u32.to_le_bytes()); // void2[0]
        out.extend_from_slice(&0u32.to_le_bytes()); // void2[1]
        let adjusted_samples = self
            .number_samples
            .saturating_add((self.sample_rate_hz as f32 * 0.24) as u32);
        out.extend_from_slice(&adjusted_samples.to_le_bytes());
        out.extend_from_slice(&HEADER_FIXED_VALUE.to_le_bytes());
        debug_assert_eq!(out.len(), HEADER_BYTES);

        // First TLV chunk repeats the payload size minus header.
        out.extend_from_slice(&FIRST_CHUNK_MAGIC.to_le_bytes());
        out.extend_from_slice(&0u32.to_le_bytes()); // size_minus_header placeholder

        for (band_index, peaks) in self.frequency_band_to_sound_peaks.iter().enumerate() {
            if peaks.is_empty() {
                continue;
            }
            let mut peaks_buf = Vec::with_capacity(peaks.len() * 6);
            let mut last_pass: u32 = 0;

            for peak in peaks {
                if peak.fft_pass_number < last_pass {
                    return Err("frequency peaks are not monotonically ordered".to_owned());
                }
                let mut delta = peak.fft_pass_number - last_pass;
                if delta >= 255 {
                    peaks_buf.push(0xff);
                    peaks_buf.extend_from_slice(&peak.fft_pass_number.to_le_bytes());
                    delta = 0;
                }
                peaks_buf.push(delta as u8);
                peaks_buf.extend_from_slice(&peak.peak_magnitude.to_le_bytes());
                peaks_buf.extend_from_slice(&peak.corrected_peak_frequency_bin.to_le_bytes());
                last_pass = peak.fft_pass_number;
            }

            let band_id = FIRST_BAND_ID + band_index as u32;
            out.extend_from_slice(&band_id.to_le_bytes());
            out.extend_from_slice(&(peaks_buf.len() as u32).to_le_bytes());
            out.extend_from_slice(&peaks_buf);

            let pad = (4 - (peaks_buf.len() % 4)) % 4;
            out.extend(std::iter::repeat_n(0u8, pad));
        }

        let size_minus_header = (out.len() - HEADER_BYTES) as u32;
        out[8..12].copy_from_slice(&size_minus_header.to_le_bytes());
        out[52..56].copy_from_slice(&size_minus_header.to_le_bytes());

        let crc = crc32_ieee(&out[8..]);
        out[4..8].copy_from_slice(&crc.to_le_bytes());
        Ok(out)
    }

    pub(crate) fn encode_to_uri(&self) -> Result<String, String> {
        let binary = self.encode_to_binary()?;
        Ok(format!(
            "data:audio/vnd.shazam.sig;base64,{}",
            BASE64_STANDARD.encode(binary)
        ))
    }

    /// Decodes a binary signature, validating magic numbers, lengths, and CRC-32.
    #[cfg(test)]
    pub(crate) fn decode_from_binary(data: &[u8]) -> Result<Self, String> {
        if data.len() < HEADER_BYTES + 8 {
            return Err("signature too short".to_owned());
        }
        let read_u32 = |offset: usize| -> Result<u32, String> {
            let slice: [u8; 4] = data
                .get(offset..offset + 4)
                .ok_or_else(|| "unexpected EOF".to_owned())?
                .try_into()
                .map_err(|_| "unexpected EOF".to_owned())?;
            Ok(u32::from_le_bytes(slice))
        };

        if read_u32(0)? != HEADER_MAGIC_1 {
            return Err("wrong magic1".to_owned());
        }
        let stored_crc = read_u32(4)?;
        if stored_crc != crc32_ieee(&data[8..]) {
            return Err("crc32 mismatch".to_owned());
        }
        let size_minus_header = read_u32(8)? as usize;
        if size_minus_header != data.len() - HEADER_BYTES {
            return Err("size_minus_header mismatch".to_owned());
        }
        if read_u32(12)? != HEADER_MAGIC_2 {
            return Err("wrong magic2".to_owned());
        }
        let sample_rate_hz = sample_rate_from_code(read_u32(28)? >> 27)?;
        let adjusted_samples = read_u32(40)?;
        let number_samples = adjusted_samples
            .checked_sub((sample_rate_hz as f32 * 0.24) as u32)
            .ok_or_else(|| "wrong number of samples".to_owned())?;
        if read_u32(44)? != HEADER_FIXED_VALUE {
            return Err("wrong fixed_value".to_owned());
        }
        if read_u32(48)? != FIRST_CHUNK_MAGIC || read_u32(52)? as usize != data.len() - HEADER_BYTES
        {
            return Err("wrong first chunk".to_owned());
        }

        let mut bands: [Vec<FrequencyPeak>; 4] = Default::default();
        let mut cursor = 56usize;
        while cursor < data.len() {
            let band_id = read_u32(cursor)?;
            let chunk_len = read_u32(cursor + 4)? as usize;
            cursor += 8;
            let end = cursor
                .checked_add(chunk_len)
                .filter(|&e| e <= data.len())
                .ok_or_else(|| "band chunk exceeds buffer".to_owned())?;
            let band_idx = band_id
                .checked_sub(FIRST_BAND_ID)
                .filter(|&i| i < 4)
                .ok_or_else(|| format!("unknown band id: {band_id:#x}"))?
                as usize;

            let mut p = cursor;
            let mut fft_pass_number: u32 = 0;
            while p < end {
                let b = data[p];
                p += 1;
                if b == 0xff {
                    let abs: [u8; 4] = data
                        .get(p..p + 4)
                        .ok_or_else(|| "truncated pass number".to_owned())?
                        .try_into()
                        .map_err(|_| "truncated pass number".to_owned())?;
                    fft_pass_number = u32::from_le_bytes(abs);
                    p += 4;
                    continue;
                }
                fft_pass_number = fft_pass_number.saturating_add(u32::from(b));
                let mag = u16::from_le_bytes(
                    data.get(p..p + 2)
                        .ok_or_else(|| "truncated magnitude".to_owned())?
                        .try_into()
                        .map_err(|_| "truncated magnitude".to_owned())?,
                );
                let freq_bin = u16::from_le_bytes(
                    data.get(p + 2..p + 4)
                        .ok_or_else(|| "truncated frequency bin".to_owned())?
                        .try_into()
                        .map_err(|_| "truncated frequency bin".to_owned())?,
                );
                p += 4;
                bands[band_idx].push(FrequencyPeak {
                    fft_pass_number,
                    peak_magnitude: mag,
                    corrected_peak_frequency_bin: freq_bin,
                });
            }

            let pad = (4 - (chunk_len % 4)) % 4;
            cursor = end
                .checked_add(pad)
                .filter(|&e| e <= data.len())
                .ok_or_else(|| "truncated band padding".to_owned())?;
        }

        Ok(Self {
            sample_rate_hz,
            number_samples,
            frequency_band_to_sound_peaks: bands,
        })
    }
}

fn random_uuid_bytes() -> [u8; 16] {
    #[cfg(feature = "capi")]
    {
        let mut bytes = [0u8; 16];
        if aws_lc_rs::rand::fill(&mut bytes).is_ok() {
            return bytes;
        }
    }
    fallback_uuid_bytes()
}

fn fallback_uuid_bytes() -> [u8; 16] {
    use std::sync::atomic::{AtomicU64, Ordering};
    static COUNTER: AtomicU64 = AtomicU64::new(1);
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    let seq = COUNTER.fetch_add(1, Ordering::Relaxed);
    let mix = |mut x: u64| {
        x = (x ^ (x >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        x = (x ^ (x >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        x ^ (x >> 31)
    };
    let a = mix((now as u64) ^ seq.wrapping_mul(0x9e37_79b9_7f4a_7c15));
    let b = mix(((now >> 64) as u64) ^ a ^ seq.wrapping_add(0x517c_c1b7_2722_0a95));
    let mut bytes = [0u8; 16];
    bytes[..8].copy_from_slice(&a.to_le_bytes());
    bytes[8..].copy_from_slice(&b.to_le_bytes());
    bytes
}

fn format_uuid_v4(upper: bool) -> String {
    let mut b = random_uuid_bytes();
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    let s = format!(
        "{:02x}{:02x}{:02x}{:02x}-{:02x}{:02x}-{:02x}{:02x}-{:02x}{:02x}-{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}",
        b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13],
        b[14], b[15]
    );
    if upper { s.to_ascii_uppercase() } else { s }
}

struct LocaleRouting {
    lang: &'static str,
    country: &'static str,
    content_language: &'static str,
    timezone: &'static str,
}

fn locale_routing(locale: &str) -> LocaleRouting {
    let primary = locale
        .trim()
        .split(['-', '_'])
        .next()
        .unwrap_or("")
        .to_ascii_lowercase();
    match primary.as_str() {
        "ja" => LocaleRouting {
            lang: "ja",
            country: "JP",
            content_language: "ja_JP",
            timezone: "Asia/Tokyo",
        },
        "de" => LocaleRouting {
            lang: "de",
            country: "DE",
            content_language: "de_DE",
            timezone: "Europe/Berlin",
        },
        "ru" => LocaleRouting {
            lang: "ru",
            country: "RU",
            content_language: "ru_RU",
            timezone: "Europe/Moscow",
        },
        _ => LocaleRouting {
            lang: "en",
            country: "US",
            content_language: "en_US",
            timezone: "UTC",
        },
    }
}

fn http_client() -> Result<&'static Client, String> {
    static CLIENT: OnceLock<Result<Client, String>> = OnceLock::new();
    CLIENT
        .get_or_init(|| {
            Client::builder()
                .user_agent(USER_AGENT)
                .https_only(true)
                .redirect(reqwest::redirect::Policy::none())
                .retry(reqwest::retry::never())
                .connect_timeout(CONNECT_TIMEOUT)
                .timeout(REQUEST_TIMEOUT)
                .build()
                .map_err(|err| format!("could not initialize HTTP client: {err}"))
        })
        .as_ref()
        .map_err(Clone::clone)
}

pub(crate) fn parse_shazam_response(body: &[u8]) -> Result<RecognitionOutcome, String> {
    let parsed: Value =
        serde_json::from_slice(body).map_err(|_| "invalid recognition response".to_owned())?;
    let retry_ms = parsed.get("retryms").and_then(Value::as_u64);
    let has_matches = parsed
        .get("matches")
        .and_then(Value::as_array)
        .is_some_and(|m| !m.is_empty());

    let track = parsed.get("track");
    let title = track
        .and_then(|t| t.get("title"))
        .and_then(Value::as_str)
        .unwrap_or("")
        .trim()
        .to_owned();

    if !has_matches || title.is_empty() {
        return Ok(RecognitionOutcome {
            matched: false,
            title: String::new(),
            artist: String::new(),
            cover_url: String::new(),
            share_url: String::new(),
            query: String::new(),
            retry_ms,
        });
    }

    let artist = track
        .and_then(|t| t.get("subtitle"))
        .and_then(Value::as_str)
        .unwrap_or("")
        .trim()
        .to_owned();

    let cover_url = track
        .and_then(|t| t.get("images"))
        .and_then(|imgs| {
            imgs.get("coverarthq")
                .or_else(|| imgs.get("coverart"))
                .and_then(Value::as_str)
        })
        .map(str::trim)
        .filter(|u| u.starts_with("https://"))
        .unwrap_or("")
        .to_owned();

    let share_url = track
        .and_then(|t| t.get("share"))
        .and_then(|s| s.get("href"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|u| u.starts_with("https://"))
        .unwrap_or("")
        .to_owned();

    let query = if artist.is_empty() {
        title.clone()
    } else {
        format!("{title} {artist}")
    };

    Ok(RecognitionOutcome {
        matched: true,
        title,
        artist,
        cover_url,
        share_url,
        query,
        retry_ms: None,
    })
}

async fn read_bounded(mut response: reqwest::Response, limit: usize) -> Result<Vec<u8>, String> {
    if response.content_length().is_some_and(|len| len > limit as u64) {
        return Err("recognition response too large".to_owned());
    }
    let mut bytes = Vec::new();
    while let Some(chunk) = response
        .chunk()
        .await
        .map_err(|_| "recognition network read failed".to_owned())?
    {
        if bytes.len().saturating_add(chunk.len()) > limit {
            return Err("recognition response too large".to_owned());
        }
        bytes.extend_from_slice(&chunk);
    }
    Ok(bytes)
}

/// Fingerprints mono `f32` audio and queries Shazam's discovery API.
/// Returns normalized JSON `{matched, title, artist, coverUrl, shareUrl, query, retryMs?}`.
pub(crate) async fn recognize_audio(
    samples: Vec<f32>,
    sample_rate: u32,
    locale: String,
) -> Result<String, String> {
    let (uri, sample_ms, peak_count) = tokio::task::spawn_blocking(move || {
        let pcm = prepare_pcm16(&samples, sample_rate)?;
        let signature = fingerprint_pcm16(&pcm);
        let peak_count = signature.peak_count();
        let sample_ms = signature.sample_ms();
        let uri = signature.encode_to_uri()?;
        Ok::<_, String>((uri, sample_ms, peak_count))
    })
    .await
    .map_err(|_| "audio fingerprinting failed".to_owned())??;

    // Completely silent / featureless audio yields zero peaks: report no match
    // without wasting a network round-trip.
    if peak_count == 0 {
        return Ok(RecognitionOutcome {
            matched: false,
            title: String::new(),
            artist: String::new(),
            cover_url: String::new(),
            share_url: String::new(),
            query: String::new(),
            retry_ms: None,
        }
        .to_json_string());
    }

    let routing = locale_routing(&locale);
    let uuid_1 = format_uuid_v4(true);
    let uuid_2 = format_uuid_v4(false);
    let url = format!(
        "https://amp.shazam.com/discovery/v5/{}/{}/android/-/tag/{}/{}?sync=true&webv3=true&sampling=true&connected=&shazamapiversion=v3&sharehub=true&video=v3",
        routing.lang, routing.country, uuid_1, uuid_2
    );

    let timestamp_ms = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64;

    // Neutral fixed placeholder coordinates (never reads or transmits device location).
    let payload = json!({
        "geolocation": {
            "altitude": 300,
            "latitude": 45,
            "longitude": 2
        },
        "signature": {
            "samplems": sample_ms,
            "timestamp": timestamp_ms,
            "uri": uri
        },
        "timestamp": timestamp_ms,
        "timezone": routing.timezone
    });

    let client = http_client()?;
    let response = client
        .post(&url)
        .header(CONTENT_TYPE, "application/json")
        .header(CONTENT_LANGUAGE, routing.content_language)
        .json(&payload)
        .send()
        .await
        .map_err(|_| "could not reach song recognition service".to_owned())?;

    let status = response.status();
    if status == StatusCode::TOO_MANY_REQUESTS {
        return Err("song recognition rate limited; please wait and try again".to_owned());
    }
    if !status.is_success() {
        return Err(format!(
            "song recognition service returned HTTP {}",
            status.as_u16()
        ));
    }

    let body = read_bounded(response, MAX_RESPONSE_BYTES).await?;
    let outcome = parse_shazam_response(&body)?;
    Ok(outcome.to_json_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn synthetic_music_signal(sample_rate: u32, seconds: f32) -> Vec<f32> {
        let len = (sample_rate as f32 * seconds) as usize;
        let mut out = Vec::with_capacity(len);
        let sr = sample_rate as f32;
        for i in 0..len {
            let t = i as f32 / sr;
            // Pulsed multi-band chord tones (380 Hz, 880 Hz, 2100 Hz, 4200 Hz)
            // with short envelopes so time-domain and frequency-domain peaks emerge.
            let beat = ((t * 3.0) % 1.0 - 0.15).abs();
            let env = (-beat * 14.0).exp();
            let s = 0.25 * (2.0 * std::f32::consts::PI * 380.0 * t).sin()
                + 0.22 * (2.0 * std::f32::consts::PI * 880.0 * t).sin()
                + 0.20 * (2.0 * std::f32::consts::PI * 2100.0 * t).sin()
                + 0.15 * (2.0 * std::f32::consts::PI * 4200.0 * t).sin();
            out.push((s * env).clamp(-0.95, 0.95));
        }
        out
    }

    #[test]
    fn hanning_window_matches_songrec_endpoints_and_center() {
        let w = hanning_window();
        assert!((w[0] - 0.000_002_350_8).abs() < 1e-7);
        assert!((w[1] - 0.000_009_403_2).abs() < 1e-7);
        assert!((w[1023] - 0.999_999_4).abs() < 1e-6);
        assert!((w[0] - w[2047]).abs() < 1e-7);
    }

    #[test]
    fn crc32_ieee_matches_standard_check_vector() {
        assert_eq!(crc32_ieee(b"123456789"), 0xcbf4_3926);
    }

    #[test]
    fn fingerprint_is_deterministic_and_round_trips_tlv_with_crc32() {
        let signal = synthetic_music_signal(16_000, 3.0);
        let pcm = prepare_pcm16(&signal, 16_000).expect("16 kHz pcm");
        let sig1 = fingerprint_pcm16(&pcm);
        let sig2 = fingerprint_pcm16(&pcm);
        assert_eq!(sig1, sig2);
        assert!(sig1.peak_count() > 0, "expected peaks from pulsed multi-band tone");
        assert!(sig1.sample_ms() >= 2900 && sig1.sample_ms() <= 3100);

        let bin = sig1.encode_to_binary().expect("encode binary");
        assert!(bin.len() >= HEADER_BYTES + 8);
        assert_eq!(u32::from_le_bytes(bin[0..4].try_into().unwrap()), HEADER_MAGIC_1);
        assert_eq!(u32::from_le_bytes(bin[48..52].try_into().unwrap()), FIRST_CHUNK_MAGIC);
        assert_eq!(
            u32::from_le_bytes(bin[8..12].try_into().unwrap()),
            u32::from_le_bytes(bin[52..56].try_into().unwrap())
        );

        let decoded = DecodedSignature::decode_from_binary(&bin).expect("decode binary");
        assert_eq!(decoded, sig1);

        // Corrupting one byte invalidates CRC32.
        let mut corrupted = bin.clone();
        corrupted[12] ^= 0x01;
        assert!(DecodedSignature::decode_from_binary(&corrupted).is_err());

        let uri = sig1.encode_to_uri().expect("encode uri");
        assert!(uri.starts_with("data:audio/vnd.shazam.sig;base64,"));
    }

    #[test]
    fn resamples_48khz_and_caps_at_12_seconds() {
        let signal_48k = synthetic_music_signal(48_000, 3.0);
        let pcm = prepare_pcm16(&signal_48k, 48_000).expect("resample 48k -> 16k");
        assert!((pcm.len() as i64 - 48_000).abs() < 64);
        let sig = fingerprint_pcm16(&pcm);
        assert!(sig.peak_count() > 0);

        // 15 seconds at 16 kHz must be bounded to 12 seconds.
        let long_signal = vec![0.1f32; 16_000 * 15];
        let bounded = prepare_pcm16(&long_signal, 16_000).expect("bounded");
        assert_eq!(bounded.len(), MAX_16K_SAMPLES);

        // Reject unsupported sample rates and clips that are too short.
        assert!(prepare_pcm16(&[0.0; 16_000], 1_000).is_err());
        assert!(prepare_pcm16(&[0.0; 100], 16_000).is_err());
    }

    #[test]
    fn parses_shazam_match_and_no_match_responses() {
        let match_json = br#"{
            "matches": [{"id": "12345", "offset": 42.1}],
            "track": {
                "title": "Idol",
                "subtitle": "YOASOBI",
                "images": {
                    "coverart": "https://is1-ssl.mzstatic.com/small.jpg",
                    "coverarthq": "https://is1-ssl.mzstatic.com/hq.jpg"
                },
                "share": {
                    "href": "https://www.shazam.com/track/12345"
                }
            }
        }"#;
        let hit = parse_shazam_response(match_json).expect("match json");
        assert!(hit.matched);
        assert_eq!(hit.title, "Idol");
        assert_eq!(hit.artist, "YOASOBI");
        assert_eq!(hit.cover_url, "https://is1-ssl.mzstatic.com/hq.jpg");
        assert_eq!(hit.share_url, "https://www.shazam.com/track/12345");
        assert_eq!(hit.query, "Idol YOASOBI");

        let miss_json = br#"{"matches": [], "retryms": 3000}"#;
        let miss = parse_shazam_response(miss_json).expect("miss json");
        assert!(!miss.matched);
        assert_eq!(miss.retry_ms, Some(3000));
        assert!(miss.title.is_empty());

        // Non-https cover/share URLs are ignored for safety.
        let unsafe_urls = br#"{
            "matches": [{"id": "1"}],
            "track": {
                "title": "Song",
                "subtitle": "Artist",
                "images": {"coverarthq": "http://insecure.example/a.jpg"},
                "share": {"href": "javascript:alert(1)"}
            }
        }"#;
        let sanitized = parse_shazam_response(unsafe_urls).expect("sanitized");
        assert!(sanitized.matched);
        assert!(sanitized.cover_url.is_empty());
        assert!(sanitized.share_url.is_empty());

        assert!(parse_shazam_response(b"not json").is_err());
    }

    #[test]
    fn uuid_v4_and_locale_routing_are_well_formed() {
        let upper = format_uuid_v4(true);
        let lower = format_uuid_v4(false);
        assert_eq!(upper.len(), 36);
        assert_eq!(lower.len(), 36);
        assert_eq!(&upper[14..15], "4");
        assert_eq!(&lower[14..15], "4");
        assert_ne!(upper.to_ascii_lowercase(), lower);

        let ja = locale_routing("ja_JP");
        assert_eq!((ja.lang, ja.country, ja.timezone), ("ja", "JP", "Asia/Tokyo"));
        let fallback = locale_routing("fr");
        assert_eq!((fallback.lang, fallback.country, fallback.timezone), ("en", "US", "UTC"));
    }
}
