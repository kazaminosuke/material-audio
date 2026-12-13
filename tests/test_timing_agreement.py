# SPDX-License-Identifier: GPL-3.0-or-later

import json
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import benchmark_timing_agreement as pair


class AgreementTest(unittest.TestCase):
    def test_exact_threshold_and_missing_voice(self):
        left = [dict(start=400, heard=True)] * 5
        right = [dict(start=at, heard=True) for at in [550, 551, 249, 399]]
        right.append(dict(start=400, heard=False))
        self.assertEqual(list(pair.consensus(left, right, None)),
                         [(True, 475), (False, None), (False, None), (True, 400), (False, None)])
        refs = [dict(start_ms=470, known_ms=500)] * 5
        free = pair.evaluate(refs, left, right, False)
        self.assertEqual(free["output"]["matched"], 2)
        self.assertEqual(free["output"]["total"], 5)
        self.assertEqual(free["accepted_only"]["partner"]["matched"], 2)
        corrected = pair.evaluate(refs, left, right, True)
        self.assertEqual(corrected["retained"], 3)
        self.assertEqual(corrected["output"]["matched"], 5)
        self.assertEqual(corrected["output"]["median_ms"], 30)

    def test_unpaired_refusals_are_not_measured_as_perfect(self):
        with self.assertRaises(ValueError):
            list(pair.consensus([], [{}], None))
        with self.assertRaises(ValueError):
            list(pair.consensus([], [], [1]))
        models = {pair.MUSIC: Path(__file__), "hubert-ja": Path(__file__)}
        outcomes = [({"error": "model"}, 1, None), ({"result": {"anchored": False}}, 2, None)]
        with patch.object(pair, "infer", side_effect=outcomes) as call:
            run = pair.trial("helper", models, bytes(32_000),
                             [dict(text="test", start_ms=42, known_ms=511)], 1, True, 5)
        self.assertEqual(run["pair"], {"status": "incomplete", "seconds": 3, "accepted": 0})
        self.assertEqual(run["models"]["hubert-ja"]["status"], "rejected")
        for args, _ in call.call_args_list:
            req = json.loads(args[1].split(b"\n")[0])
            self.assertEqual(req["known"], [511])
            self.assertNotIn("start_ms", req)
        self.assertNotIn("test", json.dumps(run))


if __name__ == "__main__":
    unittest.main()
