#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Reproduce the 12-clip known-pronunciation diagnostic. Pipe only inside the private lab."""
import argparse
import json
import math
from pathlib import Path
import sys

import pjs


TAGS = tuple(f"pjs{n:03d}" for n in (6, 14, 18, 24, 34, 36, 45, 49, 51, 63, 22, 62))
PJS = "683c00253ee35a62d50de0375bb9d8e003a74338d4ce3495ac3f7ad096abc1ca"
LABELS = "26ae51878467e444049b690dbd41181a10fb48d2152efe18f168ff60f909ea80"


def write_requests(audio, manual, sink):
    if sink.isatty():
        raise ValueError("pipe binary requests to the offline adapter")
    for tag in TAGS:
        # One given phone per group and word. No pause or timestamp inputs.
        phones = [row[0] for row in pjs.labels(manual, tag)]
        words = [dict(first=i, after=i + 1) for i in range(len(phones))]
        pcm = pjs.recording(audio, tag)
        line = dict(phones=phones, words=words, alternatives=[])
        sink.write(json.dumps(dict(samples=len(pcm) // 2, lines=[line])).encode() + b"\n")
        sink.write(pcm)


def score(manual, source):
    errors = ([], [])
    events = 0
    for tag in TAGS:
        truth = pjs.labels(manual, tag)
        packet = json.loads(source.readline(262145))
        spans = packet["spans"]
        if not spans or packet["owners"] != [[0, i] for i in range(len(truth))]:
            raise ValueError("incorrect phone order")
        last = 0
        for (start, end), (_, first, after, _) in zip(spans, truth, strict=True):
            if not (math.isfinite(start) and math.isfinite(end) and last <= start < end <= 60000):
                raise ValueError("invalid phone span")
            errors[0].append(start - first)
            errors[1].append(end - after)
            last = end
        events += packet["events"]
    if source.read(1):
        raise ValueError("extra example")
    return dict(clips=len(TAGS), events=events, start_ms=pjs.describe(errors[0]),
                end_ms=pjs.describe(errors[1]))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("labels_zip", type=Path)
    parser.add_argument("--prepare", type=Path, metavar="PJS_ZIP",
                        help="Write 48 kHz requests; omit this option to score JSONL on stdin")
    args = parser.parse_args()
    with pjs.archive(args.labels_zip, LABELS) as labels:
        if args.prepare:
            with pjs.archive(args.prepare, PJS) as clips:
                write_requests(clips, labels, sys.stdout.buffer)
        else:
            print(json.dumps(score(labels, sys.stdin.buffer), allow_nan=False))
