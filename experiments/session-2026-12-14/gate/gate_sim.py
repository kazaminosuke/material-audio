#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Simulation of the automatic "skip correction" gate for AI lyric timing.

This is a SIMULATION, not a measurement on real audio. Ground truth G,
original timings O and the free alignment F are synthesised; the error model
of F is calibrated to the measured statistics in docs/history (see README.md
and ERROR MODEL below). Everything is deterministic for a given BASE_SEED.

Run:  python3 -I -B gate_sim.py            (writes CSVs next to this file)
      python3 -I -B gate_sim.py --seeds 100 (quicker)
"""

import csv
import math
import os
import sys

import numpy as np

BASE_SEED = 20261214
HERE = os.path.dirname(os.path.abspath(__file__))

# ---------------------------------------------------------------- helper (ai/src/timing.rs)
FRAME_MS = 20.0
NEARBY_MS = 500.0
CLEAR = 0.85
FAINT = 0.4
FAINT_MS = 200.0
TOGETHER_MS = 150.0
AGREED = 0.3

# ---------------------------------------------------------------- app side
K_UNNOTICED = 60   # LyricsTools.cpp kUnnoticed
K_NOTICED = 120    # LyricsTools.cpp kNoticed


def mode_offset(apart, sure):
    """`offset()` in timing.rs: confidence-weighted Gaussian mode over the
    candidate offsets (sigma TOGETHER_MS) and the weighted share near it."""
    if len(apart) == 0:
        return 0.0, 0.0
    d = (apart[:, None] - apart[None, :]) / TOGETHER_MS
    m = np.exp(-(d * d) / 2.0)            # m[candidate, each]
    agree = m @ sure
    # Rust max_by keeps the last of equal maxima
    best = len(agree) - 1 - int(np.argmax(agree[::-1]))
    near = sure * m[best]
    total = agree[best]
    middle = float((near * apart).sum() / total)
    return middle, float(total / sure.sum())


def helper(F, c, O, dur):
    """`lay()` with known times. Simplification: the anchored re-alignment
    returns the free estimate F for believed lines (same acoustic evidence)
    and O+offset for the others."""
    n = len(F)
    present = ~np.isnan(F)
    apart = F[present] - O[present]
    sure = c[present] + 1e-6
    by, agreement = mode_offset(apart, sure)
    out = F.copy()
    heard = present.copy()
    anchored = agreement >= AGREED
    if anchored:
        E = O + by
        near = np.where(c < FAINT, FAINT_MS, NEARBY_MS)
        believed = present & ((np.abs(np.nan_to_num(F, nan=1e12) - E) < near) | (c >= CLEAR))
        out = np.where(believed, F, np.maximum(E, 0.0))
        heard = believed
    # `hold()`: a line never heard starts where the next one does
    nxt = dur
    for i in range(n - 1, -1, -1):
        if np.isnan(out[i]):
            out[i] = nxt
        out[i] = min(out[i], dur)
        nxt = out[i]
    return {
        "out": out,
        "heard": heard,
        "conf": float(c.mean()),
        "offset": by if anchored else None,
        "agreement": agreement,
        "anchored": anchored,
    }


def any_better(out, O, by):
    """LyricsTools::Timed::isAnyBetter for a correction."""
    by = 0.0 if by is None else by
    moved = int((np.abs(np.round(out) - O - round(by)) >= K_NOTICED).sum())
    return abs(by) >= K_UNNOTICED or moved > 0


# ---------------------------------------------------------------- OLD gate (LyricsPreparation.cpp)
def gate_old(h, F, c, O, dur, P=None):
    n = len(O)
    if h["conf"] < 0.5:
        return None, "weak"
    if not h["anchored"] or h["agreement"] < 0.75:
        return None, "mismatch"
    if abs(h["offset"]) > 1200:
        return None, "implausible"
    out = np.round(h["out"])
    last = -1
    for i in range(n):
        s = out[i]
        if s < 0 or s <= last or s >= dur:
            return None, "implausible"
        if abs(s - O[i]) > 1500:
            return None, "implausible"
        last = s
    if int(h["heard"].sum()) * 4 < n * 3:
        return None, "implausible"
    if not any_better(out, O, h["offset"]):
        return None, "unchanged"
    return out, "anchor"


# ---------------------------------------------------------------- NEW gates
DEFAULT = {
    "weak": 0.5,         # mean confidence below this: never correct
    "agree": 0.6,        # global agreement needed by the anchored path
    "dead": 250.0,       # a line within this of its expected time keeps the expected time
    "move_conf": 0.4,    # a move of dead..near_ms needs this confidence (helper: FAINT)
    "near_ms": 500.0,    # a move of near_ms..far_ms needs clear_conf (helper: NEARBY_MS)
    "clear_conf": 0.85,  # (helper: CLEAR)
    "far_ms": 1500.0,    # a line moving further than this from its expected time ...
    "far_conf": 0.85,    # ... is kept only when its own confidence reaches this
    "far_frac": 0.25,    # and at most this share of lines may move that far
    "repair_conf": 0.5,  # an expected time out of order may take the free time at this confidence
    "heard": 0.75,       # share of lines believed (as before)
    "local_w": 3,        # local path: +-lines in the window
    "local_agree": 0.5,  # local path: window agreement per line
    "local_frac": 0.8,   # local path: share of lines whose window agrees
    "step_ms": 1000.0,   # local path: a change of local offset larger than this is a step
    "max_steps": 0,      # local path: at most this many steps (0: drift only)
    "min_gap": 300.0,    # consecutive free starts closer than this = pile-up
    "pile_frac": 0.05,   # at most this share of gaps may be pile-ups
    "r_conf": 0.75,      # resync path: mean confidence
    "r_sure": 0.9,       # resync path: share of lines with confidence >= 0.5
}


def piles(F, P):
    """share of consecutive free starts closer than min_gap (U11-like collapse)"""
    if len(F) < 2 or np.isnan(F).any():
        return 1.0
    return float((np.diff(F) < P["min_gap"]).mean())


def believed_rule(F, c, E):
    """the helper's rule, as the gate can recompute it from the free result"""
    Ff = np.nan_to_num(F, nan=1e12)
    near = np.where(c < FAINT, FAINT_MS, NEARBY_MS)
    return ~np.isnan(F) & ((np.abs(Ff - E) < near) | (c >= CLEAR))


def refine(F, c, E, dur, P):
    """Gate-side decision per line around the expected times E (O plus a
    global or local offset). O is not treated as ground truth: a line whose
    expected time is out of order with its neighbours may take its free time.
    A doubtful far move is held at E instead of rejecting the song."""
    n = len(F)
    Ff = np.nan_to_num(F, nan=-1e12)
    has = ~np.isnan(F)
    d = np.abs(Ff - E)
    # heard where expected, within the free alignment's own noise
    ok = has & ((d < P["dead"]) & ((c >= FAINT) | (d < FAINT_MS))
                | (d < P["near_ms"]) & (c >= P["move_conf"])
                | (d <= P["far_ms"]) & (c >= P["clear_conf"])
                | (c >= max(P["clear_conf"], P["far_conf"])))
    move = ok & (d >= P["dead"])
    far = move & (d > P["far_ms"])
    if far.sum() > P["far_frac"] * n:
        return None, "far"
    out = np.where(move, Ff, E)
    for _ in range(n):
        bad = np.where(np.diff(out) <= 0)[0]
        if len(bad) == 0:
            break
        changed = False
        for b in bad:
            for j in (b, b + 1):
                lo = out[j - 1] if j > 0 else -1.0
                hi = out[j + 1] if j + 1 < n else dur
                if far[j]:            # a far move that breaks the order: hold
                    out[j], far[j], move[j], ok[j], changed = E[j], False, False, False, True
                elif (not move[j] and has[j] and c[j] >= P["repair_conf"]
                      and lo < Ff[j] < hi and out[j] != Ff[j]):
                    out[j], move[j], ok[j], changed = Ff[j], True, True, True
        if not changed:
            break
    out = np.round(out)
    if (np.diff(out) <= 0).any() or out[0] < 0 or out[-1] >= dur:
        return None, "order"
    if ok.sum() < P["heard"] * n:
        return None, "heard"
    return out, None


def local_offsets(F, c, O, w):
    n = len(F)
    lo = np.zeros(n)
    la = np.zeros(n)
    for i in range(n):
        a, b = max(0, i - w), min(n, i + w + 1)
        f, cc, o = F[a:b], c[a:b], O[a:b]
        m = ~np.isnan(f)
        lo[i], la[i] = mode_offset(f[m] - o[m], cc[m] + 1e-6)
    return lo, la


def local_expected(F, c, O, P, cache):
    key = ("local", P["local_w"])
    if cache is not None and key in cache:
        lo, la = cache[key]
    else:
        lo, la = local_offsets(F, c, O, P["local_w"])
        if cache is not None:
            cache[key] = (lo, la)
    if (la >= P["local_agree"]).mean() < P["local_frac"]:
        return None, "local-disagree"
    jumps = np.diff(lo)
    steps = np.where(np.abs(jumps) > P["step_ms"])[0]
    # a run of neighbouring jumps is one step
    count = int(len(steps) and 1 + (np.diff(steps) > P["local_w"]).sum())
    if count > P["max_steps"]:
        return None, "local-steps"
    for s in steps:
        if jumps[s] < 0 and O[s + 1] - O[s] < -jumps[s] + 1000:
            # the recording would have lost time where the lyrics have a line
            return None, "local-removed"
    # near a step a line takes whichever nearby offset its own start fits
    n = len(F)
    E = O + lo
    w = P["local_w"]
    for i in range(n):
        if np.isnan(F[i]):
            continue
        cand = lo[max(0, i - w):i + w + 1]
        best = cand[np.argmin(np.abs(cand - (F[i] - O[i])))]
        if abs(best - (F[i] - O[i])) < NEARBY_MS:
            E[i] = O[i] + best
    return E, None


def gate_new(h, F, c, O, dur, P, local=False, resync=False, cache=None):
    if h["conf"] < P["weak"]:
        return None, "weak"
    why = "mismatch"
    # A: one global offset; lines trusted by their own evidence
    if h["anchored"] and h["agreement"] >= P["agree"]:
        out, why = refine(F, c, O + h["offset"], dur, P)
        if out is not None:
            if not any_better(out, O, h["offset"]):
                return None, "unchanged"
            return out, "anchor"
    # L: piecewise offset (drift, inserted section, many wrong lines)
    if local:
        if piles(F, P) > P["pile_frac"]:
            why = "local-piles"
        else:
            E, why = local_expected(F, c, O, P, cache)
            if E is not None:
                out, why = refine(F, c, E, dur, P)
                if out is not None:
                    if not any_better(out, O, 0.0):
                        return None, "unchanged"
                    return out, "local"
                why = "local-" + why
    # R: the lyrics' clock shares nothing with the song: free alignment alone
    if resync and not h["anchored"]:
        if np.isnan(F).any():
            return None, "r-unheard"
        if h["conf"] < P["r_conf"]:
            return None, "r-weak"
        if (c >= 0.5).mean() < P["r_sure"]:
            return None, "r-unsure"
        if piles(F, P) > P["pile_frac"]:
            return None, "r-piles"
        out = np.round(F)
        if (np.diff(out) <= 0).any() or out[0] < 0 or out[-1] >= dur:
            return None, "r-order"
        if not any_better(out, O, 0.0):
            return None, "unchanged"
        return out, "resync"
    return None, why


STEPS = {"max_steps": 1}

GATES = {
    "OLD": lambda h, F, c, O, d, P, cache: gate_old(h, F, c, O, d),
    "C1_anchor": lambda h, F, c, O, d, P, cache: gate_new(h, F, c, O, d, P, cache=cache),
    "C2_anchor_resync": lambda h, F, c, O, d, P, cache: gate_new(h, F, c, O, d, P, resync=True, cache=cache),
    "C3_anchor_local_resync": lambda h, F, c, O, d, P, cache: gate_new(h, F, c, O, d, P, local=True, resync=True, cache=cache),
    "C4_C3_with_one_step": lambda h, F, c, O, d, P, cache: gate_new(h, F, c, O, d, {**P, **STEPS}, local=True, resync=True, cache=cache),
}
RECOMMENDED = "C3_anchor_local_resync"

# ---------------------------------------------------------------- ERROR MODEL
# Calibration (all w2v-BERT unless stated; docs/history):
#  whole-song-edges-2026-12-13.csv, line_start, w2v-bert-lyrics/generate:
#    median |err| J1full 69, J3full 55, PJSsuite 14, T6 23, T7 46.5, T7-kana 41.5 ms
#    P95 178, 128, 63, 81, 70 ms: lighter-tailed than Laplace (Laplace with
#    median 69 would give P95 300) -> per-song Gaussian core, median of the
#    zero-mean part U(15, 80) ms; human-voice panel median 100 / P95 235 is
#    near the top of that range
#    signed mean -21.5, -8.1, -3.9, -26.2, -57.5 (T7-kana) ms -> bias N(-20, 20)
#    >=500 ms: 0/26, 0/42, 0/23, 0/20, 7/44 (T7), 1/44 (T7-kana)
#  singing-panel-2026-12-14.csv, line start, w2v: human 3/94 >=500 (max 2170),
#    ds 4/64 >=500 (max 683), cv 12/64 >=500 (max 3661).
#    pooled "normal" gross rate (J1,J3,PJS,T6,T7,human,ds) 14/313 = 4.5 %
#    -> per-song gross rate: 50 % U(0,1%), 35 % U(2,6%), 15 % U(10,20%) (mean ~3.9 %)
#    gross |err|: measured >=1000 / >=500 = 1/14 for the normal cases above
#    (T7 max 834, human max 2170, ds max 683) and 9/26 with cv (max 3661)
#    -> 90 % log-uniform 400-1200 ms, 10 % log-uniform 1.2-15 s (ratio ~0.30)
#    (singing-alternatives-2026-12-13.md: max 15.9 s on T6; U11 mean 4.8 s)
#  lyrics-timing/expanded CSVs: song confidence of usable results 0.72-1.0 (w2v),
#    0.58-0.99 (hubert/mms) -> normal song confidence U(0.65, 0.98)
#    failures: wav2vec2-en J1 0.396 (mean 4051 ms), hubert J1 0.361, J3 0.460
#    (max 1177 ms) -> weak recording confidence U(0.30, 0.60)
#  lyrics-timing-cpu-2026-12-13.md l.49: lines >=0.85 vs <0.85 differ little
#    (107 vs 96 ms) -> core error independent of line confidence; only gross
#    lines are pushed down in confidence, and a share Q_CW of them is not
#    ("confident wrong", e.g. a repeated phrase; not measured -> assumption).
#  Free alignment is monotone (a lattice path): enforced with FRAME_MS gaps.

MODELS = {
    "base": {"gross_mul": 1.0, "far_share": 0.10, "q_cw": 0.25, "weak_hi": 0.60, "wrong_hi": 0.55, "rep_conf": (0.60, 0.85)},
    "stress": {"gross_mul": 2.0, "far_share": 0.30, "q_cw": 0.50, "weak_hi": 0.70, "wrong_hi": 0.75, "rep_conf": (0.70, 0.92)},
}


def make_song(rng):
    n = int(rng.integers(20, 61))
    intro = rng.uniform(5000, 25000)
    gaps = rng.uniform(1800, 5500, n - 1)
    for b in rng.choice(n - 1, int(rng.integers(0, 4)), replace=False):
        gaps[b] += rng.uniform(6000, 20000)
    G = intro + np.concatenate([[0.0], np.cumsum(gaps)])
    dur = G[-1] + rng.uniform(3000, 6000) + rng.uniform(5000, 30000)
    return np.round(G), float(round(dur))


def monotone(F, dur):
    F = F.copy()
    n = len(F)
    F = np.clip(F, 0, dur - FRAME_MS * (n + 1))
    for i in range(1, n):
        F[i] = max(F[i], F[i - 1] + FRAME_MS)
    return F


def free_align(rng, G, dur, kind, M):
    n = len(G)
    if kind == "wrongtext":
        song_c = rng.uniform(0.15, M["wrong_hi"])
        F = np.sort(rng.uniform(0, dur - 2000, n))
        F = monotone(F, dur)
        c = np.clip(song_c + rng.normal(0, 0.12, n), 0.02, 1.0)
        return F, c
    weak = kind == "weak"
    if weak:
        song_c = rng.uniform(0.30, M["weak_hi"])
        p_g = rng.uniform(0.3, 0.9)
    else:
        song_c = rng.uniform(0.65, 0.98)
        lo, hi = [(0.0, 0.01), (0.02, 0.06), (0.10, 0.20)][rng.choice(3, p=[0.5, 0.35, 0.15])]
        p_g = min(1.0, rng.uniform(lo, hi) * M["gross_mul"])
    core_med = rng.uniform(15, 80)
    bias = rng.normal(-20, 20)
    e = bias + rng.normal(0, core_med / 0.6745, n)
    gross = rng.random(n) < p_g
    lo_g, hi_g = (800, 12000) if weak else (400, 1200)
    mag = np.exp(rng.uniform(math.log(lo_g), math.log(hi_g), n))
    far = rng.random(n) < M["far_share"]
    mag = np.where(far & (not weak), np.exp(rng.uniform(math.log(1200), math.log(15000), n)), mag)
    e = np.where(gross, rng.choice([-1, 1], n) * mag, e)
    F = G + e
    confident_wrong = np.zeros(n, bool)
    if kind == "repeat":
        song_c = rng.uniform(*M["rep_conf"])
        m = int(round(rng.uniform(0.3, 0.7) * n))
        k = int(rng.integers(0, n - m + 1))
        F[k:k + m] += rng.choice([-1, 1]) * rng.uniform(8000, 20000)
        confident_wrong[k:k + m] = True
    if weak and rng.random() < 0.5:
        # collapse to the ends (U11: "両端に張り付いた弱い全曲推定")
        a = int(rng.integers(0, n // 3))
        b = int(rng.integers(n - n // 3, n + 1))
        F[:a] = rng.uniform(0, 1500, a)
        F[b:] = dur - rng.uniform(1500, 3000, n - b)
    F = monotone(F, dur)
    displaced = np.abs(F - G) > 300
    c = np.clip(song_c + rng.normal(0, 0.12 if weak else 0.07, n), 0.02, 1.0)
    keep = (rng.random(n) < M["q_cw"]) | confident_wrong
    drop = rng.uniform(0.15, 0.45, n)
    c = np.where(displaced & ~keep, np.clip(c - drop, 0.02, 1.0), c)
    unheard = rng.random(n) < (0.05 if weak else 0.005)
    F = np.where(unheard, np.nan, F)
    return F, c


SCENARIOS = [
    # name, kind of free alignment, O transform, group
    ("a_correct", "normal", ("jitter",), "keep"),
    ("a2_sloppy_lines", "normal", ("sloppy",), "keep"),
    ("b_off_0.3s", "normal", ("offset", 300), "fix"),
    ("b_off_0.8s", "normal", ("offset", 800), "fix"),
    ("b_off_1.5s", "normal", ("offset", 1500), "fix"),
    ("b_off_3s", "normal", ("offset", 3000), "fix"),
    ("b_off_6s", "normal", ("offset", 6000), "fix"),
    ("c_lines_10pct", "normal", ("lines", 0.10), "fix"),
    ("c_lines_25pct", "normal", ("lines", 0.25), "fix"),
    ("c_lines_40pct", "normal", ("lines", 0.40), "fix"),
    ("d_drift_0.5-1pct", "normal", ("drift", 0.005, 0.01), "fix"),
    ("d_drift_1-2pct", "normal", ("drift", 0.01, 0.02), "fix"),
    ("e_step_version", "normal", ("step",), "fix"),
    ("f_unrelated_times", "normal", ("random",), "fix"),
    ("f_wrong_song_text", "wrongtext", ("jitter",), "protect"),
    ("g_weak_audio", "weak", ("jitter",), "protect"),
    ("g_weak_audio_off1.5s", "weak", ("offset", 1500), "protect"),
    ("g_repeat_confident_wrong", "repeat", ("jitter",), "protect"),
]


def make_original(rng, G, dur, how):
    n = len(G)
    O = G + rng.choice([-1, 1], n) * rng.uniform(0, 80, n)
    if how[0] == "offset":
        O = O - rng.choice([-1, 1]) * how[1]
    elif how[0] == "sloppy":
        # not in the brief: 20 % of lines 150-500 ms off, what a dead zone would leave
        idx = rng.choice(n, int(round(0.2 * n)), replace=False)
        O[idx] += rng.choice([-1, 1], len(idx)) * rng.uniform(150, 500, len(idx))
    elif how[0] == "lines":
        idx = rng.choice(n, int(round(how[1] * n)), replace=False)
        O[idx] += rng.choice([-1, 1], len(idx)) * rng.uniform(500, 4000, len(idx))
    elif how[0] == "drift":
        r = rng.choice([-1, 1]) * rng.uniform(how[1], how[2])
        O = O * (1 + r)
    elif how[0] == "step":
        k = int(rng.integers(n // 4, 3 * n // 4 + 1))
        O[k:] -= rng.choice([-1, 1]) * rng.uniform(1000, 12000)
    elif how[0] == "random":
        other, _ = make_song(rng)
        O = np.interp(np.linspace(0, 1, n), np.linspace(0, 1, len(other)), other)
    return np.maximum(np.round(O), 0.0)


def trial(scen_index, seed, model):
    name, kind, how, group = SCENARIOS[scen_index]
    rng = np.random.default_rng([BASE_SEED, scen_index, seed])
    G, dur = make_song(rng)
    F, c = free_align(rng, G, dur, kind, MODELS[model])
    O = make_original(rng, G, dur, how)
    # For the wrong song the lyrics' own clock is the only reference: any
    # accepted change is counted against it.
    if kind == "wrongtext":
        G = O.copy()
    return G, dur, F, c, O


# ---------------------------------------------------------------- metrics
def pct(x, q):
    return float(np.percentile(x, q)) if len(x) else float("nan")


def evaluate(gate, P, seeds, model="base", scenarios=None):
    rows = []
    for si, (name, kind, how, group) in enumerate(SCENARIOS):
        if scenarios and name not in scenarios:
            continue
        acc = 0
        paths = {}
        reasons = {}
        harm = harm_tol = 0
        acc_out, acc_O, fin, orig = [], [], [], []
        for seed in range(seeds):
            G, dur, F, c, O = trial(si, seed, model)
            h = helper(F, c, O, dur)
            out, why = GATES[gate](h, F, c, O, dur, P, {})
            eO = np.abs(O - G)
            orig.append(eO)
            if out is None:
                reasons[why] = reasons.get(why, 0) + 1
                fin.append(eO)
                continue
            acc += 1
            paths[why] = paths.get(why, 0) + 1
            e = np.abs(out - G)
            acc_out.append(e)
            acc_O.append(eO)
            fin.append(e)
            worse = (e > eO + 100).mean() > 0.10
            if worse or np.median(e) > np.median(eO):
                harm += 1
            if worse or np.median(e) > np.median(eO) + 20:
                harm_tol += 1
        A = np.concatenate(acc_out) if acc_out else np.array([])
        AO = np.concatenate(acc_O) if acc_O else np.array([])
        Fn = np.concatenate(fin)
        On = np.concatenate(orig)
        rows.append({
            "model": model, "gate": gate, "scenario": name, "group": group, "trials": seeds,
            "accept": acc / seeds,
            "path_anchor": paths.get("anchor", 0) / seeds,
            "path_local": paths.get("local", 0) / seeds,
            "path_resync": paths.get("resync", 0) / seeds,
            "harm": harm / seeds, "harm_tol20": harm_tol / seeds,
            "acc_mean": A.mean() if len(A) else float("nan"),
            "acc_mean_O": AO.mean() if len(AO) else float("nan"),
            "acc_median": pct(A, 50), "acc_median_O": pct(AO, 50),
            "acc_p95": pct(A, 95), "acc_p95_O": pct(AO, 95),
            "acc_max": A.max() if len(A) else float("nan"),
            "acc_max_O": AO.max() if len(AO) else float("nan"),
            "final_mean": Fn.mean(), "final_median": pct(Fn, 50), "final_p95": pct(Fn, 95),
            "final_ge500": float((Fn >= 500).mean()),
            "orig_mean": On.mean(), "orig_median": pct(On, 50), "orig_p95": pct(On, 95),
            "orig_ge500": float((On >= 500).mean()),
            "top_reject": max(reasons, key=reasons.get) if reasons else "",
        })
    return rows


def summary(rows):
    fix = [r for r in rows if r["group"] == "fix"]
    keep = [r for r in rows if r["group"] == "keep"]
    prot = [r for r in rows if r["group"] == "protect"]
    return {
        "fix_accept": np.mean([r["accept"] for r in fix]),
        "fix_final_mean": np.mean([r["final_mean"] for r in fix]),
        "fix_final_ge500": np.mean([r["final_ge500"] for r in fix]),
        "keep_harm_tol20": np.mean([r["harm_tol20"] for r in keep]),
        "all_harm": np.mean([r["harm"] for r in rows]),
        "all_harm_tol20": np.mean([r["harm_tol20"] for r in rows]),
        "protect_accept": np.mean([r["accept"] for r in prot]),
        "protect_harm": np.mean([r["harm"] for r in prot]),
    }


SENSITIVITY = [
    ("weak", [0.45, 0.55]),
    ("repair_conf", [0.4, 0.6]),
    ("step_ms", [700.0, 1500.0]),
    ("max_steps", [1, 2]),
    ("agree", [0.5, 0.55, 0.7, 0.75]),
    ("far_ms", [1000.0, 2500.0]),
    ("far_conf", [0.9, 0.95]),
    ("move_conf", [0.6, 0.7]),
    ("clear_conf", [0.75, 0.9]),
    ("far_frac", [0.15, 0.35]),
    ("heard", [0.65, 0.85]),
    ("dead", [0.0, 150.0, 350.0]),
    ("local_w", [2, 5]),
    ("local_agree", [0.4, 0.6]),
    ("local_frac", [0.7, 0.9]),
    ("min_gap", [200.0, 500.0]),
    ("pile_frac", [0.02, 0.10]),
    ("r_conf", [0.70, 0.80]),
    ("r_sure", [0.80, 0.95]),
]


def write(path, rows):
    with open(path, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
        w.writeheader()
        for r in rows:
            w.writerow({k: (f"{v:.4f}" if isinstance(v, float) else v) for k, v in r.items()})


def calibration(seeds):
    """pooled statistics of the simulated free alignment, to set beside the
    measured ones (README)"""
    rows = []
    for model in MODELS:
        for kind in ("normal", "weak", "repeat", "wrongtext"):
            errs, confs = [], []
            for seed in range(seeds):
                rng = np.random.default_rng([BASE_SEED, 999, seed])
                G, dur = make_song(rng)
                F, c = free_align(rng, G, dur, kind, MODELS[model])
                m = ~np.isnan(F)
                e = np.abs(F[m] - G[m])
                errs.append(e)
                confs.append(c.mean())
            e = np.concatenate(errs)
            rows.append({"model": model, "kind": kind, "lines": len(e),
                         "mean": float(e.mean()), "median": pct(e, 50), "p95": pct(e, 95),
                         "ge250": float((e >= 250).mean()), "ge500": float((e >= 500).mean()),
                         "ge1000": float((e >= 1000).mean()),
                         "song_conf_p10": pct(np.array(confs), 10), "song_conf_p50": pct(np.array(confs), 50),
                         "song_conf_p90": pct(np.array(confs), 90)})
    return rows


def main():
    seeds = 400
    if "--seeds" in sys.argv:
        seeds = int(sys.argv[sys.argv.index("--seeds") + 1])
    P = dict(DEFAULT)
    write(os.path.join(HERE, "gate_calibration.csv"), calibration(seeds))
    rows = []
    for model in ("base", "stress"):
        for gate in GATES:
            rows += evaluate(gate, P, seeds, model)
            print(model, gate, {k: round(float(v), 4) for k, v in summary(rows[-len(SCENARIOS):]).items()},
                  file=sys.stderr)
    write(os.path.join(HERE, "gate_sim.csv"), rows)

    sens = []
    s_seeds = max(50, seeds // 2)
    base = summary(evaluate(RECOMMENDED, P, s_seeds))
    sens.append({"param": "(default)", "value": "", **base})
    for key, values in SENSITIVITY:
        for v in values:
            Q = dict(P)
            Q[key] = v
            s = summary(evaluate(RECOMMENDED, Q, s_seeds))
            sens.append({"param": key, "value": v, **s})
            print("sens", key, v, {k: round(float(x), 4) for k, x in s.items()}, file=sys.stderr)
    write(os.path.join(HERE, "gate_sensitivity.csv"), sens)


if __name__ == "__main__":
    main()
