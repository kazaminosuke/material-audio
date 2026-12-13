# SPDX-License-Identifier: GPL-3.0-or-later
import json
import subprocess
import unittest
from unittest.mock import patch

import evaluate


class AdapterTest(unittest.TestCase):
    def test_per_line_ranges_on_a_long_song(self):
        dictionaries = ({"あ": "ja/a", "か": "ja/k ja/a"}, {"blue": "b l uw"})
        texts = ["あか"] * 180 + ["blue かー"]
        phones, groups = evaluate.prepare(texts, dictionaries)
        self.assertEqual(545, len(phones))
        self.assertEqual(["en/b", "en/l", "en/uw", "ja/k", "ja/a"], phones[-5:])
        spans = [[10 * i, 10 * i + 10] for i in range(len(phones))]
        lines = evaluate.lexicon.project(spans, groups)
        self.assertEqual((5400, 5450), (lines[-1]["start"], lines[-1]["end"]))
        self.assertEqual([dict(at=5, length=2, start=5430, end=5450)], lines[-1]["morae"])

    def test_invalid_text_and_caps(self):
        for lines in ([], ["漢字"], ["あ", "unknown"], ["あ"] * 2049):
            with self.assertRaises(ValueError):
                evaluate.prepare(lines, ({"あ": "ja/a"}, {}))
        for raw in (b"", bytes(3198), bytes(3201), bytes(9600002)):
            with self.assertRaisesRegex(ValueError, "duration"):
                evaluate.infer([], raw, ["ja/a"])

    @patch("evaluate.subprocess.run")
    def test_output_validation(self, run):
        for bad in ([], [[0, 10], [8, 20]], [[0, 10], [10, 101]], [[0, 0], [0, 1]]):
            run.side_effect = [subprocess.CompletedProcess([], 0, bytes(8820)),
                               subprocess.CompletedProcess([], 0, json.dumps({"spans": bad}))]
            with self.assertRaisesRegex(ValueError, "invalid-output"):
                evaluate.infer([], bytes(3200), ["ja/a", "ja/i"])


if __name__ == "__main__":
    unittest.main()
