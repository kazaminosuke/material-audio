#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Private, offline ggml comparison. Emit anonymized timing errors and runtime only."""
import argparse
import contextlib
import fcntl
import json
from pathlib import Path
import statistics
import subprocess
import sys
import time

TOOLS = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(TOOLS), str(TOOLS / "tifa-boundaries")]
import benchmark_boundaries as score
import compare
import pjs


def command(probe, model, device):
    # Do not expose model ZIPs, labels, network, user's devices, or environment.
    # The optional software Vulkan run deliberately uses no /dev/dri devices.
    args = ["bwrap", "--unshare-all", "--new-session", "--die-with-parent", "--clearenv",
            "--ro-bind", "/usr", "/usr", "--symlink", "usr/lib", "/lib",
            "--symlink", "usr/lib", "/lib64", "--dev", "/dev", "--proc", "/proc",
            "--tmpfs", "/tmp", "--setenv", "HOME", "/tmp", "--setenv", "PATH", "/usr/bin",
            "--setenv", "OMP_NUM_THREADS", "3", "--setenv", "LP_NUM_THREADS", "2",
            "--setenv", "VK_DRIVER_FILES", "/usr/share/vulkan/icd.d/lvp_icd.json",
            "--ro-bind", str(probe.resolve().parent), "/bin",
            "--ro-bind", str(model.resolve()), "/model/" + model.name]
    if device == "lavapipe":
        # ggml excludes CPU Vulkan devices by default. The sandbox exposes
        # only the lavapipe ICD and no hardware; this opts in to that one ICD.
        args += ["--setenv", "GGML_VK_VISIBLE_DEVICES", "0"]
    return args + ["--", "/usr/bin/time", "-f", "probe_time %U %S %M", "/bin/" + probe.name, "cpu" if device == "cpu" else "vulkan", "/model/" + model.name]


def request(pcm, phones):
    if len(pcm) % 2 or not 9600 <= len(pcm) <= 36 * 96000:
        raise ValueError("duration")
    return json.dumps(dict(samples=len(pcm) // 2, phones=phones)).encode() + b"\n" + pcm


def from_text(path, dictionaries):
    for row in json.loads(path.read_text()):
        src = path.parent / row["pcm"]
        if src.is_symlink() or src.resolve().parent != path.resolve().parent or src.stat().st_size > 960000:
            raise ValueError("clip")
        pcm = src.read_bytes()
        phones, groups = compare.prepare([line["text"] for line in row["lines"]], *dictionaries)
        raw = subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-threads", "1", "-filter_threads", "1",
                              "-f", "s16le", "-ac", "1", "-ar", "16000", "-i", "pipe:0", "-ar", "48000",
                              "-f", "s16le", "pipe:1"], input=pcm, capture_output=True, timeout=10, check=True).stdout
        if len(raw) != 3 * len(pcm):
            raise ValueError("resample")
        yield request(raw, phones), len(raw) / 96000, (row["lines"], groups)


def from_phones(audio, manual, indices):
    with pjs.archive(audio, "683c00253ee35a62d50de0375bb9d8e003a74338d4ce3495ac3f7ad096abc1ca") as a, \
            pjs.archive(manual, "26ae51878467e444049b690dbd41181a10fb48d2152efe18f168ff60f909ea80") as b:
        for index in indices:
            tag = f"pjs{index:03d}"
            pcm = pjs.recording(a, tag)
            rows = pjs.labels(b, tag)
            yield request(pcm, [r[0] for r in rows]), len(pcm) / 96000, (rows, None)


def errors(prediction, reference):
    # Treat zero-width skips as missing edges, never as valid phonemes.
    rows, groups = reference
    spans = prediction["spans"]
    if groups is None:
        if len(spans) != len(rows):
            raise ValueError("alignment length")
        return {"phone_" + what: {i: (s[j] - r[j + 1] if s[0] < s[1] else None)
                                  for i, (s, r) in enumerate(zip(spans, rows))}
                for j, what in enumerate(("start", "end"))}
    if len(spans) != groups[-1][1]:
        raise ValueError("alignment length")
    output = compare.project(spans, groups)
    for line, (first, last, words, morae) in zip(output, groups):
        line["heard"] = all(spans[k][0] < spans[k][1] for k in range(first, last))
    return {k: v for k, v in score.boundaries(rows, output).items() if not k.startswith("phone")}


@contextlib.contextmanager
def guard(lock):
    if not lock:
        yield
        return
    with lock.open("rb") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        if next(int(s.split()[1]) for s in Path("/proc/meminfo").read_text().splitlines()
                if s.startswith("MemAvailable:")) < 4 * 1024 * 1024:
            raise ValueError("insufficient memory")
        yield


def measure(cmd, batch):
    data = b"".join(entry[0] for entry in batch)
    start = time.monotonic()
    proc = subprocess.run(cmd, input=data, capture_output=True, timeout=120, check=True)
    elapsed = time.monotonic() - start
    packets = [json.loads(line) for line in proc.stdout.splitlines()]
    if [p["index"] for p in packets] != list(range(len(batch))):
        raise ValueError("response order")
    # The host can see only bwrap's launcher time. Measure inside the
    # namespace so child CPU (all threads) and final peak RSS are included.
    _, user, system, peak = next(line.split() for line in proc.stderr.splitlines()
                                 if line.startswith(b"probe_time "))
    packets[-1]["peak_kib"] = max(packets[-1]["peak_kib"], int(peak))
    if "vulkan" in cmd and b"llvmpipe" not in proc.stderr.lower():
        raise ValueError("unconfirmed software renderer")
    return packets, elapsed, float(user) + float(system)


def summarize(details):
    diffs = [row["diff"] for row in details]
    source = sum(row["duration"] for row in details)
    infer = sum(row["seconds"] for row in details)
    return dict(edges=score.summaries(score.combined(diffs)), cases=len(details),
                skipped_phones=sum(row["skipped"] for row in details),
                affected=sum(bool(row["skipped"]) for row in details),
                source_seconds=source, infer_seconds=infer, infer_rtf=infer / source,
                peak_kib=max(row["peak_kib"] for row in details))


def run(cmd, cases, batch_size, lock):
    details = []
    measured = []
    for start in range(0, len(cases), batch_size):
        batch = cases[start:start + batch_size]
        with guard(lock):
            packets, elapsed, cpu = measure(cmd, batch)
        measured.append(dict(wall_seconds=elapsed, cpu_seconds=cpu, setup=packets[0]["setup_seconds"]))
        for packet, (_, duration, reference) in zip(packets, batch):
            details.append(dict(diff=errors(packet, reference), duration=duration, skipped=packet["skipped"],
                                peak_kib=packet["peak_kib"], seconds=packet["seconds"]))
    report = summarize(details)
    report.update(batches=len(measured), wall_seconds=sum(r["wall_seconds"] for r in measured),
                  cpu_seconds=sum(r["cpu_seconds"] for r in measured),
                  median_setup_seconds=statistics.median(r["setup"] for r in measured),
                  model=packets[0]["model"], model_sha256=packets[0]["model_sha256"])
    report["wall_rtf"] = report["wall_seconds"] / report["source_seconds"]
    report["cpu_pct_one_core"] = 100 * report["cpu_seconds"] / report["wall_seconds"]
    report["per_clip"] = [summarize([row]) for row in details]
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("probe", type=Path)
    parser.add_argument("model", type=Path)
    parser.add_argument("--device", choices=("cpu", "lavapipe"), default="cpu")
    parser.add_argument("--lock", type=Path)
    parser.add_argument("--batch", type=int, choices=range(1, 17), default=4)
    parser.add_argument("--dictionaries", type=Path)
    sources = parser.add_mutually_exclusive_group(required=True)
    sources.add_argument("--manifest", type=Path, nargs="+")
    sources.add_argument("--pjs", type=Path, nargs=2, metavar=("CORPUS", "LABELS"))
    parser.add_argument("--indices", nargs="+", type=int, choices=range(1, 101))
    args = parser.parse_args()
    if args.pjs:
        cases = list(from_phones(*args.pjs, args.indices or list(range(1, 101))))
    else:
        if args.indices or not args.dictionaries:
            parser.error("use --dictionaries (not --indices) for text runs")
        dictionaries = compare.load_dictionaries(args.dictionaries)
        cases = [c for path in args.manifest for c in from_text(path, dictionaries)]
    result = run(command(args.probe, args.model, args.device), cases, args.batch, args.lock)
    result.update(device=args.device, input="gold_phones" if args.pjs else "lyrics")
    print(json.dumps(result, allow_nan=False))


if __name__ == "__main__":
    main()
