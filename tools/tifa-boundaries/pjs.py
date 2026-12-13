#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""PJS v1: estimate timings from a known pronunciation. Never pass times to TIFA."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import statistics
import subprocess
import time
import wave
import zipfile

import compare


def archive(path, digest):
    with path.open("rb") as source:
        if hashlib.file_digest(source, "sha256").hexdigest() != digest:
            raise ValueError("archive-checksum")
    return zipfile.ZipFile(path)


def labels(source, tag):
    rows = source.read("pjs-manual-labels-022d09bffeda9ca122d59a9e5ebfcedd98f5709a/v1/" +
                       tag + ".lab").decode().splitlines()
    result = []
    for i, row in enumerate(rows):
        start, end, phone = row.split()
        if phone != "pau":
            name = "ja/" + (phone if phone == "N" else phone.lower())
            result.append((name, int(start) / 10000, int(end) / 10000, i))
    return result


def recording(source, tag):
    raw = source.read(f"PJS_corpus_ver1.1/{tag}/{tag}_song.wav")
    with wave.open(io.BytesIO(raw)) as f:
        if (f.getframerate(), f.getnchannels(), f.getsampwidth()) != (48000, 1, 3):
            raise ValueError("unexpected-pcm-format")
        samples = f.getnframes()
        pcm = f.readframes(samples)
    if len(pcm) != samples * 3:
        raise ValueError("truncated-audio")
    result = bytearray(samples * 2)
    result[0::2], result[1::2] = pcm[1::3], pcm[2::3]
    return bytes(result)


def infer(command, pcm, phones):
    request = json.dumps(dict(samples=len(pcm) // 2, phones=phones)).encode()
    before = time.monotonic()
    proc = subprocess.run(command, input=request + b"\n" + pcm, timeout=45,
                          capture_output=True, check=True)
    elapsed = time.monotonic() - before
    packet = json.loads(proc.stdout)
    spans = packet["spans"]
    if (len(spans) != len(phones) or any(not 0 <= s < e <= len(pcm) // 96 for s, e in spans)
            or any(e > s for (_, e), (s, _) in zip(spans, spans[1:]))):
        raise ValueError("bad-output")
    return spans, elapsed, packet["peak_kib"]


def describe(data):
    values = sorted(abs(value) for value in data)
    if not values:
        return {"n": 0}
    result = dict(n=len(values), mean=statistics.mean(values),
                  median=statistics.median(values), maximum=values[-1])
    for p in (90, 95, 99):
        result[f"p{p}"] = values[(len(values) * p - 1) // 100]
    for t in (100, 250, 500, 1000):
        result[f"ge_{t}_ms"] = sum(v >= t for v in values)
    return result


def measure(directory, probe, audio, manual):
    command = compare.command(directory, probe)
    errors = ([], [])
    seconds, rtf, rss = [], [], []
    excluded = failures = 0
    for i in range(1, 101):
        tag = f"pjs{i:03d}"
        rows = labels(manual, tag)
        pcm = recording(audio, tag)
        if len(pcm) > 30 * 96000:
            excluded += 1
            continue
        try:
            spans, elapsed, peak = infer(command, pcm, [row[0] for row in rows])
        except (ValueError, subprocess.SubprocessError):
            failures += 1
            continue
        seconds.append(elapsed)
        rtf.append(elapsed * 96000 / len(pcm))
        rss.append(peak)
        for j in (0, 1):
            errors[j].extend(pred[j] - ref[j + 1] for pred, ref in zip(spans, rows))
    print(json.dumps(dict(success=len(seconds), duration_excluded=excluded, failed=failures,
                          start_ms=describe(errors[0]), end_ms=describe(errors[1]),
                          total_seconds=sum(seconds), median_rtf=statistics.median(rtf) if rtf else None,
                          peak_kib=max(rss, default=None))))
    return int(failures > 0)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("directory", "probe", "pjs_zip", "labels_zip"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    with archive(args.pjs_zip, "683c00253ee35a62d50de0375bb9d8e003a74338d4ce3495ac3f7ad096abc1ca") as a, \
            archive(args.labels_zip, "26ae51878467e444049b690dbd41181a10fb48d2152efe18f168ff60f909ea80") as b:
        raise SystemExit(measure(args.directory, args.probe, a, b))
