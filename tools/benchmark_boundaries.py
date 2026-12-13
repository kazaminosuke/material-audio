#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Offline paired Swiftify singing benchmark; emit metrics, never text, paths or label times."""

import argparse
from copy import deepcopy
from collections import defaultdict
import json
from pathlib import Path
import statistics

from benchmark_lyrics import infer, inputs, nvidia_status


# Explicit model names only: do not print arbitrary input strings in a report.
BASELINE = "w2v-bert-lyrics"
MODELS = {BASELINE, "hubert-ja", "mms-300m", "echora-kara-300m"}
SOURCES = {"human", "renderer", "provider", "other"}
THRESHOLDS = (100, 250, 500, 1000)
STATUS = {"ok", "rejected", "unsupported", "timeout", "failed", "device-mismatch",
          "cpu-only-model", "driver-unavailable", "nvidia-not-selected", "insufficient-vram"}


def checked_integer(x, minimum=0):
    if type(x) is not int or x < minimum:
        raise ValueError("invalid integer")
    return x


def stats(values, total):
    """Absolute ms, nearest-rank percentiles. An abstention is never a 0 ms hit."""
    count = len(values)
    if not 0 <= count <= total:
        raise ValueError("invalid coverage")
    out = {"matched": count, "total": total, "missing": total - count,
           "missing_rate": round((total - count) / total, 6) if total else None}
    if count:
        absolute = sorted(map(abs, values))
        out.update(mean_ms=round(statistics.mean(absolute), 3), median_ms=statistics.median(absolute),
                   signed_mean_ms=round(statistics.mean(values), 3), max_ms=absolute[-1])
        for p in (90, 95, 99):
            out[f"p{p}_ms"] = absolute[(count * p - 1) // 100]
        for t in THRESHOLDS:
            n = sum(d >= t for d in absolute)
            out[f"ge_{t}_ms"] = n
            out[f"ge_{t}_rate"] = round(n / count, 6)
    return out


def mark(row, ref):
    """Unavailable ends and starts are different from measuring a zero-length unit."""
    a, b = ("start_ms", "end_ms") if ref else ("start", "end")
    start = checked_integer(row[a])
    end = checked_integer(row[b], start) if b in row else None
    return start, end


def positions(tokens, width):
    """Index a non-overlapping UTF-16 segmentation; join only contiguous whole pieces."""
    by_start = {}
    last = 0
    for token in tokens:
        at = checked_integer(token["at"], last)
        end = at + checked_integer(token["length"], 1)
        if end > width:
            raise ValueError("piece outside text")
        last = end
        by_start[at] = end, mark(token, False)
    return by_start


def span(pieces, at, length):
    if at not in pieces:
        return None, None
    limit = at + length
    start = pieces[at][1][0]
    while at < limit:
        if at not in pieces:
            return start, None
        at, (_, end) = pieces[at]
    # An estimated start may still match if the token swallows a later reference.
    return start, end if at == limit else None


def boundaries(reference, prediction):
    """Keep an opaque key per reference item for exact paired comparisons."""
    if not reference or (prediction is not None and len(reference) != len(prediction)):
        raise ValueError("different line counts")
    output = defaultdict(dict)

    def record(level, index, expected, measured):
        for kind, truth, found in zip(("start", "end"), mark(expected, True), measured):
            if truth is not None:
                output[f"{level}_{kind}"][index] = None if found is None else found - truth

    for i, line in enumerate(reference):
        got = prediction[i] if prediction is not None else None
        if got is not None and type(got.get("heard")) is not bool:
            raise ValueError("missing recognition state")
        if not got or not got["heard"]:
            got = {}
        record("line", i, line, mark(got, False) if got else (None, None))
        width = len(line["text"].encode("utf-16-le")) // 2
        words = positions(got.get("words", []), width)
        for level, name in (("word", "words"), ("mora", "morae"), ("syllable", "syllables")):
            pieces = words if name == "words" or name not in got else positions(got[name], width)
            previous = 0
            for j, unit in enumerate(line.get(name, [])):
                at = checked_integer(unit["at"], previous)
                length = checked_integer(unit["length"], 1)
                previous = at + length
                if previous > width:
                    raise ValueError("reference outside text")
                record(level, (i, j), unit, span(pieces, at, length))
        # Phone indices refer to the *given* phoneme string, not predicted nearest times.
        phones = {}
        for token in got.get("phones", []):
            pos = checked_integer(token["index"])
            if pos in phones:
                raise ValueError("duplicate phone")
            phones[pos] = token
        for j, token in enumerate(line.get("phones", [])):
            if checked_integer(token["index"]) != j or not token["phone"]:
                raise ValueError("invalid phone index")
            item = phones.get(j)
            matched = item and item["phone"] == token["phone"]
            record("phone", (i, j), token, mark(item, False) if matched else (None, None))
    return dict(output)


def summaries(diffs):
    return {kind: stats([v for v in group.values() if v is not None], len(group))
            for kind, group in diffs.items()}


def paired(baseline, candidate):
    """Compare the exact same successful boundaries and expose dropped coverage separately."""
    if baseline.keys() != candidate.keys():
        raise ValueError("unpaired levels")
    report = {}
    for level, left in baseline.items():
        right = candidate[level]
        if left.keys() != right.keys():
            raise ValueError("unpaired boundaries")
        common = [k for k in left if left[k] is not None and right[k] is not None]
        report[level] = {"baseline": stats([left[k] for k in common], len(left)),
                         "candidate": stats([right[k] for k in common], len(right))}
    return report


def correction_impact(reference, diffs):
    """Estimate a keep-original fallback, not an assertion about UI behaviour."""
    starts = diffs["line_start"]
    if set(starts) != set(range(len(reference))):
        raise ValueError("unpaired correction")
    before = [checked_integer(line["known_ms"]) - checked_integer(line["start_ms"])
              for line in reference]
    after = [original if starts[i] is None else starts[i] for i, original in enumerate(before)]
    gains = [abs(a) - abs(b) for a, b in zip(before, after)]
    return dict(original=stats(before, len(before)), with_fallback=stats(after, len(after)),
                kept_on_missing=sum(d is None for d in starts.values()),
                improved=sum(d > 0 for d in gains), unchanged=sum(d == 0 for d in gains),
                harmed=sum(d < 0 for d in gains), harmed_ge_100_ms=sum(d <= -100 for d in gains))


def terminal_refinement(baseline, candidate=None, *, remove_tail=False):
    """Pre-registered endpoint experiment only, not a production model selector.

    No label input. A missing partner/case keeps every original time. The simple
    control subtracts the UI hold only where it is not censored by the next line.
    """
    if candidate is not None and len(candidate) != len(baseline):
        raise ValueError("unpaired lines")
    preview = deepcopy(baseline)
    edits = 0
    for i, row in enumerate(preview):
        if not row["heard"] or not row["words"]:
            continue
        last = row["words"][-1]
        if row["end"] != last["end"]:
            continue
        if remove_tail:
            if i + 1 < len(baseline) and row["end"] >= baseline[i + 1]["start"]:
                continue
            new = max(last["start"], row["end"] - 300)
        else:
            if candidate is None:
                continue
            other = candidate[i]
            if not other["heard"] or abs(row["start"] - other["start"]) > 200:
                continue
            # Use a terminal reading piece first when the aligner emits both a
            # lexical word and its morae. Never use the reference segmentation.
            endings = [tokens[-1] for tokens in (other.get("morae"), other.get("words")) if tokens]
            aligned = next((u for u in endings if (u["at"], u["length"]) ==
                            (last["at"], last["length"])), None)
            if not aligned or abs(last["start"] - aligned["start"]) > 200:
                continue
            new = aligned["end"]
            if not (60 <= new - aligned["start"] <= 2400 and 100 <= row["end"] - new <= 900
                    and new - last["start"] >= 60):
                continue
        if new < row["end"]:
            last["end"] = row["end"] = new
            edits += 1
    return preview, edits


def combined(cases):
    return {level: {(i, k): v for i, case in enumerate(cases)
                    for k, v in case.get(level, {}).items()}
            for level in sorted(set().union(*cases))}


def aggregate(trials):
    """Keep song-to-song spread separate from pooled error of individual events."""
    if not trials:
        raise ValueError("empty group")
    counts = defaultdict(int)
    for trial, _ in trials:
        if trial["status"] not in STATUS:
            raise ValueError("unknown status")
        counts[trial["status"]] += 1
    hits = [(row, diffs) for row, diffs in trials if row["status"] == "ok"]
    merged = combined([diffs for _, diffs in trials])
    metrics = summaries(merged)
    for level, result in metrics.items():
        means = [statistics.mean(values) for _, diffs in hits
                 if (values := [abs(v) for v in diffs.get(level, {}).values() if v is not None])]
        if means:
            result["case_count"] = len(means)
            result["case_mae_mean_ms"] = round(statistics.mean(means), 3)
            result["case_mae_std_ms"] = round(statistics.pstdev(means), 3)
            result["worst_case_mae_ms"] = round(max(means), 3)
    measures = {}
    for key in ("seconds", "rtf", "peak_rss_kib", "peak_vram_kib"):
        good = [row[key] for row, _ in hits if row.get(key) is not None]
        if good:
            measures[key] = {"n": len(good), "median": statistics.median(good), "max": max(good)}
    failed = sum(n for key, n in counts.items() if key in {"failed", "timeout", "device-mismatch"})
    return dict(cases=len(trials), status_counts=dict(counts), failure_rate=round(failed / len(trials), 6),
                no_result_rate=round(1 - len(hits) / len(trials), 6),
                successful_runtime=measures, boundaries=metrics)


def trial(helper, model, path, device, pcm, lines, correction, threads, timeout):
    """Send no reference annotations to the worker other than the optional correction input."""
    report = dict(model=model, model_bytes=path.stat().st_size, audio_ms=len(pcm) / 32,
                  device=device, actual_device=None, seconds=None, rtf=None, threads=threads,
                  peak_rss_kib=None, peak_vram_kib=None)

    def refuse(status):
        return dict(report, status=status), boundaries(lines, None)

    if device == "nvidia":
        status = nvidia_status(helper, timeout) if model == BASELINE else "cpu-only-model"
        if status:
            return refuse(status)
    request = dict(id=1, job="timing", device="gpu" if device == "nvidia" else "cpu",
                   modelId=model, model=str(path), threads=threads, samples=len(pcm) // 2,
                   lines=[line["text"] for line in lines])
    if correction:
        request["known"] = [checked_integer(line["known_ms"]) for line in lines]
    reply, seconds, rss = infer(helper, json.dumps(request).encode() + b"\n" + pcm, timeout,
                                gpu=device == "nvidia")
    actual = reply.get("_actual_device", "unknown")
    report.update(seconds=seconds, rtf=round(seconds * 32_000 / len(pcm), 6), peak_rss_kib=rss,
                  peak_vram_kib=reply.get("_vram_kib"), actual_device=actual)
    result = reply.get("result")
    if not result:
        status = str(reply.get("error", "failed")).split(":")[0]
        if status in ("unsupported", "unsupported-text", "unsupported-language") or (
                model == "echora-kara-300m" and status == "no-words"):
            return refuse("unsupported")
        return refuse("timeout" if status == "timeout" else "failed")
    if not isinstance(result, dict):
        return refuse("failed")
    if ((device == "nvidia" and actual != "nvidia-vulkan")
            or (device == "cpu" and actual != "cpu")):
        return refuse("device-mismatch")
    if correction and result.get("anchored") is not True:
        return refuse("rejected")
    try:
        if not isinstance(result["lines"], list):
            return refuse("failed")
        return dict(report, status="ok"), boundaries(lines, result["lines"])
    except (KeyError, ValueError, TypeError, AttributeError):
        return refuse("failed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("helper", type=Path)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--model", action="append", required=True, metavar="ID=PATH")
    parser.add_argument("--threads", type=int, choices=range(1, 5), default=1)
    parser.add_argument("--device", choices=("cpu", "nvidia"), default="cpu")
    parser.add_argument("--timeout", type=int, default=300)
    parser.add_argument("--correct", action="store_true", help="use input known_ms on every line")
    args = parser.parse_args()
    if args.timeout <= 0:
        parser.error("invalid timeout")
    models = {}
    for setting in args.model:
        name, _, path = setting.partition("=")
        if name not in MODELS or name in models or not Path(path).is_file():
            parser.error("unknown or duplicate model or missing local weights")
        models[name] = Path(path).resolve()
    if BASELINE not in models:
        parser.error("include w2v-bert-lyrics as baseline")
    groups = defaultdict(lambda: defaultdict(list))
    try:
        entries = json.loads(args.manifest.read_text())
        if not isinstance(entries, list) or not entries:
            raise ValueError("empty manifest")
        for index, entry in enumerate(entries, 1):
            source = entry["source"]
            if source not in SOURCES:
                raise ValueError("invalid source")
            lines = entry["lines"]
            boundaries(lines, None)
            pcm = inputs(entry, args.manifest.parent, False)[0][1]
            for name, path in models.items():
                row, diffs = trial(args.helper.resolve(), name, path, args.device, pcm,
                                   lines, args.correct, args.threads, args.timeout)
                if args.correct:
                    row["correction_impact"] = correction_impact(lines, diffs)
                groups[source][name].append((row, diffs))
                print(json.dumps(dict(case=index, source=source, correction=args.correct, **row,
                                      boundaries=summaries(diffs)), allow_nan=False), flush=True)
        for source, group in groups.items():
            baseline = combined([d for _, d in group[BASELINE]])
            for name, observations in group.items():
                report = dict(summary=True, model=name, source=source, correction=args.correct,
                              **aggregate(observations))
                if name != BASELINE:
                    report["paired"] = paired(baseline, combined([d for _, d in observations]))
                print(json.dumps(report, allow_nan=False))
    except (ValueError, OSError, KeyError, TypeError, AttributeError):
        parser.error("invalid local labels, audio, helper or response")


if __name__ == "__main__":
    main()
