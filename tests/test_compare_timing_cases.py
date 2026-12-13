# SPDX-License-Identifier: GPL-3.0-or-later
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from benchmark_lyrics import errors
from compare_timing_cases import JAPANESE, MUSIC, reports


def trial(model, values, **extra):
    return dict(case=1, model=model, mode="generate", status="ok", audio_ms=9000,
                line_count=len(values), threads=1, unheard=0, line=errors(values, len(values))) | extra


class TimingCases(unittest.TestCase):
    def setUp(self):
        self.music = trial(MUSIC, [85, 100, 104, 200], confidence=.99)
        self.japanese = trial(JAPANESE, [-40, 60, 62, 90], confidence=.11)

    def test_independent_only_and_anonymous(self):
        pair = [self.music | {"text": "private"}, self.japanese]
        self.assertEqual(list(reports(pair, set()))[0]["abstain"], "unverified-labels")
        self.assertEqual(list(reports(pair, {1})), [
            dict(case=1, mode="generate", lower_line_error=JAPANESE, median_gain_ms=41)])

    def test_no_confidence_ranking_or_restricted_model(self):
        pair = [self.japanese, self.music, trial("mms-300m", [0] * 4)]
        self.assertEqual(list(reports(pair, {1}))[0]["lower_line_error"], JAPANESE)
        pair = [self.japanese | {"model": MUSIC}, self.music | {"model": JAPANESE}]
        self.assertEqual(list(reports(pair, {1}))[0]["lower_line_error"], MUSIC)

    def test_failed_or_incomparable_pairs_abstain(self):
        for other in [dict(status="failed"), dict(status="rejected"), dict(threads=2),
                      dict(audio_ms=8000), dict(model=MUSIC), dict(unheard=1)]:
            self.assertIn("abstain", list(reports([self.music, self.japanese | other], {1}))[0])
        for pair in [[self.music], [self.music, self.music, self.japanese]]:
            self.assertIn("abstain", list(reports(pair, {1}))[0])

    def test_subframe_ties_and_worse_tail_abstain(self):
        for values in [[10, 20, 55, 300], [70, 83, 85, 90], [85, 100, 104, 200]]:
            pair = [self.music, trial(JAPANESE, values)]
            self.assertIn("abstain", list(reports(pair, {1}))[0])

    def test_correction_must_also_improve_on_input_without_harming_lines(self):
        for time, worse, better in [(30, 0, False), (200, 1, False), (200, 0, True)]:
            opts = dict(mode="correct", before=errors([time] * 4, 4), harmed_over_100_ms=worse)
            rows = [self.music, self.music | opts, self.japanese | opts]
            correction, single = reports(rows, {1})
            self.assertEqual("lower_line_error" in correction, better)
            self.assertIn("abstain", single)

    def test_unmatched_or_nonfinite_measurements_are_invalid(self):
        for change in [dict(matched=3), dict(median_ms=float("nan"))]:
            with self.assertRaises(ValueError):
                list(reports([self.music, self.japanese | {"line": self.japanese["line"] | change}], {1}))


if __name__ == "__main__":
    unittest.main()
