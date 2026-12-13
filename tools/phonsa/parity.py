# SPDX-License-Identifier: GPL-3.0-or-later
# Adapted 2026-12-13 for Swiftify from YatingMusic/Phonsa (MIT)
# https://github.com/YatingMusic/Phonsa/tree/8c6abaa82a77a71738698bce745243121484654a
# Copyright (c) 2026 Hsuan-Yu, Yeh. See tools/phonsa/LICENSE.reference.
"""CPU parity check against a non-fused PyTorch reference (not an upstream loader)."""

import argparse
import gc
import hashlib
import json
import math
from pathlib import Path
import zipfile

import numpy as np
import torch as t
import torch.nn.functional as f

from align import Encoder, align, MAX_SAMPLES
from convert import SHA256, SIZE
from evaluate import reading


@t.inference_mode()
def reference(archive, audio):
    import librosa
    mel = t.from_numpy(librosa.filters.mel(sr=16000, n_fft=400, n_mels=80))
    power = t.stft(t.from_numpy(audio), 400, 160, window=t.hann_window(400),
                   return_complex=True)[:, :-1].abs().square()
    energy = (mel @ power).clamp(min=1e-10).log10()
    mel = (energy.clamp(min=energy.max()-8)+4)/4

    def w(i, *shape):
        entry = archive.getinfo(f"best_model/data/{i}")
        if entry.file_size != 4 * math.prod(shape):
            raise ValueError("Unexpected Japanese weight")
        return t.frombuffer(bytearray(archive.read(entry)), dtype=t.float32).view(*shape)

    def project(x, slot, width=1024, size=1024, *, bias=True):
        return f.linear(x, w(slot, size, width), w(slot+1, size) if bias else None)

    def ln(x, slot):
        return f.layer_norm(x, (1024,), w(slot, 1024), w(slot+1, 1024))

    def heads(x):
        return x.view(1, 1500, 16, 64).transpose(1, 2)

    parts = []
    for piece in mel.split(3000, dim=1):
        x = f.pad(piece[None], (0, 3000-piece.size(1)))
        x = f.gelu(f.conv1d(x, w(1, 1024, 80, 3), w(2, 1024), padding=1))
        x = f.gelu(f.conv1d(x, w(3, 1024, 1024, 3), w(4, 1024), stride=2, padding=1))
        x = x.transpose(1, 2) + w(0, 1500, 1024)
        for i in range(5, 365, 15):
            y = ln(x, i+7)
            q = heads(project(y, i))
            k = heads(project(y, i+2, bias=False))
            v = heads(project(y, i+3))
            h = f.scaled_dot_product_attention(q, k, v).transpose(1, 2).reshape(1, 1500, 1024)
            x = x + project(h, i+5)
            x = x + project(f.gelu(project(ln(x, i+13), i+9, size=4096)), i+11, width=4096)
        parts.append(ln(x, 365)[:, :round(piece.size(1)/2)])

    features = t.cat(parts, dim=1)
    times = t.arange(500).float()[:, None]
    scale = t.exp(t.arange(0, 1024, 2).float() * (-math.log(10000) / 1024))
    phase = t.stack(((times*scale).sin(), (times*scale).cos()), dim=-1).reshape(500, 1024)
    output = t.zeros_like(features)
    count = t.zeros_like(features[:, :, :1])
    params = (w(947, 3072, 1024), w(948, 3072), None, None, False, 0.0,
              w(949, 1024, 1024), w(950, 1024))
    for i in range(0, features.size(1), 250):
        block = features[:, i:i+500]
        query = block + phase[:block.size(1)]
        pooled, _ = f.multi_head_attention_forward(query, query, query, 1024, 4, *params,
                                                   training=False)
        output[:, i:i+500] += pooled
        count[:, i:i+500] += 1
    return project(f.mish(output/count), 951, size=41)[0].numpy()


def check(checkpoint, model, audio, groups):
    if checkpoint.stat().st_size != SIZE:
        raise ValueError("Wrong checkpoint size")
    with checkpoint.open("rb") as src:
        if hashlib.file_digest(src, "sha256").hexdigest() != SHA256:
            raise ValueError("Unverified checkpoint")
        with zipfile.ZipFile(src) as archive:
            ref = reference(archive, audio)
    gc.collect()
    graph = Encoder(model)(audio)
    if ref.shape != graph.shape or not np.isfinite(ref).all() or not np.isfinite(graph).all():
        raise ValueError("Invalid logits")
    difference = abs(ref-graph)
    ref_bounds, got = align(ref, groups), align(graph, groups)
    offsets = [abs(a-b) for left, right in zip(ref_bounds, got, strict=True)
               for x, y in zip(left, right, strict=True) for a, b in zip(x, y, strict=True)]
    return dict(frames=len(ref), max_logit_diff=float(difference.max()),
                mean_logit_diff=float(difference.mean()),
                top1_changes=int((ref.argmax(1) != graph.argmax(1)).sum()),
                boundaries=len(offsets), changed=sum(d != 0 for d in offsets), max_ms=max(offsets))


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("checkpoint", type=Path)
    p.add_argument("model", type=Path)
    p.add_argument("manifest", type=Path)
    p.add_argument("index", type=int)
    args = p.parse_args()
    if args.manifest.stat().st_size > 16_000_000:
        raise ValueError("Manifest too large")
    item = json.loads(args.manifest.read_text())[args.index]
    path = args.manifest.parent / item["pcm"]
    if (path.resolve().parent != args.manifest.parent.resolve() or path.suffix != ".s16"
            or not 640 <= path.stat().st_size <= MAX_SAMPLES*2):
        raise ValueError("PCM out of bounds")
    audio = np.fromfile(path, "<i2").astype(np.float32)/32768
    groups = [g for line in item["lines"] for _, _, g in reading(line["text"])]
    t.set_num_threads(3)
    t.set_num_interop_threads(1)
    result = check(args.checkpoint, args.model, audio, groups)
    print(json.dumps(result))
    if result["changed"] or result["max_logit_diff"] > 0.01:
        raise SystemExit(1)
