#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Retrospective line-onset comparison, not an inference-time model selector.

Pipe one complete tools/benchmark_lyrics.py JSONL run into this tool. Specify
--independent-case N for each case with independently labelled line times;
do not concatenate runs (case numbers restart). Keep other cases, including
unverified TTML and labels reused as correction seeds, out of the comparison.
No audio, weights, text or paths are needed. Word boundaries, resource cost
and model-specific confidence do not enter this line-only diagnostic.
"""

import argparse
import json
import math
import sys
from collections import defaultdict

MUSIC = "w2v-bert-lyrics"
JAPANESE = "hubert-ja"
FRAME_MS = 20  # ai/src/timing.rs; avoid picking a winner for a sub-frame difference
GUARDS = ("mean_ms", "p95_ms", "max_ms", "over_200_ms", "over_500_ms", "over_1000_ms")


def metrics(row, count):
    if row["total"] != count or row["matched"] != count:
        raise ValueError
    for key in ("median_ms", *GUARDS):
        value = row[key]
        if type(value) not in (int, float) or not math.isfinite(value) or value < 0:
            raise ValueError
    return row


def improves(a, b):
    return (b["median_ms"] - a["median_ms"] >= FRAME_MS
            and all(a[key] <= b[key] for key in GUARDS))


def compare(pair, mode):
    if len(pair) != 2 or {row["model"] for row in pair} != {MUSIC, JAPANESE}:
        return {"abstain": "missing-or-repeated-model"}
    if any(row["status"] != "ok" for row in pair):
        return {"abstain": "failed-or-rejected"}
    if any(pair[0][key] != pair[1][key] for key in ("audio_ms", "line_count", "threads")):
        return {"abstain": "unpaired"}
    count = pair[0]["line_count"]
    if type(count) is not int or count <= 0:
        raise ValueError
    for row in pair:
        metrics(row["line"], count)
        if type(row["unheard"]) is not int or not 0 <= row["unheard"] <= count:
            raise ValueError
    if mode == "correct" and pair[0]["before"] != pair[1]["before"]:
        return {"abstain": "different-baselines"}
    for candidate, other in (pair, pair[::-1]):
        if candidate["unheard"] > other["unheard"] or 4 * candidate["unheard"] > count:
            continue
        if not improves(candidate["line"], other["line"]):
            continue
        if mode == "correct" and (candidate["harmed_over_100_ms"] != 0
                                  or not improves(candidate["line"], metrics(candidate["before"], count))):
            continue
        return {"lower_line_error": candidate["model"],
                "median_gain_ms": other["line"]["median_ms"] - candidate["line"]["median_ms"]}
    return {"abstain": "tie-or-tradeoff"}


def reports(rows, independent):
    groups = defaultdict(list)
    for row in rows:
        case, mode = row["case"], row["mode"]
        if type(case) is not int or case < 1 or mode not in ("generate", "correct"):
            raise ValueError
        # This comparison never selects the restricted model, even if it was benchmarked.
        if row["model"] in (MUSIC, JAPANESE):
            groups[case, mode].append(row)
    for (case, mode), pair in sorted(groups.items()):
        result = compare(pair, mode) if case in independent else {"abstain": "unverified-labels"}
        yield {"case": case, "mode": mode, **result}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--independent-case", type=int, action="append", default=[], metavar="N")
    args = parser.parse_args()
    try:
        output = list(reports((json.loads(line) for line in sys.stdin), set(args.independent_case)))
    except (KeyError, TypeError, ValueError, OverflowError):
        parser.error("expected a single benchmark JSONL run")
    for report in output:
        print(json.dumps(report, allow_nan=False))
