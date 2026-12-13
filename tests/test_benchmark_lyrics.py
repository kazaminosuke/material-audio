# SPDX-License-Identifier: GPL-3.0-or-later

import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import benchmark_lyrics as bench


class TimingBenchmark(unittest.TestCase):
    def test_absolute_bias_coverage_and_mismatched_words(self):
        reference = [dict(text="🎵 きみ", start_ms=350, known_ms=400,
                          words=[dict(at=3, start_ms=350), dict(at=4, start_ms=500)])]
        predicted = [dict(heard=True, confidence=.95, start=1351,
                          words=[dict(at=2, start=400), dict(at=4, start=501)])]
        result = bench.measure(reference, predicted, True)
        self.assertEqual(result["line"]["median_ms"], 1001)
        self.assertEqual(result["confidence_ge_085"]["over_1000_ms"], 1)
        self.assertEqual(result["harmed_over_100_ms"], 1)
        self.assertEqual(result["word"]["total"], 2)
        self.assertEqual(result["word"]["matched"], 1)
        self.assertEqual(result["word"]["max_ms"], 1)

    def test_failed_and_refused_predictions_are_not_zero_errors(self):
        for response, status in [({"result": {"anchored": False}}, "rejected"),
                                 ({"error": "model: /private/path"}, "model")]:
            with patch.object(bench, "infer", return_value=(response, 1.0, None)):
                result = bench.benchmark("helper", "hubert-ja", Path(__file__), bytes(32_000),
                                         [dict(text="a", known_ms=90)], 1, True, 10)
                self.assertEqual(result["status"], status)
                self.assertNotIn("line", result)
                self.assertNotIn("private", str(result))

    @unittest.skipUnless(os.name == "posix", "POSIX test helper")
    def test_cold_worker_receives_pcm_and_never_sees_truth(self):
        with tempfile.TemporaryDirectory() as temp:
            helper = Path(temp) / "worker"
            helper.write_text("""#!/usr/bin/env python3
import json, sys
req = json.loads(sys.stdin.buffer.readline())
assert req["device"] == "cpu" and req["modelId"] == "hubert-ja" and req["threads"] == 1
assert req["lines"] == ["sample"] and req["known"] == [800] and "start_ms" not in req
assert req["samples"] == 16_000 and sys.stdin.buffer.read() == bytes(32_000)
print(json.dumps({"progress": 0.5}))
print(json.dumps({"result": {"confidence": .8, "anchored": True, "lines": [
   {"heard": True, "start": 404, "confidence": .92, "words": []}
]}}))
""")
            helper.chmod(0o700)
            result = bench.benchmark(helper, "hubert-ja", helper, bytes(32_000),
                                     [dict(text="sample", start_ms=400, known_ms=800)], 1, True, 10)
            self.assertEqual(result["status"], "ok")
            self.assertEqual(result["line"]["max_ms"], 4)
            self.assertEqual(result["before"]["max_ms"], 400)
            self.assertEqual(result["helped_over_100_ms"], 1)
            self.assertNotIn("sample", json.dumps(result))
            self.assertNotIn(temp, json.dumps(result))

    def test_unheard_is_not_low_confidence_and_missing_is_not_perfect(self):
        result = bench.measure([dict(start_ms=400, words=[dict(at=0, start_ms=400)])],
                               [dict(heard=False, confidence=0, start=410, words=[])], False)
        self.assertEqual(result["unheard"], 1)
        self.assertEqual(result["confidence_lt_085"]["total"], 0)
        self.assertEqual(result["word"], {"matched": 0, "total": 1})
        self.assertNotIn("before", result)
        with self.assertRaises(ValueError):
            bench.measure([{}], [], False)


if __name__ == "__main__":
    unittest.main()
