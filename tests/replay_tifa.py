#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Score a test-only replay of frozen music-model alignments. Local fixtures only."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from benchmark_boundaries import boundaries, paired, summaries


def replay(helper, archive, manifest, baseline_dir):
    cases = json.loads(manifest.read_bytes())
    for index, case in enumerate(cases):
        # Cases and coarse files are local, authorized benchmark material.
        pcm_file = (manifest.parent / case["pcm"]).resolve(strict=True)
        if not pcm_file.is_relative_to(manifest.parent) or pcm_file.stat().st_size > 900 * 32000:
            raise ValueError("expected local, bounded PCM")
        pcm = pcm_file.read_bytes()
        source = baseline_dir / (pcm_file.stem + "-generate-w2v-bert-lyrics.json")
        coarse = json.loads(source.read_bytes())
        if (coarse["status"] != "ok" or coarse["pcm_sha"] != hashlib.sha256(pcm).hexdigest()
                or coarse["model"] != "w2v-bert-lyrics" or coarse["mode"] != "generate"):
            raise ValueError("unpaired input")
        # Only song text, PCM, cache-free first-pass predictions and the
        # archive are visible to the test helper. Never feed it the answer.
        lines = case["lines"]
        header = dict(lines=[line["text"] for line in lines], samples=len(pcm) // 2,
                      coarse=coarse["predicted"], confidence=coarse["confidence"],
                      refiner=str(archive))
        request = json.dumps(header).encode() + b"\n" + pcm
        start = time.monotonic()
        result = subprocess.run([helper, "--ignored", "--exact", "tifa::tests::replay", "--nocapture",
                                 "--test-threads=1", "--quiet"],
                                input=request, capture_output=True, timeout=250, check=True)
        elapsed = time.monotonic() - start
        (actual,) = [json.loads(row[7:]) for row in result.stdout.splitlines() if row.startswith(b"REPLAY:")]
        info = actual["tifa"]
        if info.get("state") == "fallback":
            raise ValueError("worker unavailable")
        baseline = boundaries(lines, coarse["predicted"])
        report = dict(index=index, windows=info["windows"], accepted=info["accepted"],
                      rows=len(lines), baseline=summaries(baseline),
                      refinement_seconds=round(elapsed, 3), duration_seconds=len(pcm) / 32000)
        if info["accepted"]:
            report["paired"] = paired(baseline, boundaries(lines, actual["lines"]))
        else:
            if actual["lines"] != coarse["predicted"]:
                # The replay uses Rust f32 values, not the source JSON's
                # Python double representation. Compare timing, not floats.
                assert baseline == boundaries(lines, actual["lines"])
            report["abstention"] = info.get("state", "no-supported-boundaries")
        print(json.dumps(report), flush=True)


if __name__ == "__main__":
    replay(*(Path(arg).resolve(strict=True) for arg in sys.argv[1:]))
