#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Opt-in smoke test inside a private, offline fixture environment.

Arguments: absolute helper, w2v data, TIFA export zip, labelled manifest.
Uses only the first line of the first synthetic Japanese example, never
writes the input lyrics, models, recordings or paths into its report.
"""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def main(helper, anchor, model, manifest):
    fixture = json.loads(manifest.read_text())[0]
    ref = fixture["lines"][0]
    start, end = max(0, ref["start_ms"] - 600), ref["end_ms"] + 350
    with (manifest.parent / fixture["pcm"]).open("rb") as f:
        f.seek(start * 32)
        pcm = f.read((end - start) * 32)
    assert 32000 <= len(pcm) <= 960000

    def run(program, refiner):
        request = dict(id=19, job="timing", model=str(anchor), device="cpu",
                       lines=[ref["text"]], threads=2, samples=len(pcm) // 2)
        if refiner:
            request.update(modelId="tifa-ja-st", refiner=str(refiner), details=True)
        result = subprocess.run([program], input=json.dumps(request).encode() + b"\n" + pcm,
                                capture_output=True, timeout=80, check=True)
        replies = [json.loads(line) for line in result.stdout.splitlines()]
        assert replies[-1]["id"] == 19
        return replies[-1]["result"]

    baseline = run(helper, None)
    actual = run(helper, model)
    assert actual["tifa"]["accepted"] == 1 and actual["tifa"]["windows"] == 1, actual.get("tifa")
    phone_times = actual["tifa"]["lines"][0]["spans"]
    assert phone_times[0][0] == actual["lines"][0]["start"]
    assert phone_times[-1][-1] == actual["lines"][0]["end"]
    print("Native TIFA, Japanese primary reading:", len(phone_times), "phones;"
          " line onset/offset absolute error (ms):",
          abs(start + phone_times[0][0] - ref["start_ms"]),
          abs(start + phone_times[-1][1] - ref["end_ms"]), flush=True)

    def fallback(program, archive):
        outcome = run(program, archive)
        assert outcome.pop("tifa")["state"] == "fallback"
        assert outcome == baseline

    with tempfile.TemporaryDirectory() as folder:
        folder = Path(folder)
        temp = folder / "swiftify-ai"
        worker = folder / "swiftify-tifa"
        shutil.copy2(helper, temp)
        fallback(temp, model)
        print("Missing worker => original music alignment", flush=True)
        # Synthetic worker exits before receiving a complete request.
        shutil.copy2("/usr/bin/false", worker)
        fallback(temp, model)
        print("Worker EOF => original music alignment", flush=True)
        damaged = folder / "bad.zip"
        with damaged.open("xb") as f:
            f.truncate(model.stat().st_size)
        fallback(helper, damaged)
        print("Damaged model of the correct size => original music alignment", flush=True)


if __name__ == "__main__":
    main(*(Path(arg).resolve(strict=True) for arg in sys.argv[1:]))
