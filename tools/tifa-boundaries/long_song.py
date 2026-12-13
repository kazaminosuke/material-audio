#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Offline ablations of full-song TIFA alignment. Not a playback or editing policy.

Input to align() is only PCM, per-line readings and (optionally) an earlier
model's estimates. Never supply reference times here. Use benchmark_boundaries
for scoring strictly after alignment. Does not download, write or log music.
"""
from array import array
from bisect import bisect_left
from contextlib import contextmanager
from copy import deepcopy
from itertools import accumulate
from math import isfinite, log1p
from statistics import median
import sys
from pathlib import Path
import shutil
import struct
import subprocess
from threading import Timer
from time import monotonic

MAGIC = 0x54494601
MAX_PHONES = 512
MAX_MS = 30_000


@contextmanager
def session(worker, archive, *, threads=3):
    """Talk to the local digest-verified ST worker, reusing one ORT per song."""
    import json

    @contextmanager
    def deadline():
        # Bound both writes and reads, including a different or stuck binary
        # that never consumes the archive. The real worker also has an alarm.
        timeout = Timer(65, child.kill)
        timeout.start()
        try:
            yield
        finally:
            timeout.cancel()
            timeout.join()

    def unpack(fmt):
        data = child.stdout.read(struct.calcsize(fmt))
        if len(data) != struct.calcsize(fmt):
            raise ValueError("worker EOF")
        return struct.unpack(fmt, data)

    def evaluate(pcm, phones):
        if not 1 <= len(phones) <= MAX_PHONES or not all(p.startswith("ja/") for p in phones):
            raise ValueError("unsupported pronunciation")
        if len(pcm) % 2 or not max(3200, len(phones) * 320) <= len(pcm) <= MAX_MS * 32:
            raise ValueError("unsupported window")
        header = json.dumps(phones, ensure_ascii=False).encode()
        if len(header) > 16384:
            raise ValueError("header")
        with deadline():
            child.stdin.write(struct.pack("<II", len(header), len(pcm) // 2) + header + pcm)
            child.stdin.flush()
            if unpack("<I")[0] != len(phones):
                raise ValueError("phone count")
            result = [unpack("<IIf") for _ in phones]
        last = 0
        for a, b, value in result:
            if not last <= a < b <= len(pcm) // 32 or not isfinite(value) or abs(value) > 1.01:
                raise ValueError("invalid output")
            last = b
        return result

    if Path(archive).stat().st_size != 146909691:
        raise ValueError("archive size")
    with subprocess.Popen([worker], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL) as child:
        try:
            with deadline():
                child.stdin.write(struct.pack("<II", MAGIC, threads))
                with Path(archive).open("rb") as source:
                    shutil.copyfileobj(source, child.stdin)
                child.stdin.flush()
                if unpack("<I")[0] != MAGIC:
                    raise ValueError("worker version")
            yield evaluate, child.pid
            child.stdin.write(struct.pack("<I", 0))
            child.stdin.flush()
            if child.wait(timeout=5):
                raise ValueError("worker failure")
        finally:
            if child.poll() is None:
                child.kill()


def eligible(reading):
    symbols = reading.get("phones", [])
    return 0 < len(symbols) <= MAX_PHONES and all(p.startswith("ja/") for p in symbols)


def ranges(readings, duration, coarse=None):
    """No baseline: proportional phonetic allocation, including quiet sections."""
    if coarse is not None:
        if len(coarse) != len(readings):
            raise ValueError("line count")
        return [(row["start"], min(duration, row["end"])) for row in coarse]
    if not all(map(eligible, readings)):
        raise ValueError("proportional alignment needs every reading")
    total = sum(len(r["phones"]) for r in readings)
    cursor = 0
    result = []
    for r in readings:
        left = duration * cursor // total
        cursor += len(r["phones"])
        result.append((left, duration * cursor // total))
    return result


def acoustic_ranges(readings, pcm):
    """Allocate by broad-band activity, not a VED or a learned VAD.

    The derivative attenuates steady low backing tones. Smooth 50 ms blocks
    and integrate a clipped envelope. Do not let an extended rest become
    part of its neighbouring line. If no contrast, revert to proportional.
    """
    duration = len(pcm) // 32
    uniform = ranges(readings, duration)
    power = []
    for start in range(0, duration * 32, 1600):
        x = array("h", pcm[start:start + 1600])
        if sys.byteorder != "little":
            x.byteswap()
        power.append(log1p(sum((a - b)**2 for a, b in zip(x[1:], x)) / len(x)))
    if len(power) < 10:
        return uniform
    smooth = [median(power[max(0, i - 4):i + 5]) for i in range(len(power))]
    values = sorted(smooth)
    floor, top = values[len(values) // 10], values[7 * len(values) // 10]
    if top - floor < .5:
        return uniform
    weights = [min(1., max(0., ((x - floor) / (top - floor) - .18) * 2)) for x in smooth]
    cdf = list(accumulate(weights))
    active = [i for i, w in enumerate(weights) if w > .1]
    if not active:
        return uniform
    def at(t):
        return min(duration, 50 * bisect_left(cdf, t * cdf[-1] / duration))
    result = []
    for left, right in uniform:
        a, b = at(left), at(right)
        first = bisect_left(active, a // 50)
        last = bisect_left(active, b // 50)
        if first < last:
            a, b = 50 * active[first], min(duration, 50 * (active[last - 1] + 1))
        result.append((a, b))
    return result


def windows(readings, anchors, duration, targets):
    """Overlapping line windows; never invent times for lines that cannot fit.

    Group at most 20 s at a time. Reuse a previous line with its audio at seams
    unless this would exceed the worker limit. Do not cross a missing line or a
    long rest when using external anchors.
    """
    n = len(readings)
    usable = [eligible(r) and 0 <= a < b <= duration and b - a <= MAX_MS
              for r, (a, b) in zip(readings, anchors, strict=True)]
    idx = 0
    while idx < n:
        if not usable[idx] or idx not in targets:
            idx += 1
            continue
        first = last = idx
        count = len(readings[idx]["phones"])
        left, right = anchors[idx]
        while last + 1 < n and last + 1 in targets and usable[last + 1]:
            a, b = anchors[last + 1]
            extra = len(readings[last + 1]["phones"])
            if a < left or b <= right or a - right > 2500 or b - left > 20000 or count + extra > 448:
                break
            right, count, last = b, count + extra, last + 1
        if first and usable[first - 1]:
            a, b = anchors[first - 1]
            extra = len(readings[first - 1]["phones"])
            # A dense optional context must not make a feasible target vanish.
            available = min(duration, right + 2600) - max(0, a - 2600)
            if (0 < left - a and -500 <= left - b <= 2000 and right - a <= 24000
                    and count + extra <= MAX_PHONES and (count + extra) * 10 <= available):
                left, first, count = a, first - 1, count + extra
        pad = min(2600, (MAX_MS - right + left) // 2)
        start, end = max(0, left - pad), min(duration, right + pad)
        if count * 10 <= end - start and end - start >= 100:
            yield range(first, last + 1), start, end
        idx = last + 1


def low_confidence(row):
    return (not row["heard"] or row["confidence"] < .70
            or any(w["end"] - w["start"] <= 20 for w in row["words"]))


def variant(entry):
    """Try at most the first dictionary alternative per line, never an oracle."""
    for alt in entry.get("alternatives", []):
        idx = alt["word"]
        word = entry["words"][idx]
        a, b = word["first"], word["after"]
        choice = alt["phones"]
        if not choice or choice == entry["phones"][a:b]:
            continue
        result = deepcopy(entry)
        result["phones"][a:b] = choice
        if not eligible(result):
            continue
        shift = len(choice) - (b - a)
        result["words"][idx]["after"] += shift
        result["morae"] = [m for m in result.get("morae", [])
                           if m["after"] <= a or m["first"] >= b]
        for x in result["words"] + result["morae"]:
            if x["first"] >= b:
                x["first"] += shift
                x["after"] += shift
        return result
    return entry


def project(entry, spans, offset):
    def extract(kind):
        return [dict(at=item["at"], length=item["length"],
                     start=offset + spans[item["first"]][0],
                     end=offset + spans[item["after"] - 1][1]) for item in entry.get(kind, [])]

    # Penalise phones collapsed onto the minimum single frame.
    score = sum(c - .20 * (b - a <= 10) for a, b, c in spans) / len(spans)
    return dict(start=offset + spans[0][0], end=offset + spans[-1][1], heard=True,
                words=extract("words"), morae=extract("morae"), score=score,
                phones=[dict(index=i, phone=phone, start=offset + a, end=offset + b)
                        for i, (phone, (a, b, _)) in enumerate(zip(entry["phones"], spans, strict=True))])


def align(pcm, readings, evaluate, *, coarse=None, selective=False, alternate=False, acoustic=False):
    """Return an estimate per line, with explicit None for abstentions."""
    if selective and coarse is None:
        raise ValueError("selective requires a baseline")
    duration = len(pcm) // 32
    if acoustic and coarse is not None:
        raise ValueError("unexpected coarse anchors")
    anchors = acoustic_ranges(readings, pcm) if acoustic else ranges(readings, duration, coarse)
    targets = {i for i in range(len(readings)) if not selective or low_confidence(coarse[i])}
    chosen = [None] * len(readings)
    calls = []

    def measure(entries, start, end):
        before = monotonic()
        phones = [p for r in entries for p in r["phones"]]
        result = evaluate(pcm[start * 32:end * 32], phones)
        calls.append(dict(seconds=monotonic() - before, duration_ms=end - start, count=len(phones)))
        cursor = 0
        rows = []
        for entry in entries:
            after = cursor + len(entry["phones"])
            rows.append(project(entry, result[cursor:after], start))
            cursor = after
        return rows

    for indices, left, right in windows(readings, anchors, duration, targets):
        group = [readings[i] for i in indices]
        proposals = measure(group, left, right)
        for row in proposals:
            row["alternative"] = False
        if alternate:
            other = list(map(variant, group))
            size = sum(len(r["phones"]) for r in other)
            if other != group and size <= min(MAX_PHONES, (right - left) // 10):
                for k, row in enumerate(measure(other, left, right)):
                    if other[k] != group[k] and row["score"] > proposals[k]["score"] + .03:
                        row["alternative"] = True
                        proposals[k] = row
        for i, row in zip(indices, proposals):
            if i in targets and (not chosen[i] or row["score"] > chosen[i]["score"]):
                chosen[i] = row

    # Do not adjust crossing timestamps to the nearest label. Drop the weaker
    # of two intersecting rows, also checking against earlier survivors.
    resolve_crossings(chosen)
    return chosen, calls, len(targets)


def resolve_crossings(chosen):
    """Resolve a conflict as a unit: a rejected row cannot evict its neighbours."""
    stack = []
    for i, row in enumerate(chosen):
        if not row:
            continue
        keep = len(stack)
        while keep and chosen[stack[keep - 1]]["end"] > row["start"]:
            if chosen[stack[keep - 1]]["score"] >= row["score"]:
                chosen[i] = None
                break
            keep -= 1
        if chosen[i]:
            while len(stack) > keep:
                chosen[stack.pop()] = None
            stack.append(i)
