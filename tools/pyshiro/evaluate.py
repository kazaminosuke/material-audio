# SPDX-License-Identifier: GPL-3.0-or-later
"""Evaluate Japanese v2 on the PJS manual-label corpus. No downloads/uploads.

This is conditional on the known *sequence* of phonemes (including pauses).
It is not an automatic pronunciation test or a substitute for real lyrics.
"""

import argparse
import hashlib
import io
import json
import math
from pathlib import Path
import statistics
import subprocess
import time
import wave
import zipfile

PJS_SHA = "683c00253ee35a62d50de0375bb9d8e003a74338d4ce3495ac3f7ad096abc1ca"
LAB_SHA = "26ae51878467e444049b690dbd41181a10fb48d2152efe18f168ff60f909ea80"
MODEL_SHA = "f85cb3106ae7a380ecd22de7bcdd67aaa0d31c1fd35c3884bb95b68efce55a3f"
LAB_ROOT = "pjs-manual-labels-022d09bffeda9ca122d59a9e5ebfcedd98f5709a/v1"


def check(path, expected):
    with path.open("rb") as source:
        if hashlib.file_digest(source, "sha256").hexdigest() != expected:
            raise ValueError(f"SHA-256 mismatch: {path.name}")


def annotation(archive, key):
    rows = archive.read(f"{LAB_ROOT}/{key}.lab").decode("ascii").splitlines()
    phones, times = [], []
    for row in rows:
        start, end, label = row.split()
        if int(start) != (times[-1] if times else 0) or int(start) >= int(end):
            raise ValueError(f"invalid HTK intervals: {key}")
        phones.append(label)
        times.append(int(end))
    return phones, [t / 10000.0 for t in times]


def resample(archive, key):
    raw = archive.read(f"PJS_corpus_ver1.1/{key}/{key}_song.wav")
    with wave.open(io.BytesIO(raw), "rb") as wav:
        if (wav.getframerate(), wav.getsampwidth(), wav.getnchannels()) != (48000, 3, 1):
            raise ValueError(f"unexpected wave format: {key}")
    return subprocess.run(
        ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error",
         "-threads", "1", "-filter_threads", "1", "-f", "wav", "-i", "pipe:0",
         "-ar", "16000", "-ac", "1", "-f", "s16le", "pipe:1"],
        input=raw, stdout=subprocess.PIPE, check=True, timeout=15,
    ).stdout


def run(args, phones, audio):
    data = (" ".join(phones) + "\n").encode("ascii") + audio
    t0 = time.perf_counter()
    proc = subprocess.run(
        ["/usr/bin/time", "-f", "%M", str(args.exe.resolve()), str(args.model.resolve())],
        input=data, capture_output=True, timeout=30, check=True,
    )
    elapsed = time.perf_counter() - t0
    rss = int(proc.stderr.decode("ascii").strip())
    ends = [int(t) for t in proc.stdout.splitlines()]
    if (len(ends) != len(phones) or ends[-1] != len(audio) // 160 * 5
            or any(b <= a for a, b in zip([0] + ends, ends))):
        raise ValueError("invalid native decoder output")
    return ends, elapsed, rss


def metrics(values):
    if not values:
        return {"n": 0}
    ordered = sorted(values)
    return {
        "n": len(values), "mean": round(statistics.mean(values), 4),
        "median": round(statistics.median(values), 4),
        **{f"p{p}": round(ordered[math.ceil(p / 100 * len(ordered)) - 1], 4)
           for p in (90, 95, 99)},
        "max": round(ordered[-1], 4),
    }


def errors(values):
    return {**metrics(values),
            **{f"at_least_{threshold}_ms": sum(e >= threshold for e in values)
               for threshold in (100, 250, 500, 1000)}}


def deviations(phones, target, actual):
    # Include all non-pause sounds. With v1, upper case vowels are devoiced.
    starts = [0] + actual[:-1]
    known = [0] + target[:-1]
    ix = [n for n, ph in enumerate(phones) if ph != "pau"]
    return {
        "onsets_ms": [abs(starts[n] - known[n]) for n in ix],
        "ends_ms": [abs(actual[n] - target[n]) for n in ix],
        "internal_ms": [abs(t - a) for t, a in zip(target[:-1], actual[:-1])],
        "first_voice_ms": [abs(starts[ix[0]] - known[ix[0]])],
        "last_voice_ms": [abs(actual[ix[-1]] - target[ix[-1]])],
    }


def summarize(rows):
    n = len(rows)
    valid = [r for r in rows if "errors" in r]
    summary = {"clips": n, "failed": n - len(valid)}
    if not valid:
        return summary
    for k in valid[0]["errors"]:
        summary[k] = errors([e for row in valid for e in row["errors"][k]])
    summary["per_clip_onset_mae_ms"] = metrics(
        [statistics.mean(r["errors"]["onsets_ms"]) for r in valid])
    for k in ("duration_s", "elapsed_s", "rtf", "maxrss_kib"):
        summary[k] = metrics([r[k] for r in valid])
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("exe", "model", "audio", "labels"):
        parser.add_argument("--" + name, required=True, type=Path)
    parser.add_argument("--clips", default=100, type=int, choices=range(1, 101), metavar="N")
    parser.add_argument("--local-details", type=Path,
                        help="Optional private output for paired analysis; never distribute.")
    args = parser.parse_args()
    check(args.audio, PJS_SHA)
    check(args.labels, LAB_SHA)
    check(args.model, MODEL_SHA)
    rows = []
    with zipfile.ZipFile(args.audio) as audio, zipfile.ZipFile(args.labels) as labels:
        for number in range(1, args.clips + 1):
            key = f"pjs{number:03}"
            phones, target = annotation(labels, key)
            samples = resample(audio, key)
            seconds = len(samples) / 32000
            row = {"clip": number, "duration_s": seconds}
            try:
                ends, elapsed, rss = run(args, phones, samples)
                row.update(errors=deviations(phones, target, ends), ends=ends,
                           elapsed_s=elapsed, rtf=elapsed / seconds, maxrss_kib=rss)
            except (ValueError, subprocess.SubprocessError) as exc:
                row["error"] = type(exc).__name__
            rows.append(row)
    if args.local_details:
        with args.local_details.open("x", encoding="utf-8") as out:
            json.dump(rows, out)
    print(json.dumps({
        "all": summarize(rows),
        "up_to_20_s": summarize([r for r in rows if r["duration_s"] <= 20]),
        "longer": summarize([r for r in rows if r["duration_s"] > 20]),
    }, indent=2))
    if any("error" in row for row in rows):
        raise SystemExit(1)


if __name__ == "__main__":
    main()

