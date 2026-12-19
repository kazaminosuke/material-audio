#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Stdlib-only acoustic lyric-sync evaluator and perf harness for swiftify-ai.

Runs anonymized manifests (start_ms, end_ms, known_ms, text, pcm) through a
swiftify-ai binary and applies either the legacy (c80548f) or patched
AcousticLyrics policy, including two-pass +10 ms frame-grid re-inference and
negative controls (wrong-song pairs and 1-line-shifted lyrics).

Output contains ONLY anonymized clip IDs and numeric metrics (never lyric text,
track titles, or user home paths).
"""

from __future__ import annotations

import argparse
import json
import math
import os
import statistics
import subprocess
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any

RATE = 16_000
CHECK_SHIFT_MS = 10
CHECK_SHIFT_BYTES = 160 * 2  # 10 ms at 16 kHz mono s16le

UNCOMPENSATED_LEAD_MS = 105
UNCOMPENSATED_LAG_MS = 45
COMPENSATED_LEAD_MS = 75
COMPENSATED_LAG_MS = 55

STRONG_CONFIDENCE = 0.76
MODERATE_CONFIDENCE = 0.58
SPEECH_MODERATE_CONFIDENCE = 0.52
TIFA_MODERATE_CLARITY = 0.45
TIFA_MODERATE_CONFIDENCE = 0.45
TIFA_HIGH_CLARITY = 0.65
TIFA_HIGH_CLARITY_MIN_CONF = 0.38
TIFA_SUPPORT_CLARITY = 0.55
TIFA_MEAN_CONFIDENCE = 0.48
PASS2_HYSTERESIS_CONFIDENCE = 0.35
PASS2_HYSTERESIS_TOL_MS = 60


@dataclass
class Evidence:
    start: int = -1
    confidence: float = 0.0
    clarity: float = -1.0
    base_ok: bool = False
    strong: bool = False
    moderate: bool = False

    @property
    def valid(self) -> bool:
        return self.strong or self.moderate


def _utf16_is_alnum(text: str) -> list[bool]:
    flags: list[bool] = []
    for ch in text:
        alnum = ch.isalnum()
        units = len(ch.encode("utf-16-le")) // 2
        flags.extend([alnum] * units)
    return flags


def _unshift(value: int, shift: int, policy: str) -> int:
    if policy == "legacy":
        return value - shift
    if value < 0:
        return -1
    return 0 if value < shift else value - shift


def extract_evidence(
    texts: list[str],
    result: dict[str, Any],
    duration_ms: int,
    shift_ms: int,
    policy: str,
    speech_ctc: bool = False,
) -> list[Evidence]:
    lines = result.get("lines")
    if not isinstance(lines, list) or len(lines) != len(texts):
        return []
    min_mod_conf = SPEECH_MODERATE_CONFIDENCE if speech_ctc else MODERATE_CONFIDENCE
    out: list[Evidence] = []
    for text, line in zip(texts, lines):
        if not isinstance(line, dict):
            return []
        start = _unshift(int(line.get("start", -1)), shift_ms, policy)
        end = _unshift(int(line.get("end", -1)), shift_ms, policy)
        confidence = float(line.get("confidence", 0.0))
        clarity_raw = line.get("clarity")
        clarity = float(clarity_raw) if isinstance(clarity_raw, (int, float)) else -1.0
        has_clarity = math.isfinite(clarity) and 0.0 <= clarity <= 1.01

        alnum_flags = _utf16_is_alnum(text)
        size = len(alnum_flags)
        covered = [False] * size
        for word in line.get("words", []):
            if not isinstance(word, dict):
                continue
            at = int(word.get("at", -1))
            length = int(word.get("length", 0))
            w_from = _unshift(int(word.get("start", -1)), shift_ms, policy)
            w_to = _unshift(int(word.get("end", -1)), shift_ms, policy)
            if (
                at < 0
                or length <= 0
                or at > size
                or length > size - at
                or w_from < start
                or w_from < 0
                or w_from >= w_to
                or w_to > end
            ):
                continue
            for pos in range(at, at + length):
                covered[pos] = True

        total = sum(1 for flag in alnum_flags if flag)
        matched = sum(1 for flag, cov in zip(alnum_flags, covered) if flag and cov)
        heard = bool(line.get("heard", False))
        finite_conf = math.isfinite(confidence) and confidence <= 1.001

        if policy == "legacy":
            ok = (
                heard
                and start >= 0
                and start < end
                and end <= duration_ms
                and finite_conf
                and confidence >= STRONG_CONFIDENCE
                and matched >= 2
                and matched * 4 >= total * 3
            )
            out.append(Evidence(start, confidence, -1.0, base_ok=ok, strong=ok, moderate=False))
        else:
            min_matched = 1 if total <= 1 else 2
            base_ok = (
                heard
                and start >= 0
                and start < end
                and end <= duration_ms
                and finite_conf
                and total > 0
                and matched >= min_matched
                and matched * 4 >= total * 3
            )
            strong = base_ok and confidence >= STRONG_CONFIDENCE
            moderate = (
                base_ok
                and not strong
                and (
                    confidence >= min_mod_conf
                    or (
                        has_clarity
                        and clarity >= TIFA_MODERATE_CLARITY
                        and confidence >= TIFA_MODERATE_CONFIDENCE
                    )
                    or (
                        has_clarity
                        and clarity >= TIFA_HIGH_CLARITY
                        and confidence >= TIFA_HIGH_CLARITY_MIN_CONF
                    )
                )
            )
            out.append(
                Evidence(
                    start,
                    confidence,
                    clarity if has_clarity else -1.0,
                    base_ok=base_ok,
                    strong=strong,
                    moderate=moderate,
                )
            )
    return out


def needed(rows: int) -> int:
    return rows if rows < 3 else max(2, (rows + 1) // 2)


def _drop_unstable_moves(
    source_starts: list[int],
    observed: list[int],
    moves: list[int],
    coherent_neg_ms: int,
    coherent_pos_ms: int,
    local_min_ms: int = 150,
) -> None:
    residuals = [
        observed[i] - source_starts[i]
        for i in range(len(source_starts))
        if observed[i] >= 0
    ]
    if not residuals:
        return
    residuals.sort()
    trend = residuals[len(residuals) // 2]
    same_dir = (lambda d: d < 0) if trend < 0 else (lambda d: d >= 0)
    votes = sum(1 for d in residuals if same_dir(d))
    coherent = (trend <= coherent_neg_ms or trend >= coherent_pos_ms) and votes * 3 >= len(
        residuals
    ) * 2
    for i in range(len(moves)):
        if moves[i] < 0:
            continue
        delta = moves[i] - source_starts[i]
        local = delta - trend
        preceded = i == 0 or observed[i - 1] >= 0
        if (coherent and same_dir(delta)) or (
            abs(delta) >= 60
            and abs(local) >= local_min_ms
            and (delta < 0) == (local < 0)
            and (delta < 0 or preceded)
        ):
            continue
        moves[i] = -1


def _propagate_confirmed(
    source_starts: list[int],
    observed: list[int],
    confirmed_move: list[bool],
    confirmed_keep: list[bool],
    moves: list[int],
    lead_ms: int,
    lag_ms: int,
    duration_ms: int,
) -> None:
    if duration_ms <= 0:
        return
    n = len(source_starts)
    anchors: list[int] = []
    anchor_deltas: list[int] = []
    moved_count = 0
    for i in range(n):
        if confirmed_move[i] and moves[i] >= 0:
            moved_count += 1
            anchors.append(i)
            anchor_deltas.append(moves[i] - source_starts[i])
        elif confirmed_keep[i] and observed[i] >= 0:
            anchors.append(i)
            anchor_deltas.append(observed[i] - source_starts[i])
    if moved_count == 0 or len(anchors) < needed(n):
        return

    ordered = sorted(anchor_deltas)
    trend = ordered[len(ordered) // 2]
    near = sum(1 for d in anchor_deltas if abs(d - trend) <= 450)
    req_agree = len(anchor_deltas) if len(anchor_deltas) <= 2 else (len(anchor_deltas) * 2 + 2) // 3
    tight_global = near >= req_agree

    for i in range(n):
        if confirmed_move[i] or confirmed_keep[i]:
            continue
        left_pos = -1
        right_pos = -1
        for a, idx in enumerate(anchors):
            if idx < i:
                left_pos = a
            elif idx > i:
                right_pos = a
                break
        src_i = source_starts[i]
        est_delta: int | None = None
        if left_pos >= 0 and right_pos >= 0:
            src_l = source_starts[anchors[left_pos]]
            src_r = source_starts[anchors[right_pos]]
            d_l = anchor_deltas[left_pos]
            d_r = anchor_deltas[right_pos]
            span = src_r - src_l
            if span > 0:
                est_delta = int(round(d_l + (d_r - d_l) * (src_i - src_l) / span))
            else:
                est_delta = (d_l + d_r) // 2
        elif tight_global:
            est_delta = trend
        elif len(anchors) >= 2:
            a = 0 if left_pos < 0 else len(anchors) - 2
            b = a + 1
            src_a = source_starts[anchors[a]]
            src_b = source_starts[anchors[b]]
            span = src_b - src_a
            if span > 0:
                d_a = anchor_deltas[a]
                d_b = anchor_deltas[b]
                raw = d_a + (d_b - d_a) * (src_i - src_a) / span
                near_d = d_a if left_pos < 0 else d_b
                if (near_d < 0 and raw > 0.0) or (near_d > 0 and raw < 0.0):
                    raw = 0.0
                est_delta = int(round(raw))
        if est_delta is None or (-lag_ms <= est_delta <= lead_ms):
            continue
        cand = max(0, min(duration_ms - 1, src_i + est_delta))
        lo_bound = (
            (moves[anchors[left_pos]] if confirmed_move[anchors[left_pos]] else source_starts[anchors[left_pos]])
            if left_pos >= 0
            else -1
        )
        hi_bound = (
            (moves[anchors[right_pos]] if confirmed_move[anchors[right_pos]] else source_starts[anchors[right_pos]])
            if right_pos >= 0
            else duration_ms
        )
        if lo_bound < cand < hi_bound:
            moves[i] = cand


def _overlay_starts(
    source_starts: list[int],
    starts: list[int],
    confirmed: list[bool] | None = None,
    primary: list[Evidence] | None = None,
    policy: str = "patched",
) -> tuple[str, list[int]]:
    n = len(source_starts)
    chosen = list(starts)
    for _ in range(n):
        changed = False
        for i in range(1, n):
            left = chosen[i - 1]
            right = chosen[i]
            if left < 0 and right < 0:
                continue
            old_left = source_starts[i - 1]
            old_right = source_starts[i]
            eff_left = left if left >= 0 else old_left
            eff_right = right if right >= 0 else old_right
            if eff_left < eff_right:
                continue
            if policy != "legacy" and left >= 0 and right >= 0:
                drop_left_fixes = old_left < right
                drop_right_fixes = left < old_right
                if drop_left_fixes and not drop_right_fixes:
                    chosen[i - 1] = -1
                elif drop_right_fixes and not drop_left_fixes:
                    chosen[i] = -1
                elif drop_left_fixes and drop_right_fixes:
                    left_conf = confirmed[i - 1] if confirmed is not None else False
                    right_conf = confirmed[i] if confirmed is not None else False
                    if left_conf != right_conf:
                        if left_conf:
                            chosen[i] = -1
                        else:
                            chosen[i - 1] = -1
                    elif primary is not None and primary[i - 1].confidence >= primary[i].confidence:
                        chosen[i] = -1
                    else:
                        chosen[i - 1] = -1
                else:
                    chosen[i - 1] = -1
                    chosen[i] = -1
            else:
                chosen[i - 1] = -1
                chosen[i] = -1
            changed = True
        if not changed:
            break
    moved = any(s >= 0 for s in chosen)
    final_starts = [
        chosen[i] if chosen[i] >= 0 else source_starts[i] for i in range(n)
    ]
    return ("applied" if moved else "unchanged", final_starts)


def _is_wrapped(
    source_starts: list[int],
    observed: list[int],
    primary: list[Evidence] | None = None,
    verified: list[Evidence] | None = None,
    policy: str = "patched",
) -> bool:
    n = len(source_starts)
    supported = sum(1 for v in observed if v >= 0)
    if supported <= 0:
        return False
    residuals = [observed[i] - source_starts[i] for i in range(n) if observed[i] >= 0]
    residuals.sort()
    trend = residuals[len(residuals) // 2]
    obs_vals = [v for v in observed if v >= 0]
    first_obs = obs_vals[0]
    last_obs = obs_vals[-1]
    for direction in (-1, 1):
        edge = 0 if direction < 0 else n - 1
        if observed[edge] >= 0:
            continue
        adjacent = 0
        const_errs: list[int] = []
        wrap_errs: list[int] = []
        for i in range(n):
            near = i + direction
            if observed[i] < 0 or near < 0 or near >= n:
                continue
            distance = abs(observed[i] - source_starts[near])
            same = abs(observed[i] - source_starts[i])
            const_errs.append(abs((observed[i] - source_starts[i]) - trend))
            wrap_errs.append(distance)
            if distance <= 160 and same > distance + 20:
                adjacent += 1
        if adjacent <= 0 or adjacent * 2 < supported:
            continue
        if policy != "legacy" and primary is not None and len(primary) == n and const_errs:
            const_errs.sort()
            wrap_errs.sort()
            med_const = const_errs[len(const_errs) // 2]
            max_const = const_errs[-1]
            med_wrap = wrap_errs[len(wrap_errs) // 2]
            tight_uniform = med_const <= med_wrap and med_const <= 60 and max_const <= 120
            ev = primary[edge]
            edge_tifa_ok = (
                ev.base_ok and ev.clarity >= TIFA_SUPPORT_CLARITY and ev.confidence >= 0.35
            )
            edge_ordered = (ev.start < first_obs) if direction < 0 else (ev.start > last_obs)
            edge_exempt = (
                tight_uniform
                and edge_tifa_ok
                and edge_ordered
                and abs((ev.start - source_starts[edge]) - trend) <= 100
            )
            if edge_exempt and verified:
                if len(verified) == n:
                    vev = verified[edge]
                    edge_exempt = (
                        vev.base_ok
                        and vev.confidence >= 0.20
                        and abs(ev.start - vev.start) <= 100
                    )
                else:
                    edge_exempt = False
            if edge_exempt:
                continue
        return True
    return False


def _coherent_moderate(source_starts: list[int], observed: list[int]) -> bool:
    deltas = []
    src = []
    for s, o in zip(source_starts, observed):
        if o >= 0:
            deltas.append(o - s)
            src.append(s)
    if len(deltas) < 2:
        return True
    ordered = sorted(deltas)
    mid = len(ordered) // 2
    trend = int((ordered[mid - 1] + ordered[mid]) / 2) if len(ordered) % 2 == 0 else ordered[mid]
    near = sum(1 for d in deltas if abs(d - trend) <= 300)
    req_agree = len(deltas) if len(deltas) <= 2 else (len(deltas) * 2 + 2) // 3
    if near >= req_agree:
        return True
    if len(deltas) >= 3:
        total_drift = deltas[-1] - deltas[0]
        if abs(total_drift) >= 350:
            positive = total_drift > 0
            smooth = 0
            any_reversal = False
            steps = len(deltas) - 1
            for i in range(1, len(deltas)):
                step = deltas[i] - deltas[i - 1]
                gap = max(1000, src[i] - src[i - 1])
                max_step = min(1500, gap // 2 + 400)
                same_dir = (step >= -150) if positive else (step <= 150)
                if not same_dir:
                    any_reversal = True
                if same_dir and abs(step) <= max_step:
                    smooth += 1
            req_smooth = steps if steps <= 3 else (steps * 2 + 2) // 3
            if smooth >= req_smooth and not (steps <= 5 and any_reversal):
                return True
    return False


def _coherent_strong(source_starts: list[int], observed: list[int]) -> bool:
    deltas = []
    src = []
    for s, o in zip(source_starts, observed):
        if o >= 0:
            deltas.append(o - s)
            src.append(s)
    if len(deltas) < 2:
        return True
    if len(deltas) == 2:
        step = abs(deltas[1] - deltas[0])
        gap = max(1000, src[1] - src[0])
        max_step = max(450, min(2500, (gap * 3) // 4))
        return step <= max_step
    if _coherent_moderate(source_starts, observed):
        return True
    if len(deltas) >= 4:
        steps = len(deltas) - 1
        stable = sum(1 for i in range(1, len(deltas)) if abs(deltas[i] - deltas[i - 1]) <= 450)
        if stable * 3 >= steps * 2:
            return True
    return False


def assess_acoustic(
    texts: list[str],
    source_starts: list[int],
    first: dict[str, Any],
    duration_ms: int,
    policy: str = "patched",
    check: dict[str, Any] | None = None,
    check_shift_ms: int = CHECK_SHIFT_MS,
) -> tuple[str, list[int]]:
    """Mirror AcousticLyrics::assess() for policy in {'legacy', 'patched'}."""
    n = len(texts)
    if n == 0 or len(source_starts) != n:
        return ("weak", list(source_starts))
    tifa = first.get("tifa") if isinstance(first.get("tifa"), dict) else {}
    if tifa.get("state") == "unreliable":
        return ("weak", list(source_starts))
    if policy != "legacy" and int(tifa.get("windows", 0)) > 0 and int(tifa.get("accepted", 0)) == 0:
        return ("weak", list(source_starts))

    backend = str(first.get("backend", ""))
    speech_ctc = policy != "legacy" and backend == "rten-cpu"
    primary = extract_evidence(texts, first, duration_ms, 0, policy, speech_ctc=speech_ctc)
    if len(primary) != n:
        return ("weak", list(source_starts))

    if policy == "legacy":
        lead_ms = UNCOMPENSATED_LEAD_MS
        lag_ms = UNCOMPENSATED_LAG_MS
        coherent_neg_ms = -UNCOMPENSATED_LAG_MS
        coherent_pos_ms = 120
    else:
        compensated = backend.startswith("ggml-") or int(tifa.get("accepted", 0)) > 0
        lead_ms = COMPENSATED_LEAD_MS if compensated else UNCOMPENSATED_LEAD_MS
        lag_ms = COMPENSATED_LAG_MS if compensated else UNCOMPENSATED_LAG_MS
        coherent_neg_ms = -COMPENSATED_LAG_MS if compensated else -UNCOMPENSATED_LAG_MS
        coherent_pos_ms = COMPENSATED_LEAD_MS if compensated else 120

    observed = [-1] * n
    moves = [-1] * n
    supported = 0
    strong_supported = 0
    tifa_supported = 0
    conf_sum = 0.0
    previous = -1
    for i, point in enumerate(primary):
        if math.isfinite(point.confidence):
            conf_sum += point.confidence
        if not point.valid or point.start <= previous:
            continue
        previous = point.start
        observed[i] = point.start
        supported += 1
        if point.strong:
            strong_supported += 1
        if point.clarity >= TIFA_SUPPORT_CLARITY:
            tifa_supported += 1
        before = source_starts[i]
        if before < point.start - lead_ms or before > point.start + lag_ms:
            moves[i] = point.start

    req = needed(n)
    if supported < req:
        return ("weak", list(source_starts))
    if _is_wrapped(source_starts, observed, primary, None, policy):
        return ("disagree", list(source_starts))

    song_needs_confirm = policy != "legacy" and strong_supported < req
    req_confirm = max(req, (n * 2 + 2) // 3) if n <= 8 else req
    mean_conf = conf_sum / n
    default_min_mean = SPEECH_MODERATE_CONFIDENCE if speech_ctc else MODERATE_CONFIDENCE
    min_mean = TIFA_MEAN_CONFIDENCE if tifa_supported >= req_confirm else default_min_mean
    if song_needs_confirm and mean_conf < min_mean:
        return ("weak", list(source_starts))
    if song_needs_confirm and not _coherent_moderate(source_starts, observed):
        return ("disagree", list(source_starts))
    if policy != "legacy" and not song_needs_confirm:
        any_large_observed = any(
            observed[i] >= 0 and abs(observed[i] - source_starts[i]) > 350 for i in range(n)
        )
        if any_large_observed and not _coherent_strong(source_starts, observed):
            return ("disagree", list(source_starts))

    local_min_ms = 350 if song_needs_confirm else 150
    _drop_unstable_moves(
        source_starts, observed, moves, coherent_neg_ms, coherent_pos_ms, local_min_ms
    )
    confirmed_keep = [observed[i] >= 0 and moves[i] < 0 for i in range(n)]

    large_ms = 350
    if policy == "legacy":
        needs_check = [
            moves[i] >= 0 and abs(moves[i] - source_starts[i]) > large_ms
            for i in range(n)
        ]
    else:
        needs_check = [
            moves[i] >= 0
            and (
                abs(moves[i] - source_starts[i]) > large_ms
                or not primary[i].strong
                or song_needs_confirm
            )
            for i in range(n)
        ]

    any_check = any(needs_check)
    if any_check and not check:
        return ("check_large_move", list(source_starts))

    if check:
        check_tifa = check.get("tifa") if isinstance(check.get("tifa"), dict) else {}
        if check_tifa.get("state") == "unreliable":
            return ("weak", list(source_starts))
        if (
            policy != "legacy"
            and int(check_tifa.get("windows", 0)) > 0
            and int(check_tifa.get("accepted", 0)) == 0
        ):
            return ("weak", list(source_starts))
    check_backend = str(check.get("backend", "")) if check else ""
    check_speech_ctc = speech_ctc if not check_backend else (policy != "legacy" and check_backend == "rten-cpu")
    verified = (
        extract_evidence(texts, check, duration_ms, check_shift_ms, policy, speech_ctc=check_speech_ctc)
        if check
        else []
    )

    def pass2_ok(idx: int, ref_start: int, tol_ms: int) -> bool:
        if len(verified) != n:
            return False
        v = verified[idx]
        delta = abs(ref_start - v.start)
        if v.valid and delta <= tol_ms:
            return True
        return (
            policy != "legacy"
            and not song_needs_confirm
            and v.base_ok
            and v.confidence >= PASS2_HYSTERESIS_CONFIDENCE
            and delta <= min(tol_ms, PASS2_HYSTERESIS_TOL_MS)
        )

    if policy != "legacy" and check and len(verified) == n:
        confirmed = list(observed)
        for i in range(n):
            if confirmed[i] < 0:
                continue
            if not pass2_ok(i, confirmed[i], 100):
                confirmed[i] = -1
        if _is_wrapped(source_starts, confirmed, primary, verified, policy):
            return ("disagree", list(source_starts))

    if song_needs_confirm and any_check:
        consistent = 0
        if len(verified) == n:
            for i in range(n):
                if (
                    observed[i] >= 0
                    and verified[i].valid
                    and abs(observed[i] - verified[i].start) <= 60
                ):
                    consistent += 1
        if consistent < req_confirm:
            return ("disagree", list(source_starts))

    unconfirmed = False
    for i in range(n):
        if not needs_check[i]:
            continue
        shift = abs(moves[i] - source_starts[i])
        tol = 100 if (policy == "legacy" or (primary[i].strong and shift > large_ms)) else 60
        if not pass2_ok(i, moves[i], tol):
            moves[i] = -1
            unconfirmed = True
        else:
            moves[i] = (moves[i] + verified[i].start) // 2

    confirmed_move = [moves[i] >= 0 for i in range(n)]
    if policy != "legacy" and check:
        _propagate_confirmed(
            source_starts,
            observed,
            confirmed_move,
            confirmed_keep,
            moves,
            lead_ms,
            lag_ms,
            duration_ms,
        )

    status, final_starts = _overlay_starts(source_starts, moves, confirmed_move, primary, policy)
    if unconfirmed and status == "unchanged":
        status = "disagree"
    return (status, final_starts)


def assess_untimed(
    result: dict[str, Any], rows: int, policy: str = "patched", duration_ms: int = 0
) -> str:
    tifa = result.get("tifa") if isinstance(result.get("tifa"), dict) else {}
    state = str(tifa.get("state", ""))
    if state == "unreliable":
        return "weak"
    conf = float(result.get("confidence", 0.0))
    lines = result.get("lines")
    if not isinstance(lines, list) or len(lines) != rows or rows <= 0:
        return "weak"
    tifa_supported = False
    if policy != "legacy" and tifa and state != "fallback" and conf >= 0.40:
        clear = sum(
            1
            for ln in lines
            if isinstance(ln, dict)
            and bool(ln.get("heard"))
            and isinstance(ln.get("clarity"), (int, float))
            and math.isfinite(float(ln["clarity"]))
            and float(ln["clarity"]) >= 0.48
        )
        tifa_supported = clear >= needed(rows)
    if conf < 0.5 and not tifa_supported:
        return "weak"
    if (
        policy != "legacy"
        and not tifa_supported
        and rows >= 4
        and conf < 0.6
        and duration_ms > 0
        and isinstance(lines[0], dict)
        and isinstance(lines[-1], dict)
    ):
        first_s = int(lines[0].get("start", -1))
        last_e = int(lines[-1].get("end", -1))
        if 0 <= first_s <= 120 and 0 <= last_e and duration_ms - last_e <= 120:
            return "weak"
    heard = sum(1 for ln in lines if isinstance(ln, dict) and bool(ln.get("heard")))
    return "applied" if heard * 4 >= rows * 3 else "weak"


def read_rss_mib(pid: int) -> dict[str, float]:
    out: dict[str, float] = {}
    try:
        for line in Path(f"/proc/{pid}/status").read_text(encoding="utf-8").splitlines():
            if line.startswith(("VmHWM:", "VmRSS:")):
                parts = line.split()
                if len(parts) >= 2:
                    out[parts[0].rstrip(":")] = round(int(parts[1]) / 1024.0, 1)
    except OSError:
        pass
    return out


def read_vram_mib() -> float | None:
    try:
        proc = subprocess.run(
            ["nvidia-smi", "--query-gpu=memory.used", "--format=csv,noheader,nounits"],
            capture_output=True,
            text=True,
            timeout=2,
            check=False,
        )
        if proc.returncode == 0:
            vals = [float(line.strip()) for line in proc.stdout.splitlines() if line.strip()]
            if vals:
                return round(max(vals), 1)
    except (OSError, ValueError, subprocess.SubprocessError):
        pass
    return None


class HelperSession:
    """Persistent stdin/stdout JSON+PCM client for swiftify-ai."""

    def __init__(self, helper_path: Path):
        self.helper_path = helper_path
        self.proc = subprocess.Popen(
            [str(helper_path)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )
        self._next_id = 0

    def close(self) -> None:
        if self.proc.stdin:
            try:
                self.proc.stdin.close()
            except OSError:
                pass
        try:
            self.proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait(timeout=5)

    def __enter__(self) -> "HelperSession":
        return self

    def __exit__(self, *_: Any) -> None:
        self.close()

    def run_timing(
        self,
        *,
        model: Path,
        model_id: str,
        device: str,
        lines: list[str],
        pcm: bytes,
        known: list[int] | None = None,
        refiner: Path | None = None,
        threads: int = 3,
        retain_model: bool = False,
        sample_vram: bool = False,
    ) -> dict[str, Any]:
        assert self.proc.stdin is not None and self.proc.stdout is not None
        self._next_id += 1
        req_id = self._next_id
        header: dict[str, Any] = {
            "id": req_id,
            "job": "timing",
            "model": str(model),
            "modelId": model_id,
            "device": device,
            "threads": threads,
            "lines": lines,
            "samples": len(pcm) // 2,
        }
        if known is not None:
            header["known"] = known
        if refiner is not None:
            header["refiner"] = str(refiner)
        if retain_model:
            header["retainModel"] = True

        t0 = time.perf_counter()
        vram_before = read_vram_mib() if sample_vram else None
        vram_peak = vram_before
        self.proc.stdin.write((json.dumps(header, ensure_ascii=False) + "\n").encode("utf-8"))
        self.proc.stdin.write(pcm)
        self.proc.stdin.flush()

        t_loaded: float | None = None
        while True:
            raw = self.proc.stdout.readline()
            if not raw:
                raise RuntimeError("swiftify-ai exited unexpectedly")
            msg = json.loads(raw.decode("utf-8"))
            if msg.get("id") != req_id:
                continue
            if "progress" in msg:
                prog = float(msg["progress"])
                if t_loaded is None and prog >= 0.1:
                    t_loaded = time.perf_counter()
                    if sample_vram:
                        cur = read_vram_mib()
                        if cur is not None and (vram_peak is None or cur > vram_peak):
                            vram_peak = cur
                continue
            t_done = time.perf_counter()
            if sample_vram:
                cur = read_vram_mib()
                if cur is not None and (vram_peak is None or cur > vram_peak):
                    vram_peak = cur
            rss = read_rss_mib(self.proc.pid)
            return {
                "result": msg.get("result"),
                "error": msg.get("error"),
                "load_ms": round(((t_loaded or t_done) - t0) * 1000.0, 1),
                "infer_ms": round((t_done - (t_loaded or t0)) * 1000.0, 1),
                "total_ms": round((t_done - t0) * 1000.0, 1),
                "rss_mib": rss,
                "vram_before_mib": vram_before,
                "vram_peak_mib": vram_peak,
            }


def classify_clip(clip_id: str, line_count: int) -> str:
    if clip_id.startswith(("T", "U")):
        return "synthetic_long" if line_count >= 10 else "synthetic_short"
    if clip_id.lower().startswith("pjs"):
        return "human_jp"
    if clip_id.startswith("J"):
        return "human_en"
    return "other"


def shift_pcm_plus_10ms(pcm: bytes) -> bytes:
    if len(pcm) <= CHECK_SHIFT_BYTES:
        return pcm
    return bytes(CHECK_SHIFT_BYTES) + pcm[:-CHECK_SHIFT_BYTES]


def make_scenario_known(
    scenario: str,
    gt_starts: list[int],
    manifest_known: list[int],
    duration_ms: int,
) -> list[int] | None:
    if scenario == "untimed":
        return None
    if scenario == "known":
        return list(manifest_known)
    if scenario == "zero":
        return list(gt_starts)
    if scenario.startswith("shift:"):
        delta = int(scenario.split(":", 1)[1])
        return [max(0, min(duration_ms - 100, s + delta)) for s in gt_starts]
    if scenario.startswith("drift:"):
        lo, hi = (int(x) for x in scenario.split(":", 1)[1].split(".."))
        n = len(gt_starts)
        return [
            max(0, min(duration_ms - 100, int(round(s + lo + (hi - lo) * i / max(1, n - 1)))))
            for i, s in enumerate(gt_starts)
        ]
    if scenario == "neg_wrap_1":
        # Genuine 1-line-wrapped lyric negative control: texts are rotated by 1
        # line against the original timestamps (see run_eval).
        return list(gt_starts)
    raise ValueError(f"unknown scenario: {scenario}")


def summarize_errors(errors: list[int]) -> dict[str, float | int]:
    if not errors:
        return {"n": 0}
    abs_err = sorted(abs(e) for e in errors)
    p90_idx = min(len(abs_err) - 1, int(0.9 * (len(abs_err) - 1)))
    return {
        "n": len(abs_err),
        "mae_ms": round(sum(abs_err) / len(abs_err), 1),
        "median_ms": round(statistics.median(abs_err), 1),
        "p90_ms": round(abs_err[p90_idx], 1),
        "within_100ms_pct": round(100.0 * sum(1 for e in abs_err if e <= 100) / len(abs_err), 1),
        "within_200ms_pct": round(100.0 * sum(1 for e in abs_err if e <= 200) / len(abs_err), 1),
    }


def summarize_quantiles(values: list[float]) -> dict[str, float | int]:
    if not values:
        return {"n": 0}
    ordered = sorted(values)
    def pct(q: float) -> float:
        idx = min(len(ordered) - 1, int(q * (len(ordered) - 1)))
        return round(ordered[idx], 3)
    return {
        "n": len(ordered),
        "p10": pct(0.10),
        "p25": pct(0.25),
        "median": pct(0.50),
        "p75": pct(0.75),
        "p90": pct(0.90),
    }


def load_manifests(paths: list[Path]) -> list[dict[str, Any]]:
    items: list[dict[str, Any]] = []
    for manifest_path in paths:
        raw = json.loads(manifest_path.read_text(encoding="utf-8"))
        for entry in raw:
            pcm_rel = Path(entry["pcm"])
            pcm_path = pcm_rel if pcm_rel.is_absolute() else (manifest_path.parent / pcm_rel)
            if not pcm_path.exists():
                pcm_path = manifest_path.parent / pcm_rel.name
            clip_id = pcm_path.stem
            lines = entry["lines"]
            items.append(
                {
                    "id": clip_id,
                    "group": classify_clip(clip_id, len(lines)),
                    "pcm_path": pcm_path,
                    "texts": [str(ln["text"]) for ln in lines],
                    "gt_starts": [int(ln["start_ms"]) for ln in lines],
                    "manifest_known": [int(ln.get("known_ms", ln["start_ms"])) for ln in lines],
                }
            )
    return items


def _has_kana(texts: list[str]) -> bool:
    return any(
        ("\u3040" <= ch <= "\u309f") or ("\u30a0" <= ch <= "\u30ff") or ("\uff65" <= ch <= "\uff9f")
        for line in texts
        for ch in line
    )


def _eval_with_policy(
    session: HelperSession,
    *,
    model: Path,
    model_id: str,
    device: str,
    refiner: Path | None,
    threads: int,
    texts: list[str],
    pcm: bytes,
    known: list[int] | None,
    duration_ms: int,
    scenario: str,
    pol: str,
    res1: dict[str, Any],
    pass2_cache: dict[str, Any] | None,
) -> tuple[str, list[int], bool, dict[str, Any] | None]:
    if scenario == "untimed":
        status = assess_untimed(res1, len(texts), pol, duration_ms=duration_ms)
        final_starts = [int(ln.get("start", -1)) for ln in res1.get("lines", [])]
        return status, final_starts, False, pass2_cache
    assert known is not None
    status, final_starts = assess_acoustic(texts, known, res1, duration_ms, policy=pol)
    if status != "check_large_move":
        return status, final_starts, False, pass2_cache
    if pass2_cache is None:
        pass2_cache = session.run_timing(
            model=model,
            model_id=model_id,
            device=device,
            lines=texts,
            pcm=shift_pcm_plus_10ms(pcm),
            known=[k + CHECK_SHIFT_MS for k in known],
            refiner=refiner,
            threads=threads,
        )
    res2 = pass2_cache["result"] or {"lines": []}
    status, final_starts = assess_acoustic(
        texts,
        known,
        res1,
        duration_ms,
        policy=pol,
        check=res2,
        check_shift_ms=CHECK_SHIFT_MS,
    )
    return status, final_starts, True, pass2_cache


def run_eval(args: argparse.Namespace) -> dict[str, Any]:
    items = load_manifests(args.manifest)
    if args.only:
        wanted = set(args.only.split(","))
        items = [it for it in items if it["id"] in wanted or it["group"] in wanted]
    policies = ["legacy", "patched"] if args.policy == "both" else [args.policy]
    scenarios = args.scenarios.split(",")

    records: list[dict[str, Any]] = []
    with HelperSession(args.helper) as session:
        for idx, item in enumerate(items):
            pcm = item["pcm_path"].read_bytes()
            duration_ms = int(round((len(pcm) / 2) * 1000.0 / RATE))
            for scenario in scenarios:
                if scenario == "neg_wrong_song":
                    # Pair this clip's audio with another clip's lyrics from the same group (or next clip)
                    mates = [m for m in items if m["id"] != item["id"] and m["group"] == item["group"]]
                    donor = mates[idx % len(mates)] if mates else items[(idx + 1) % len(items)]
                    texts = donor["texts"]
                    gt_starts = donor["gt_starts"]
                    known = [
                        max(0, min(duration_ms - 100, s)) for s in donor["gt_starts"]
                    ]
                elif scenario == "neg_wrap_1" and len(item["texts"]) >= 2:
                    # True 1-line-wrapped lyric negative control: rotate lyric texts by 1 line
                    # while keeping original timestamps (so line 0..n-2 align to next timestamp
                    # and the wrapped end is unsupported).
                    texts = item["texts"][1:] + item["texts"][:1]
                    gt_starts = item["gt_starts"]
                    known = list(item["gt_starts"])
                else:
                    texts = item["texts"]
                    gt_starts = item["gt_starts"]
                    known = make_scenario_known(
                        scenario, gt_starts, item["manifest_known"], duration_ms
                    )

                pass1 = session.run_timing(
                    model=args.model,
                    model_id=args.model_id,
                    device=args.device,
                    lines=texts,
                    pcm=pcm,
                    known=known,
                    refiner=args.refiner,
                    threads=args.threads,
                    sample_vram=(idx == 0),
                )
                res1 = pass1["result"]
                if not isinstance(res1, dict):
                    records.append(
                        {
                            "id": item["id"],
                            "group": item["group"],
                            "scenario": scenario,
                            "error": pass1.get("error") or "no-result",
                        }
                    )
                    continue

                pass2_cache: dict[str, Any] | None = None
                fb_pass1_cache: dict[str, Any] | None = None
                fb_pass2_cache: dict[str, Any] | None = None
                policy_out: dict[str, Any] = {}
                for pol in policies:
                    status, final_starts, used_pass2, pass2_cache = _eval_with_policy(
                        session,
                        model=args.model,
                        model_id=args.model_id,
                        device=args.device,
                        refiner=args.refiner,
                        threads=args.threads,
                        texts=texts,
                        pcm=pcm,
                        known=known,
                        duration_ms=duration_ms,
                        scenario=scenario,
                        pol=pol,
                        res1=res1,
                        pass2_cache=pass2_cache,
                    )
                    used_fallback = False
                    active_res1 = res1
                    if (
                        pol == "patched"
                        and args.fallback_model is not None
                        and status in ("weak", "disagree")
                        and _has_kana(texts)
                    ):
                        if fb_pass1_cache is None:
                            fb_pass1_cache = session.run_timing(
                                model=args.fallback_model,
                                model_id=args.fallback_model_id,
                                device=args.fallback_device,
                                lines=texts,
                                pcm=pcm,
                                known=known,
                                refiner=args.fallback_refiner,
                                threads=args.threads,
                            )
                        fb_res1 = fb_pass1_cache["result"]
                        if isinstance(fb_res1, dict):
                            fb_status, fb_starts, fb_pass2, fb_pass2_cache = _eval_with_policy(
                                session,
                                model=args.fallback_model,
                                model_id=args.fallback_model_id,
                                device=args.fallback_device,
                                refiner=args.fallback_refiner,
                                threads=args.threads,
                                texts=texts,
                                pcm=pcm,
                                known=known,
                                duration_ms=duration_ms,
                                scenario=scenario,
                                pol=pol,
                                res1=fb_res1,
                                pass2_cache=fb_pass2_cache,
                            )
                            if fb_status in ("applied", "unchanged"):
                                status = fb_status
                                final_starts = fb_starts
                                used_pass2 = used_pass2 or fb_pass2
                                used_fallback = True
                                active_res1 = fb_res1

                    raw_starts = [int(ln.get("start", -1)) for ln in active_res1.get("lines", [])]
                    rec_pol: dict[str, Any] = {
                        "status": status,
                        "pass2": used_pass2,
                    }
                    if used_fallback:
                        rec_pol["fallback_model"] = args.fallback_model_id
                    if not scenario.startswith("neg_"):
                        rec_pol["after_err"] = [a - b for a, b in zip(final_starts, gt_starts)]
                        rec_pol["raw_err"] = [a - b for a, b in zip(raw_starts, gt_starts)]
                        if known is not None:
                            rec_pol["before_err"] = [a - b for a, b in zip(known, gt_starts)]
                    policy_out[pol] = rec_pol

                line_confs = [
                    float(ln.get("confidence", 0.0))
                    for ln in res1.get("lines", [])
                    if isinstance(ln, dict)
                ]
                line_clarities = [
                    float(ln["clarity"])
                    for ln in res1.get("lines", [])
                    if isinstance(ln, dict) and isinstance(ln.get("clarity"), (int, float))
                ]
                tifa_info = res1.get("tifa") if isinstance(res1.get("tifa"), dict) else {}
                records.append(
                    {
                        "id": item["id"],
                        "group": item["group"],
                        "scenario": scenario,
                        "n_lines": len(texts),
                        "duration_ms": duration_ms,
                        "backend": res1.get("backend"),
                        "fallback": res1.get("fallback"),
                        "anchored": res1.get("anchored"),
                        "song_conf": round(float(res1.get("confidence", 0.0)), 3),
                        "tifa_state": tifa_info.get("state"),
                        "tifa_accepted": tifa_info.get("accepted"),
                        "line_confs": line_confs,
                        "line_clarities": line_clarities,
                        "load_ms": pass1["load_ms"],
                        "infer_ms": pass1["infer_ms"],
                        "total_ms": pass1["total_ms"],
                        "pass2_ms": pass2_cache["total_ms"] if pass2_cache else 0.0,
                        "rss_mib": pass1["rss_mib"],
                        "vram_peak_mib": pass1["vram_peak_mib"],
                        "policies": policy_out,
                    }
                )

    # Aggregate strictly anonymized summary
    summary: dict[str, Any] = {
        "model_id": args.model_id,
        "device": args.device,
        "clips": len(items),
        "scenarios": scenarios,
        "by_group_scenario": {},
        "clips_detail": [],
    }
    groups = sorted({r["group"] for r in records})
    for grp in groups:
        for sc in scenarios:
            subset = [r for r in records if r["group"] == grp and r["scenario"] == sc and "policies" in r]
            if not subset:
                continue
            key = f"{grp}:{sc}"
            confs = [c for r in subset for c in r["line_confs"]]
            clarities = [c for r in subset for c in r["line_clarities"]]
            entry: dict[str, Any] = {
                "clips": len(subset),
                "lines": sum(r["n_lines"] for r in subset),
                "conf_q": summarize_quantiles(confs),
                "clarity_q": summarize_quantiles(clarities),
                "mean_infer_ms": round(sum(r["infer_ms"] for r in subset) / len(subset), 1),
                "mean_total_ms": round(sum(r["total_ms"] for r in subset) / len(subset), 1),
                "policies": {},
            }
            for pol in policies:
                counts: dict[str, int] = {}
                after_errs: list[int] = []
                before_errs: list[int] = []
                raw_errs: list[int] = []
                pass2_count = 0
                for r in subset:
                    p = r["policies"][pol]
                    st = p["status"]
                    counts[st] = counts.get(st, 0) + 1
                    if p["pass2"]:
                        pass2_count += 1
                    after_errs.extend(p.get("after_err", []))
                    before_errs.extend(p.get("before_err", []))
                    raw_errs.extend(p.get("raw_err", []))
                pol_summary: dict[str, Any] = {
                    "statuses": counts,
                    "pass2_clips": pass2_count,
                }
                if after_errs:
                    pol_summary["after"] = summarize_errors(after_errs)
                    pol_summary["raw"] = summarize_errors(raw_errs)
                if before_errs:
                    pol_summary["before"] = summarize_errors(before_errs)
                entry["policies"][pol] = pol_summary
            summary["by_group_scenario"][key] = entry

    for r in records:
        if "policies" not in r:
            summary["clips_detail"].append(r)
            continue
        summary["clips_detail"].append(
            {
                "id": r["id"],
                "group": r["group"],
                "scenario": r["scenario"],
                "backend": r["backend"],
                "anchored": r["anchored"],
                "song_conf": r["song_conf"],
                "tifa_state": r["tifa_state"],
                "tifa_accepted": r["tifa_accepted"],
                "load_ms": r["load_ms"],
                "infer_ms": r["infer_ms"],
                "pass2_ms": r["pass2_ms"],
                "statuses": {k: v["status"] for k, v in r["policies"].items()},
                "after_mae": {
                    k: summarize_errors(v.get("after_err", [])).get("mae_ms")
                    for k, v in r["policies"].items()
                    if "after_err" in v
                },
            }
        )
    return summary


def run_perf(args: argparse.Namespace) -> dict[str, Any]:
    items = load_manifests(args.manifest)
    if not items:
        raise ValueError("manifest has no clips")
    clip = items[0]
    pcm = clip["pcm_path"].read_bytes()
    texts = clip["texts"]
    known = clip["manifest_known"]
    out: dict[str, Any] = {"clip_id": clip["id"], "duration_ms": int(round(len(pcm) / 2 * 1000 / RATE))}

    # 1. Cold + Warm w2v-bert-lyrics on GPU (or chosen device)
    with HelperSession(args.helper) as s:
        r1 = s.run_timing(
            model=args.model,
            model_id="w2v-bert-lyrics",
            device=args.device,
            lines=texts,
            pcm=pcm,
            known=known,
            threads=args.threads,
            sample_vram=True,
        )
        r2 = s.run_timing(
            model=args.model,
            model_id="w2v-bert-lyrics",
            device=args.device,
            lines=texts,
            pcm=pcm,
            known=known,
            threads=args.threads,
            sample_vram=True,
        )
        out["w2v_cold"] = {k: r1[k] for k in ("load_ms", "infer_ms", "total_ms", "rss_mib", "vram_before_mib", "vram_peak_mib")}
        out["w2v_cold"]["backend"] = (r1["result"] or {}).get("backend")
        out["w2v_cold"]["error"] = r1["error"]
        out["w2v_warm"] = {k: r2[k] for k in ("load_ms", "infer_ms", "total_ms", "rss_mib", "vram_peak_mib")}
        out["w2v_warm"]["backend"] = (r2["result"] or {}).get("backend")

    # 2. Back-to-back tifa-ja-st (tests warm self.ear retention across TIFA)
    if args.refiner and args.refiner.exists():
        with HelperSession(args.helper) as s:
            t1 = s.run_timing(
                model=args.model,
                model_id="tifa-ja-st",
                device=args.device,
                lines=texts,
                pcm=pcm,
                known=known,
                refiner=args.refiner,
                threads=args.threads,
                sample_vram=True,
            )
            t2 = s.run_timing(
                model=args.model,
                model_id="tifa-ja-st",
                device=args.device,
                lines=texts,
                pcm=pcm,
                known=known,
                refiner=args.refiner,
                threads=args.threads,
                sample_vram=True,
            )
            out["tifa_run1"] = {k: t1[k] for k in ("load_ms", "infer_ms", "total_ms", "rss_mib", "vram_peak_mib")}
            out["tifa_run1"]["backend"] = (t1["result"] or {}).get("backend")
            out["tifa_run1"]["tifa"] = (t1["result"] or {}).get("tifa")
            out["tifa_run2"] = {k: t2[k] for k in ("load_ms", "infer_ms", "total_ms", "rss_mib", "vram_peak_mib")}
            out["tifa_run2"]["backend"] = (t2["result"] or {}).get("backend")
            out["tifa_run2"]["tifa"] = (t2["result"] or {}).get("tifa")

    # 3. HuBERT CPU + GPU-pinned fail-closed probe
    if args.hubert and args.hubert.exists():
        with HelperSession(args.helper) as s:
            deny = s.run_timing(
                model=args.hubert,
                model_id="hubert-ja",
                device="gpu",
                lines=texts,
                pcm=pcm,
                known=known,
                threads=args.threads,
            )
            h1 = s.run_timing(
                model=args.hubert,
                model_id="hubert-ja",
                device="cpu",
                lines=texts,
                pcm=pcm,
                known=known,
                threads=args.threads,
                retain_model=True,
            )
            h2 = s.run_timing(
                model=args.hubert,
                model_id="hubert-ja",
                device="cpu",
                lines=texts,
                pcm=pcm,
                known=known,
                threads=args.threads,
            )
            out["hubert_gpu_pinned_error"] = deny["error"]
            out["hubert_cpu_cold"] = {k: h1[k] for k in ("load_ms", "infer_ms", "total_ms", "rss_mib")}
            out["hubert_cpu_warm"] = {k: h2[k] for k in ("load_ms", "infer_ms", "total_ms", "rss_mib")}
    return out


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_eval = sub.add_parser("eval", help="Evaluate timing accuracy, acceptance, and negative controls")
    p_eval.add_argument("--helper", type=Path, required=True)
    p_eval.add_argument("--model", type=Path, required=True)
    p_eval.add_argument("--model-id", default="w2v-bert-lyrics")
    p_eval.add_argument("--refiner", type=Path)
    p_eval.add_argument("--fallback-model", type=Path)
    p_eval.add_argument("--fallback-model-id", default="hubert-ja")
    p_eval.add_argument("--fallback-refiner", type=Path)
    p_eval.add_argument("--fallback-device", default="cpu", choices=("auto", "gpu", "cpu"))
    p_eval.add_argument("--device", default="gpu", choices=("auto", "gpu", "cpu"))
    p_eval.add_argument("--threads", type=int, default=3)
    p_eval.add_argument("--policy", default="both", choices=("legacy", "patched", "both"))
    p_eval.add_argument(
        "--scenarios",
        default="zero,known,shift:+200,shift:+800,neg_wrong_song,neg_wrap_1",
    )
    p_eval.add_argument("--only", help="Comma-separated clip IDs or group names")
    p_eval.add_argument("--manifest", type=Path, action="append", required=True)

    p_perf = sub.add_parser("perf", help="Measure cold/warm load, inference, RSS, VRAM, and GPU fail-closed")
    p_perf.add_argument("--helper", type=Path, required=True)
    p_perf.add_argument("--model", type=Path, required=True)
    p_perf.add_argument("--refiner", type=Path)
    p_perf.add_argument("--hubert", type=Path)
    p_perf.add_argument("--device", default="gpu", choices=("auto", "gpu", "cpu"))
    p_perf.add_argument("--threads", type=int, default=3)
    p_perf.add_argument("--manifest", type=Path, action="append", required=True)

    args = parser.parse_args()
    result = run_eval(args) if args.cmd == "eval" else run_perf(args)
    print(json.dumps(result, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
