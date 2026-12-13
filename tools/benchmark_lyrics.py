#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare local swiftify-ai models with labelled 16 kHz PCM. No network or text in reports."""

import argparse
from array import array
import json
import math
import os
from pathlib import Path
from random import Random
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


def nvidia_vram(fdinfo):
    """Linux DRM resident KiB for one NVIDIA client. Avoid double-counted fds."""
    clients = {}
    try:
        for fd in fdinfo.iterdir():
            props = {}
            for line in fd.read_text(errors="replace").splitlines():
                key, _, value = line.partition(":")
                props[key] = value.strip()
            if not props.get("drm-driver", "").startswith("nvidia"):
                continue
            client = (props.get("drm-pdev"), props["drm-client-id"])
            amount, *unit = props["drm-resident-vram"].split()
            size = int(amount) * {(): 1, ("KiB",): 1024, ("MiB",): 1024**2}[tuple(unit)]
            clients[client] = max(clients.get(client, 0), size)
    except (OSError, KeyError, ValueError):
        return None
    # Shared buffers between clients cannot be attributed reliably.
    return next(iter(clients.values())) // 1024 if len(clients) == 1 else None


def is_nvidia(card):
    return (isinstance(card, dict) and card.get("integrated") is False
            and "nvidia" in str(card.get("name", "")).lower())


def infer(helper, payload, timeout, gpu=False):
    """One cold worker. Only the helper's status and memory, never system-wide deltas."""
    start = monotonic()
    cpu = os.times()
    stop = Event()
    peak = vram = None
    with subprocess.Popen([helper], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL) as process:
        def sample():
            nonlocal peak, vram
            proc = Path(f"/proc/{process.pid}")
            while not stop.is_set():
                try:
                    for line in (proc / "status").read_text().splitlines():
                        if line.startswith("VmHWM:"):
                            peak = max(peak or 0, int(line.split()[1]))
                except OSError:
                    return
                if gpu:
                    size = nvidia_vram(proc / "fdinfo")
                    if size is not None:
                        vram = max(vram or 0, size)
                stop.wait(.025)
        monitor = Thread(target=sample)
        monitor.start()
        try:
            output, _ = process.communicate(payload, timeout=timeout)
            messages = [json.loads(line) for line in output.splitlines()] if not process.returncode else []
            if not all(isinstance(m, dict) for m in messages):
                messages = []
            response = messages[-1] if messages else {}
            # The helper reports the actual ggml card after loading the model.
            actual = "unknown"
            for message in messages:
                if "device" in message:
                    card = message["device"]
                    actual = "cpu" if card is None else "nvidia-vulkan" if is_nvidia(card) else "other-gpu"
            response["_actual_device"] = actual
        except (json.JSONDecodeError, UnicodeError):
            response = {"error": "failed"}
        except subprocess.TimeoutExpired:
            process.kill()
            process.communicate()
            response = {"error": "timeout"}
        finally:
            stop.set()
            monitor.join()
    used = os.times()
    response["_cpu_seconds"] = round(used.children_user + used.children_system
                                     - cpu.children_user - cpu.children_system, 3)
    response["_vram_kib"] = vram
    return response, round(monotonic() - start, 3), peak


def nvidia_status(helper, timeout):
    """Require a responsive driver and the card this helper would actually select."""
    try:
        driver = subprocess.run(["nvidia-smi", "--query-gpu=driver_version", "--format=csv,noheader"],
                                timeout=min(timeout, 5), capture_output=True)
    except (OSError, subprocess.TimeoutExpired):
        return "driver-unavailable"
    if driver.returncode or not driver.stdout.strip():
        return "driver-unavailable"
    response, _, _ = infer(helper, b'{"id":1,"job":"about"}\n', min(timeout, 10))
    cards = (response.get("result") or {}).get("gpus", [])
    if not cards or not is_nvidia(cards[0]):
        return "nvidia-not-selected"
    # Use the automatic backend's free-space threshold even in this forced trial.
    if cards[0].get("free", 0) <= 2200 * 1024**2:
        return "insufficient-vram"
    return None


def benchmark(helper, model_id, model_path, pcm, lines, threads, correction, timeout, device="cpu"):
    if len(pcm) % 2 or not 32_000 <= len(pcm) <= 900 * 32_000 or not lines:
        raise ValueError("need 1–900 s mono s16le at 16 kHz, and at least one labelled line")
    report = dict(model=model_id, model_bytes=model_path.stat().st_size, threads=threads,
                  mode="correct" if correction else "generate", requested_device=device,
                  actual_device=None, seconds=None, cpu_seconds=None, peak_rss_kib=None,
                  peak_vram_kib=None, audio_ms=len(pcm) // 32, line_count=len(lines))
    if device == "nvidia":
        status = nvidia_status(helper, timeout) if model_id == "w2v-bert-lyrics" else "cpu-only-model"
        if status:
            return dict(report, status=status)
    request = dict(id=1, job="timing", device="gpu" if device == "nvidia" else "cpu",
                   modelId=model_id, model=str(model_path), threads=threads,
                   samples=len(pcm) // 2, lines=[line["text"] for line in lines])
    if correction:
        request["known"] = [line["known_ms"] for line in lines]
    response, seconds, peak = infer(helper, json.dumps(request).encode() + b"\n" + pcm, timeout,
                                    gpu=device == "nvidia")
    actual = response.get("_actual_device", "unknown")
    report.update(actual_device=actual, seconds=seconds, cpu_seconds=response.get("_cpu_seconds"),
                  peak_rss_kib=peak, peak_vram_kib=response.get("_vram_kib"))
    result = response.get("result")
    if not result:
        # Never include paths, text or arbitrary subprocess messages.
        error = str(response.get("error", "process")).split(":")[0]
        report["status"] = error if error in ("timeout", "model", "no-words", "too-many-words", "no-gpu") else "failed"
    elif (device == "nvidia" and actual != "nvidia-vulkan") or (device == "cpu" and actual not in ("cpu", "unknown")):
        report["status"] = "device-mismatch"
    elif correction and not result["anchored"]:
        report["status"] = "rejected"
    else:
        report.update(status="ok", confidence=round(result["confidence"], 4),
                      **measure(lines, result["lines"], correction))
    return report


def residual_lag(mix, vocals):
    """Sparse correlation within ±16 ms. Diagnostic only: never move the audio or labels."""
    def samples(pcm):
        if sys.byteorder == "little":
            return memoryview(pcm).cast("h")
        values = array("h", pcm)
        values.byteswap()
        return values

    a, b = samples(mix), samples(vocals)
    radius = 256
    # Uniformly spaced sample points can alias a periodic recording. Use a
    # repeatable subset unaffected by the search window at either edge.
    points = Random(0).sample(range(radius, len(a) - radius), 512)
    ref = [a[i] for i in points]
    n, total = len(points), sum(ref)
    variance = n * sum(x * x for x in ref) - total**2
    if not variance:
        return None, None
    best = lag = None
    for offset in range(-radius, radius + 1):
        values = [b[i + offset] for i in points]
        other = sum(values)
        power = n * sum(y * y for y in values) - other**2
        if not power:
            continue
        cross = n * sum(x * y for x, y in zip(ref, values)) - total * other
        score = abs(cross) / math.sqrt(variance * power)
        if best is None or (score, -abs(offset)) > (best, -abs(lag)):
            best, lag = score, offset
    return lag, round(best, 4) if best is not None else None


def inputs(entry, base, paired):
    """Use the same interval for both conditions; never fit delay to the labels."""
    def read(name, extra=0):
        path = base / entry[name]
        if not path.is_file():
            raise ValueError("missing PCM file")
        size = path.stat().st_size
        if size % 2 or not 32_000 <= size <= 900 * 32_000 + 2 * extra:
            raise ValueError("invalid PCM length")
        return path.read_bytes()

    pcm = read("pcm")
    if not paired:
        return [("mixture", pcm, 0, 0)]
    delay = entry.get("vocal_delay_samples", 0)
    if type(delay) is not int or not 0 <= delay <= 16_000:
        raise ValueError("expected a nonnegative calibrated vocal delay of up to 1 s")
    vocals = read("vocals", delay + 1)[2 * delay:]
    size = min(len(pcm), len(vocals))
    if size < 32_000 or abs(len(pcm) - len(vocals)) > 2:
        raise ValueError("unaligned pair")
    return [("mixture", pcm[:size], 0, (len(pcm) - size) // 2),
            ("vocals", vocals[:size], delay, (len(vocals) - size) // 2)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("helper", type=Path)
    parser.add_argument("manifest", help="local JSON array of {pcm,lines}; '-' for stdin")
    parser.add_argument("--model", action="append", required=True, metavar="MODEL_ID=PATH")
    parser.add_argument("--threads", type=int, choices=range(1, 5), default=1)
    parser.add_argument("--timeout", type=int, default=300)
    parser.add_argument("--paired", action="store_true", help="compare pcm and vocals with the same labels")
    parser.add_argument("--device", choices=("cpu", "nvidia"), action="append",
                        help="repeat to compare serially; default CPU only")
    args = parser.parse_args()
    if args.timeout < 1:
        parser.error("timeout must be positive")
    models = {}
    for pair in args.model:
        name, sep, path = pair.partition("=")
        if name not in {"hubert-ja", "mms-300m", "w2v-bert-lyrics", "wav2vec2-en-960h",
                        "wav2vec2-ja-xlsr"} or not sep or not Path(path).is_file():
            parser.error("expected timing model id and an existing local file")
        models[name] = Path(path)
    source = Path(args.manifest)
    try:
        entries = json.loads(source.read_text()) if args.manifest != "-" else json.load(sys.stdin)
        for index, entry in enumerate(entries, 1):
            lines = entry["lines"]
            waveforms = inputs(entry, source.parent, args.paired)
            if args.paired:
                identical = waveforms[0][1] == waveforms[1][1]
                lag, corr = residual_lag(waveforms[0][1], waveforms[1][1])
            for correction in (False, True):
                if correction and not all("known_ms" in line for line in lines):
                    continue
                for model_id, path in models.items():
                    for device in args.device or ["cpu"]:
                        for label, pcm, delay, tail in waveforms:
                            trial = benchmark(args.helper.resolve(), model_id, path, pcm, lines,
                                              args.threads, correction, args.timeout, device)
                            if args.paired:
                                trial.update(input=label, lead_trim_samples=delay, tail_trim_samples=tail,
                                             samples=len(pcm) // 2, residual_lag_samples=lag,
                                             residual_abs_corr=corr, identical_pcm=identical)
                            print(json.dumps({"case": index, **trial}, allow_nan=False), flush=True)
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        parser.error("invalid local input, unavailable helper, or malformed response")


if __name__ == "__main__":
    main()
