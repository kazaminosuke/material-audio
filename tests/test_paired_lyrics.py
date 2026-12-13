# SPDX-License-Identifier: GPL-3.0-or-later

import json
import os
from pathlib import Path
from random import Random
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import benchmark_lyrics as bench


class PairedTiming(unittest.TestCase):
    def test_calibrated_delay_keeps_first_sample_and_only_rounds_the_tail(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            mix = Random(0).randbytes(32000)
            (base / "a").write_bytes(mix)
            (base / "b").write_bytes(bytes(20) + mix + bytes(2))
            entry = {"pcm": "a", "vocals": "b", "vocal_delay_samples": 10}
            rows = bench.inputs(entry, base, True)
            self.assertEqual(rows, [("mixture", mix, 0, 0), ("vocals", mix, 10, 1)])
            for delay in (0, -1, 16001, True, 0.1):
                with self.assertRaises(ValueError):
                    bench.inputs(dict(entry, vocal_delay_samples=delay), base, True)
            (base / "b").write_bytes(mix + bytes(1))
            with self.assertRaises(ValueError):
                bench.inputs(entry, base, True)

    def test_waveform_lag_detects_both_signs_without_lyrics(self):
        pcm = Random(9).randbytes(32000)
        delayed = bytes(76) + pcm[:-76]
        self.assertEqual(bench.residual_lag(pcm, delayed), (38, 1.0))
        self.assertEqual(bench.residual_lag(delayed, pcm), (-38, 1.0))
        self.assertEqual(bench.residual_lag(pcm, pcm), (0, 1.0))
        self.assertEqual(bench.residual_lag(pcm, bytes(32000)), (None, None))

    def test_vram_deduplicates_same_client_and_does_not_invent_totals(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            self.assertIsNone(bench.nvidia_vram(folder))
            metadata = "drm-driver: nvidia-drm\ndrm-client-id: 7\ndrm-resident-vram: 8 MiB\n"
            for fd in ("5", "6"):
                (folder / fd).write_text(metadata)
            self.assertEqual(bench.nvidia_vram(folder), 8192)
            (folder / "6").write_text(metadata.replace("id: 7", "id: 8"))
            self.assertIsNone(bench.nvidia_vram(folder))

    def test_preflight_refuses_a_failed_driver_and_wrong_or_full_device(self):
        with patch.object(bench.subprocess, "run", side_effect=FileNotFoundError), patch.object(bench, "infer") as mock:
            self.assertEqual(bench.nvidia_status("fake", 1), "driver-unavailable")
            mock.assert_not_called()
        card = dict(name="NVIDIA", integrated=False, free=4096 << 20)
        for gpu, status in [(dict(card, integrated=True), "nvidia-not-selected"),
                            (dict(card, name="other"), "nvidia-not-selected"),
                            (dict(card, free=1200 << 20), "insufficient-vram"), (card, None)]:
            with patch.object(bench.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, b"1")), \
                 patch.object(bench, "infer", return_value=({"result": {"gpus": [gpu]}}, 0, None)):
                self.assertEqual(bench.nvidia_status("fake", 1), status)

    @unittest.skipUnless(os.name == "posix", "POSIX test helper")
    def test_offline_paired_cli_records_actual_backend_without_exposing_paths(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            worker = base / "private-helper"
            worker.write_text("""#!/usr/bin/env python3
import json, sys
request = json.loads(sys.stdin.buffer.readline())
assert request["device"] == "cpu" and request["lines"] == ["private-line"]
assert "known" not in request and "start_ms" not in request
assert request["samples"] == 16000 and len(sys.stdin.buffer.read()) == 32000
print(json.dumps({"id": 1, "device": None, "progress": 0.1}))
print(json.dumps({"id": 1, "progress": 0.5}))
print(json.dumps({"id": 1, "result": {"confidence": .9, "lines": [
    {"heard": True, "start": 110, "confidence": .9, "words": []}]}}))
""")
            worker.chmod(0o700)
            (base / "private-mixture").write_bytes(Random(10).randbytes(32000))
            (base / "private-vocals").write_bytes(Random(11).randbytes(32002))
            manifest = [{"pcm": "private-mixture", "vocals": "private-vocals",
                         "lines": [{"text": "private-line", "start_ms": 100}]}]
            path = base / "private.json"
            path.write_text(json.dumps(manifest))
            args = [sys.executable, "-B", bench.__file__, worker, path, "--paired",
                    "--model", f"hubert-ja={worker}", "--device", "cpu", "--device", "nvidia"]
            proc = subprocess.run(args, capture_output=True, text=True, timeout=5, check=True)
            rows = list(map(json.loads, proc.stdout.splitlines()))
            self.assertNotIn("private", proc.stdout + proc.stderr)
            self.assertNotIn(directory, proc.stdout + proc.stderr)
            self.assertEqual([r["input"] for r in rows], ["mixture", "vocals"] * 2)
            self.assertEqual([r["status"] for r in rows], ["ok"] * 2 + ["cpu-only-model"] * 2)
            self.assertEqual([r["tail_trim_samples"] for r in rows], [0, 1, 0, 1])
            self.assertTrue(all(not r["identical_pcm"] for r in rows))
            for row in rows[:2]:
                self.assertEqual(row["actual_device"], "cpu")
                self.assertEqual(row["line"]["mean_ms"], 10)
                self.assertIsNone(row["peak_vram_kib"])
                self.assertGreaterEqual(row["cpu_seconds"], 0)
            manifest[0]["pcm"] = "private-missing"
            path.write_text(json.dumps(manifest))
            proc = subprocess.run(args, capture_output=True, text=True, timeout=5)
            self.assertNotEqual(proc.returncode, 0)
            self.assertNotIn("private", proc.stdout + proc.stderr)
            self.assertNotIn(directory, proc.stdout + proc.stderr)

    def test_never_count_cpu_as_nvidia(self):
        def trial(model):
            return bench.benchmark("mock", model, Path(__file__), bytes(32000),
                                   [dict(text="private", start_ms=100)], 1, False, 10, "nvidia")

        with patch.object(bench, "infer") as mock:
            for model in ("mms-300m", "hubert-ja"):
                self.assertEqual(trial(model)["status"], "cpu-only-model")
            mock.assert_not_called()
        for actual in ("cpu", "other-gpu", "unknown", "nvidia-vulkan"):
            result = {"confidence": .8, "lines": [{"start": 120, "heard": True, "confidence": .8, "words": []}]}
            answer = {"_actual_device": actual, "result": result}
            with patch.object(bench, "nvidia_status", return_value=None), \
                 patch.object(bench, "infer", return_value=(answer, .3, 42)) as mock:
                report = trial("w2v-bert-lyrics")
                payload = json.loads(mock.call_args.args[1].split(b"\n", 1)[0])
                self.assertEqual(payload["device"], "gpu")
                self.assertNotIn("start_ms", payload)
                self.assertNotIn("private", json.dumps(report))
                self.assertEqual(report["status"], "ok" if actual == "nvidia-vulkan" else "device-mismatch")
                self.assertEqual("line" in report, actual == "nvidia-vulkan")


if __name__ == "__main__":
    unittest.main()
