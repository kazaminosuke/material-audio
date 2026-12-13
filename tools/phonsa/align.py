# SPDX-License-Identifier: GPL-3.0-or-later
# Adapted 2026-12-13 for Swiftify from YatingMusic/Phonsa (MIT)
# https://github.com/YatingMusic/Phonsa/tree/8c6abaa82a77a71738698bce745243121484654a
# Copyright (c) 2026 Hsuan-Yu, Yeh. See tools/phonsa/LICENSE.reference.
"""Local Japanese singing alignment from supplied readings. No text decoder."""

import math
from pathlib import Path

import numpy as np


PHONES = "_ a n N cl k ts h t j i s r ch y m o u b e f d w g sh p z ry v ky ny ty dy hy by py my gy @ #".split()
BOUNDARY = 39
MAX_SAMPLES = 16_000 * 600
MAX_CELLS = 32_000_000


def log_mel(audio):
    """80 Slaney bands; 25 ms periodic Hann, centered, 10 ms stride, 16 kHz."""
    if audio.ndim != 1 or not 320 <= audio.size <= MAX_SAMPLES or not np.isfinite(audio).all():
        raise ValueError("Invalid 16 kHz mono signal")
    top = 15 + math.log(8) * 27 / math.log(6.4)
    mel = np.linspace(0, top, 82)
    hz = np.where(mel < 15, mel * (200 / 3), 1000 * np.exp((mel - 15) * math.log(6.4) / 27))
    ramps = hz[:, None] - 40 * np.arange(201)
    gap = np.diff(hz)[:, None]
    weights = np.maximum(0, np.minimum(-ramps[:-2] / gap[:-1], ramps[2:] / gap[1:]))
    weights *= 2 / (gap[:-1] + gap[1:])
    frames = np.lib.stride_tricks.sliding_window_view(np.pad(audio, 200, mode="reflect"), 400)[::160][:-1]
    window = np.hanning(401)[:-1].astype(np.float32)
    projection = np.empty((len(frames), 80), dtype=np.float32)
    for i in range(0, len(frames), 3000):
        spectrum = np.fft.rfft(frames[i:i+3000] * window)
        projection[i:i+3000] = (np.abs(spectrum) ** 2) @ weights.astype(np.float32).T
    values = np.log10(np.maximum(1e-10, projection))
    return (np.maximum(values, values.max()-8).T + 4) / 4


def phases(first):
    # Phase resets at each 250-frame start. A 30 s encoder window contains
    # exactly 6 starts; on all but the very first there are two contexts.
    angle = np.arange(500, dtype=np.float32)[:, None] * np.exp(
        np.arange(0, 1024, 2, dtype=np.float32) * (-math.log(10000) / 1024))
    code = np.stack((np.sin(angle), np.cos(angle)), axis=-1).reshape(500, 1024)
    result = np.tile((code[250:] + code[:250]) / 2, (1, 6, 1))
    if first:
        result[0, :250] = code[:250]
    return result


class Encoder:
    def __init__(self, model: Path, threads=3):
        import onnxruntime as ort
        options = ort.SessionOptions()
        options.intra_op_num_threads = max(1, min(3, threads))
        options.inter_op_num_threads = 1
        options.enable_cpu_mem_arena = False
        options.add_session_config_entry("session.intra_op.allow_spinning", "0")
        self.session = ort.InferenceSession(str(model), options, providers=["CPUExecutionProvider"])
        self.phase = [phases(False), phases(True)]

    def __call__(self, audio):
        mel = log_mel(audio)
        chunks = []
        for start in range(0, mel.shape[1], 3000):
            data = mel[:, start:start+3000]
            keep = round(data.shape[-1]/2)
            if not keep:
                continue
            block = np.zeros((1, 80, 3000), dtype=np.float32)
            block[0, :, :data.shape[1]] = data
            out, = self.session.run(None, {"mel": block, "phase": self.phase[start == 0]})
            chunks.append(out[0, :keep])
        return np.concatenate(chunks)


def align(logits, groups):
    """Constrained Viterbi. Return a group of [start,end) ms pairs per mora.

    Unlike a generic CTC decoder, no intervening silence is permitted within
    a mora; successive adjacent equal phones take a dedicated boundary token.
    """
    frames = len(logits)
    if not 0 < frames <= MAX_SAMPLES // 320 or logits.shape != (frames, 41) or not np.isfinite(logits).all():
        raise ValueError("Bad emissions")
    if not 0 < len(groups) <= frames:
        raise ValueError("Invalid sequence length")
    labels, initial, repeated = [], [], []
    for group in groups:
        if not 0 < len(group) <= 3 or any(p not in PHONES[1:38] for p in group):
            raise ValueError("Unknown Japanese phones")
        ids = [PHONES.index(p) for p in group]
        initial.append(len(labels))
        duplicate = bool(labels and labels[-1] == ids[0])
        repeated.append(duplicate)
        if duplicate:
            labels.append(BOUNDARY)
        labels.extend(ids)
    states = 2 * len(labels) + 1
    if len(labels) > frames or states * frames > MAX_CELLS:
        raise ValueError("Impossible or over budget")

    # Last logit is silence vs voicing; softmax excludes padding and silence.
    silence = logits[:, -1] + 1
    voiced = logits[:, 1:40]
    voiced = voiced - np.logaddexp.reduce(voiced, axis=1, keepdims=True)
    scores = np.column_stack((-np.logaddexp(0, -silence), voiced - np.logaddexp(0, silence[:, None])))
    target = np.zeros(states, dtype=np.int32)
    target[1::2] = labels
    forbidden = np.ones(states, dtype=bool)
    forbidden[1::2] = False
    forbidden[2*np.array(initial)] = False
    forbidden[-1] = False

    # All adjacent identical mora transitions now contain a marker, so
    # skipping a blank between real states is always legal.
    path = np.empty((frames, states), dtype=np.uint8)
    previous = np.full(states, -np.inf, dtype=np.float64)
    previous[0] = 0
    choices = np.full((3, states), -np.inf, dtype=np.float64)
    for i, frame in enumerate(scores):
        choices[0] = previous
        choices[1, 1:] = previous[:-1]
        choices[2, 3::2] = previous[1:-2:2]
        previous = choices.max(0) + frame[target]
        previous[forbidden] = -np.inf
        path[i] = 2 - choices[::-1].argmax(0)

    state = states - (1 if previous[-1] > previous[-2] else 2)
    if not np.isfinite(previous[state]):
        raise ValueError("No legal path")
    start = np.zeros(len(labels), dtype=int)
    end = np.zeros_like(start)
    for i in range(frames-1, -1, -1):
        if state % 2:
            pos = state // 2
            start[pos] = i * 20
            if not end[pos]:
                end[pos] = (i+1) * 20
        state -= int(path[i, state])
    result = []
    for group, i, duplicate in zip(groups, initial, repeated, strict=True):
        times = [(int(start[j]), int(end[j])) for j in range(i+duplicate, i+duplicate+len(group))]
        times[0] = (int(start[i]), times[0][1])
        result.append(times)
    return result
