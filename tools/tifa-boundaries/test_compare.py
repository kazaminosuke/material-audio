# SPDX-License-Identifier: GPL-3.0-or-later
"""Run from this folder with python3 -B -m unittest test_compare.py."""
import unittest
from pathlib import Path
from unittest.mock import patch

import compare
import pjs


class PhoneSpans(unittest.TestCase):
    def setUp(self):
        self.ja = {"きゃ": "ja/ky ja/a", "く": "ja/k ja/u", "ね": "ja/n ja/e"}
        self.en = {"test": "t eh s t"}

    def test_mixed_text_and_joined_mora(self):
        phones, groups = compare.prepare(["きゃー く", "Test!"], self.ja, self.en)
        self.assertEqual(phones, ["ja/ky", "ja/a", "ja/k", "ja/u", "en/t", "en/eh", "en/s", "en/t"])
        lines = compare.project([[10 * i, 10 * i + 10] for i in range(8)], groups)
        self.assertEqual(lines[0]["morae"],
                         [dict(at=0, length=3, start=0, end=20), dict(at=4, length=1, start=20, end=40)])
        self.assertEqual(lines[1]["words"], [dict(at=0, length=4, start=40, end=80)])
        self.assertEqual(lines[1]["morae"], [])
        self.assertEqual(lines[0]["end"], 40)

    def test_out_of_scope_text_fails_closed(self):
        for text in ["で", "漢字", "a", "", "ー", "ね♬", "ね" * 257]:
            with self.subTest(text=text), self.assertRaises(ValueError):
                compare.prepare([text], self.ja, self.en)

    def test_bad_duration_never_launches(self):
        with patch("compare.subprocess.run") as run:
            for size in (3198, 3333, 960002):
                with self.assertRaises(ValueError):
                    compare.infer(Path("."), Path("probe"), bytes(size), [{"text": "ね"}], (self.ja, self.en))
            run.assert_not_called()

    def test_fixed_phones_without_times_in_request(self):
        from types import SimpleNamespace
        result = SimpleNamespace(stdout=b'{"peak_kib":20,"spans":[[20,90]]}')
        with patch("compare.subprocess.run", return_value=result) as run:
            spans, _, rss = pjs.infer(["probe"], bytes(9600), ["ja/a"])
        self.assertEqual((spans, rss), ([[20, 90]], 20))
        self.assertEqual(run.call_args.kwargs["input"].split(b"\n")[0],
                         b'{"samples": 4800, "phones": ["ja/a"]}')

    def test_ordered_percentiles_and_inclusive_thresholds(self):
        report = pjs.describe([0, -100, 250, -500, 1000])
        self.assertEqual(report["median"], 250)
        self.assertEqual(report["p90"], 1000)
        self.assertEqual(report["ge_100_ms"], 4)
        self.assertEqual(report["ge_1000_ms"], 1)

    def test_unknown_english_word_never_deleted(self):
        with self.assertRaisesRegex(ValueError, "unknown-english-word"):
            compare.prepare(["ね unknown く"], self.ja, self.en)


if __name__ == "__main__":
    unittest.main()
