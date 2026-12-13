#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Score laboratory whole-song ablations. Only anonymous metrics go to stdout."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
from time import monotonic

import long_song as song

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from benchmark_boundaries import BASELINE, boundaries, paired, summaries
from benchmark_lyrics import infer, inputs

METHODS = ("solo", "activity", "stage", "selective", "alternate")


def read_pcm(manifest, entry):
    name = Path(entry["pcm"])
    if name.name != str(name) or (manifest.parent / name).is_symlink():
        raise ValueError("local filename required")
    return inputs(entry, manifest.parent, False)[0][1]


def readings(args, rows):
    if args.phones:
        return [dict(phones=["ja/" + p["phone"] for p in row["phones"]], words=[], morae=[])
                for row in rows]
    request = [dict(text=row["text"], overrides=row.get("overrides", [])) for row in rows]
    command = [args.reader.resolve()]
    if args.english:
        command.append(args.english.resolve())
    raw = subprocess.run(command, input=json.dumps(request).encode(), capture_output=True,
                         timeout=30, check=True)
    entries = json.loads(raw.stdout)
    if len(entries) != len(rows):
        raise ValueError("reading count")
    return entries


def measure(args, rows, pcm, coarse, method):
    standalone = method in ("solo", "activity")
    start = monotonic()
    cold = os.times()
    entries = readings(args, rows)
    unsupported = sum(not song.eligible(r) for r in entries)
    if unsupported == len(rows) or standalone and unsupported:
        return dict(status="unsupported", unsupported_lines=unsupported), None
    with song.session(args.worker.resolve(), args.archive) as (worker, pid):
        init = monotonic() - start
        result, calls, selected = song.align(pcm, entries, worker, coarse=None if standalone else coarse,
                                             selective=method == "selective",
                                             alternate=method == "alternate", acoustic=method == "activity")
        status = Path(f"/proc/{pid}/status").read_text()
        rss = next((int(s.split()[1]) for s in status.splitlines() if s.startswith("VmHWM:")), None)
    elapsed = monotonic() - start
    now = os.times()
    metrics = dict(status="ok" if any(result) else "rejected" if selected else "no-targets",
                   windows=len(calls), targets=selected, returned=sum(map(bool, result)),
                   unsupported_lines=unsupported, initialization_s=round(init, 4), worker_peak_kib=rss,
                   alternatives=sum(bool(r and r["alternative"]) for r in result),
                   helper_cpu_s=round(now.children_user + now.children_system -
                                      cold.children_user - cold.children_system, 3),
                   pass_s=round(elapsed, 4), pass_rtf=round(elapsed * 32000 / len(pcm), 6))
    return metrics, result


def exact_labels(rows, predicted):
    """A shifted identical symbol is not necessarily the original occurrence."""
    if predicted is not None:
        predicted = [dict(row) if row else None for row in predicted]
        for ref, got in zip(rows, predicted, strict=True):
            if got and "phones" in ref:
                symbols = ["ja/" + phone["phone"] for phone in ref["phones"]]
                if symbols != [phone["phone"] for phone in got.get("phones", [])]:
                    got["phones"] = []
                else:
                    got["phones"] = [dict(p, phone=p["phone"].removeprefix("ja/"))
                                     for p in got["phones"]]
    return boundaries(rows, predicted)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--helper", type=Path, required=True)
    parser.add_argument("--model", type=Path, required=True, help="w2v-BERT data file")
    parser.add_argument("--worker", type=Path, required=True, help="swiftify-tifa")
    parser.add_argument("--archive", type=Path, required=True, help="pinned TIFA ST archive")
    parser.add_argument("--english", type=Path, help="optional local pronunciation TSV; not an English model")
    parser.add_argument("--method", action="append", choices=METHODS)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--reader", type=Path, help="tifa-reading Rust example")
    mode.add_argument("--phones", action="store_true", help="oracle route: use annotation symbols only")
    args = parser.parse_args()
    cases = json.loads(args.manifest.read_text())
    if not isinstance(cases, list) or not cases:
        raise ValueError("manifest")
    failed = False
    for i, entry in enumerate(cases, 1):
        rows = entry["lines"]
        boundaries(rows, None)
        pcm = read_pcm(args.manifest, entry)
        request = dict(id=1, job="timing", device="cpu", modelId=BASELINE, model=str(args.model.resolve()),
                       samples=len(pcm) // 2, threads=3, lines=[row["text"] for row in rows])
        result, seconds, rss = infer(args.helper.resolve(), json.dumps(request).encode() + b"\n" + pcm, 300)
        if not result.get("result") or result.get("_actual_device") != "cpu":
            print(json.dumps(dict(case=i, method=BASELINE, status="failed")))
            failed = True
            continue
        coarse = result["result"]["lines"]
        reference = boundaries(rows, coarse)
        print(json.dumps(dict(case=i, method=BASELINE, status="ok", seconds=seconds,
                              peak_kib=rss, metrics=summaries(reference)), allow_nan=False))
        for method in args.method or METHODS:
            try:
                outcome, predicted = measure(args, rows, pcm, coarse, method)
                diffs = exact_labels(rows, predicted)
                print(json.dumps(dict(case=i, method=method, oracle=args.phones,
                                      metrics=summaries(diffs), paired=paired(reference, diffs),
                                      **outcome), allow_nan=False))
            except (ValueError, OSError, subprocess.SubprocessError):
                print(json.dumps(dict(case=i, method=method, status="failed")))
                failed = True
    return int(failed)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, KeyError, OSError, IndexError, TypeError, AttributeError):
        sys.exit("Invalid local manifest, model or worker response")
