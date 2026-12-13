#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare local swiftify-ai models with labelled 16 kHz PCM. No network or text in reports."""

import argparse
import json
import math
from pathlib import Path
import statistics
import subprocess
import sys
from threading import Event, Thread
from time import monotonic


def errors(signed, total):
    """Absolute errors, never recentered using the reference."""
    result = {"matched": len(signed), "total": total}
    if not signed:
        return result
    ordered = sorted(map(abs, signed))
    result.update(mean_ms=round(statistics.mean(ordered), 2), median_ms=statistics.median(ordered),
                  bias_ms=statistics.median(signed), p95_ms=ordered[math.ceil(.95 * len(ordered)) - 1],
                  max_ms=ordered[-1])
    for threshold in (200, 500, 1000):
        result[f"over_{threshold}_ms"] = sum(v > threshold for v in ordered)
    return result


def measure(lines, predicted, correction):
    """Word starts match by UTF-16 onset, not ordinal position or nearest time."""
    if len(lines) != len(predicted):
        raise ValueError("different line counts")
    starts, words, baseline, confident, uncertain = [], [], [], [], []
    total_words = unheard = harmed = helped = 0
    for ref, got in zip(lines, predicted):
        difference = got["start"] - ref["start_ms"]
        starts.append(difference)
        if not got["heard"]:
            unheard += 1
        elif got["confidence"] >= .85:
            confident.append(difference)
        else:
            uncertain.append(difference)
        if correction:
            before = ref["known_ms"] - ref["start_ms"]
            baseline.append(before)
            harmed += abs(difference) > abs(before) + 100
            helped += abs(before) > abs(difference) + 100
        offsets = {word["at"]: word["start"] for word in got["words"]}
        for word in ref.get("words", []):
            total_words += 1
            if word["at"] in offsets:
                words.append(offsets[word["at"]] - word["start_ms"])
    result = {"line": errors(starts, len(lines)), "word": errors(words, total_words),
              "unheard": unheard, "confidence_ge_085": errors(confident, len(confident)),
              "confidence_lt_085": errors(uncertain, len(uncertain))}
    if correction:
        result.update(before=errors(baseline, len(lines)), harmed_over_100_ms=harmed,
                      helped_over_100_ms=helped)
    return result


def infer(helper, payload, timeout):
    """One cold CPU worker at a time. Sample only that worker's high-water mark."""
    start = monotonic()
    stop = Event()
    peak = None
    with subprocess.Popen([helper], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL) as process:
        def sample():
            nonlocal peak
            status = Path(f"/proc/{process.pid}/status")
            while not stop.is_set():
                try:
                    for line in status.read_text().splitlines():
                        if line.startswith("VmHWM:"):
                            peak = max(peak or 0, int(line.split()[1]))
                except OSError:
                    return
                stop.wait(.025)
        monitor = Thread(target=sample)
        monitor.start()
        try:
            output, _ = process.communicate(payload, timeout=timeout)
            response = json.loads(output.splitlines()[-1]) if output and not process.returncode else {}
        except subprocess.TimeoutExpired:
            process.kill()
            process.communicate()
            response = {"error": "timeout"}
        finally:
            stop.set()
            monitor.join()
    return response, round(monotonic() - start, 3), peak


def benchmark(helper, model_id, model_path, pcm, lines, threads, correction, timeout):
    if len(pcm) % 2 or not 32_000 <= len(pcm) <= 900 * 32_000 or not lines:
        raise ValueError("need 1–900 s mono s16le at 16 kHz, and at least one labelled line")
    request = dict(id=1, job="timing", device="cpu", modelId=model_id, model=str(model_path),
                   threads=threads, samples=len(pcm) // 2, lines=[line["text"] for line in lines])
    if correction:
        request["known"] = [line["known_ms"] for line in lines]
    response, seconds, peak = infer(helper, json.dumps(request).encode() + b"\n" + pcm, timeout)
    report = dict(model=model_id, model_bytes=model_path.stat().st_size, threads=threads,
                  mode="correct" if correction else "generate", seconds=seconds,
                  peak_rss_kib=peak, audio_ms=len(pcm) // 32, line_count=len(lines))
    result = response.get("result")
    if not result:
        # Never include paths, text or arbitrary subprocess messages.
        error = response.get("error", "process").split(":")[0]
        report["status"] = error if error in ("timeout", "model", "no-words", "too-many-words") else "failed"
    elif correction and not result["anchored"]:
        report["status"] = "rejected"
    else:
        report.update(status="ok", confidence=round(result["confidence"], 4),
                      **measure(lines, result["lines"], correction))
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("helper", type=Path)
    parser.add_argument("manifest", help="local JSON array of {pcm,lines}; '-' for stdin")
    parser.add_argument("--model", action="append", required=True, metavar="MODEL_ID=PATH")
    parser.add_argument("--threads", type=int, choices=range(1, 5), default=1)
    parser.add_argument("--timeout", type=int, default=300)
    args = parser.parse_args()
    models = {}
    for pair in args.model:
        name, sep, path = pair.partition("=")
        if name not in {"hubert-ja", "mms-300m", "w2v-bert-lyrics", "wav2vec2-en-960h"} or not sep or not Path(path).is_file():
            parser.error("expected timing model id and an existing local file")
        models[name] = Path(path)
    source = Path(args.manifest)
    entries = json.loads(source.read_text()) if args.manifest != "-" else json.load(sys.stdin)
    for index, entry in enumerate(entries, 1):
        lines = entry["lines"]
        audio = source.parent / entry["pcm"]
        if audio.stat().st_size > 900 * 32_000:
            parser.error("clip exceeds 15 minutes")
        pcm = audio.read_bytes()
        for correction in (False, True):
            if correction and not all("known_ms" in line for line in lines):
                continue
            for model_id, path in models.items():
                trial = benchmark(args.helper.resolve(), model_id, path, pcm, lines,
                                  args.threads, correction, args.timeout)
                print(json.dumps({"case": index, **trial}, allow_nan=False), flush=True)


if __name__ == "__main__":
    main()
