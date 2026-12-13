# SPDX-License-Identifier: GPL-3.0-or-later
"""Evaluate Japanese v2 on the PJS manual-label corpus. No downloads/uploads.

Default: condition on the known sequence of phones, including pauses.
--kana: supply only score text and line breaks, not reference phones or times.
Neither case is a test of reading ordinary kanji or identifying a recording.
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
import xml.etree.ElementTree as ET
import zipfile

# Preselected in the shared benchmark by agreement of score and manual text,
# never by the aligner's error. One score item per mora on this subset.
KANA_SUBSET = (6, 14, 18, 24, 34, 36, 45, 49, 51, 63)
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


def decode(args, text, audio):
    data = (text + "\n").encode() + audio
    mode = ["--kana"] if args.kana else []
    t0 = time.perf_counter()
    proc = subprocess.run(
        ["/usr/bin/time", "-f", "%M", str(args.exe.resolve()), *mode, str(args.model.resolve())],
        input=data, capture_output=True, timeout=30, check=True,
    )
    elapsed = time.perf_counter() - t0
    rss = int(proc.stderr.decode("ascii").strip())
    return proc.stdout.splitlines(), elapsed, rss


def run(args, phones, audio):
    rows, elapsed, rss = decode(args, " ".join(phones), audio)
    ends = [int(t) for t in rows]
    if (len(ends) != len(phones) or ends[-1] != len(audio) // 160 * 5
            or any(b <= a for a, b in zip([0] + ends, ends))):
        raise ValueError("invalid native decoder output")
    return ends, elapsed, rss


def kana_case(archive, key, phones, times):
    """Use pauses *only* as line breaks. Keep the reference for scoring."""
    score = ET.fromstring(archive.read(f"PJS_corpus_ver1.1/{key}/{key}.musicxml"))
    parts = [item.text for item in score.findall(".//lyric/text")]
    lines, reference = [], []
    at, start, label = 0, None, ""
    for i, phone in enumerate(phones):
        if phone == "pau":
            if start is not None:
                raise ValueError("incomplete reference mora")
            if label:
                lines.append(label)
                label, at = "", 0
            continue
        if start is None:
            start = times[i - 1] if i else 0
        if phone in ("N", "a", "i", "u", "e", "o", "A", "I", "U", "E", "O"):
            if len(reference) >= len(parts):
                raise ValueError("score has too few notes")
            part = parts[len(reference)]
            width = len(part.encode("utf-16-le")) // 2
            # Round HTK to the same whole milliseconds as the app comparison.
            reference.append((len(lines), at, width, int(start + .5), int(times[i] + .5)))
            label += part
            at += width
            start = None
    if len(reference) != len(parts) or label or start is not None or not lines:
        raise ValueError("reference does not match selected score")
    return "|".join(lines), reference


def kana_deviations(reference, rows, max_ms):
    # The score sometimes ties a long vowel to the preceding syllable; the
    # decoder emits a distinct piece for ー. Join only complete UTF-16 spans.
    result = {"onsets_ms": [], "ends_ms": [], "line_starts_ms": [], "line_ends_ms": []}
    cursor = previous = 0
    ends = []
    for i, (line, at, width, start_ms, end_ms) in enumerate(reference):
        first = None
        covered = 0
        while covered < width:
            if cursor >= len(rows):
                raise ValueError("incomplete native kana output")
            row, offset, length, left, right = map(int, rows[cursor].split())
            if (row != line or offset != at + covered or not 0 < length <= width - covered
                    or not previous <= left < right <= max_ms):
                raise ValueError("invalid native kana output")
            if first is None:
                first = left
            previous = right
            covered += length
            cursor += 1
        ends.append(previous)
        a, b = abs(start_ms - first), abs(end_ms - previous)
        result["onsets_ms"].append(a)
        result["ends_ms"].append(b)
        if at == 0:
            result["line_starts_ms"].append(a)
        if i + 1 == len(reference) or reference[i + 1][0] != line:
            result["line_ends_ms"].append(b)
    if cursor != len(rows):
        raise ValueError("trailing native kana output")
    return result, ends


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
    parser.add_argument("--kana", action="store_true", help="Measure mora and line boundaries on ten scores")
    parser.add_argument("--clips", default=100, type=int, choices=range(1, 101), metavar="N")
    parser.add_argument("--local-details", type=Path,
                        help="Optional private output for paired analysis; never distribute.")
    args = parser.parse_args()
    check(args.audio, PJS_SHA)
    check(args.labels, LAB_SHA)
    check(args.model, MODEL_SHA)
    rows = []
    with zipfile.ZipFile(args.audio) as audio, zipfile.ZipFile(args.labels) as labels:
        subset = KANA_SUBSET[:args.clips] if args.kana else range(1, args.clips + 1)
        for number in subset:
            key = f"pjs{number:03}"
            phones, target = annotation(labels, key)
            samples = resample(audio, key)
            seconds = len(samples) / 32000
            row = {"clip": number, "duration_s": seconds}
            try:
                if args.kana:
                    text, reference = kana_case(audio, key, phones, target)
                    output, elapsed, rss = decode(args, text, samples)
                    offsets, ends = kana_deviations(reference, output, len(samples) // 32)
                else:
                    ends, elapsed, rss = run(args, phones, samples)
                    offsets = deviations(phones, target, ends)
                row.update(errors=offsets, ends=ends,
                           elapsed_s=elapsed, rtf=elapsed / seconds, maxrss_kib=rss)
            except (ValueError, subprocess.SubprocessError) as exc:
                row["error"] = type(exc).__name__
            rows.append(row)
    if args.local_details:
        with args.local_details.open("x", encoding="utf-8") as out:
            json.dump(rows, out)
    print(json.dumps({
        "unit": "mora" if args.kana else "phone",
        "all": summarize(rows),
        "up_to_20_s": summarize([r for r in rows if r["duration_s"] <= 20]),
        "longer": summarize([r for r in rows if r["duration_s"] > 20]),
    }, indent=2))
    if any("error" in row for row in rows):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
