# SPDX-License-Identifier: GPL-3.0-or-later
"""Small offline checks; no downloaded model needed."""

import itertools
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

import align
import evaluate


def emissions(indices):
    z = np.full((len(indices), 41), -15.0, dtype=np.float32)
    for i, index in enumerate(indices):
        z[i, index or 40] = 15
    return z


class AlignmentTest(unittest.TestCase):
    def test_padded_repeated_vowel(self):
        logits = emissions([0, 1, 1, 39, 1, 0, 0])
        self.assertEqual(align.align(logits, [["a"], ["a"]]), [[(20, 60)], [(60, 100)]])

    def test_unvoiced_gap_between_morae(self):
        seq = emissions([5, 1, 0, 0, 11, 17])
        self.assertEqual(align.align(seq, [["k", "a"], ["s", "u"]]),
                         [[(0, 20), (20, 40)], [(80, 100), (100, 120)]])

    def test_disallow_gap_within_mora(self):
        seq = emissions([5, 0, 0, 1])
        (k, a), = align.align(seq, [["k", "a"]])
        self.assertEqual(k[1], a[0])

    def test_viterbi_matches_exhaustive(self):
        # Tiny exact search, unrelated to the DP recurrence; no tie fixtures.
        rng = np.random.default_rng(1045)
        for _ in range(20):
            x = rng.normal(size=(8, 41))
            silence = -np.logaddexp(0, -(x[:, -1]+1))
            normalizer = np.logaddexp.reduce(x[:, 1:-1], axis=1) + np.logaddexp(0, x[:, -1]+1)
            scores = x - normalizer[:, None]
            options = {}
            for a, b, c, d, e in itertools.combinations_with_replacement(range(9), 5):
                if a < b < c and d < e:
                    options[a, b, c, d, e] = (silence[:a].sum() + scores[a:b, 5].sum()
                        + scores[b:c, 1].sum() + silence[c:d].sum() + scores[d:e, 10].sum()
                        + silence[e:].sum())
            a, b, c, d, e = (20 * i for i in max(options, key=options.get))
            self.assertEqual(align.align(x, [["k", "a"], ["i"]]),
                             [[(a, b), (b, c)], [(d, e)]])

    def test_refuse_bad_paths(self):
        bad = ([], [[]], [["?"]], [["#"]], [["@"]], [["a"], ["a"]])
        for groups in bad:
            with self.assertRaises(ValueError):
                align.align(emissions([1, 1]), groups)
        with patch.object(align, "MAX_CELLS", 1), self.assertRaises(ValueError):
            align.align(emissions([1, 1]), [["a"]])
        with self.assertRaises(ValueError):
            align.align(np.full((3, 41), np.nan), [["a"]])

    def test_reading(self):
        self.assertEqual(evaluate.reading("あ きゅー"), [[0, 1, ["a"]], [2, 3, ["ky", "u"]]])
        self.assertEqual(evaluate.reading("は", ["w", "a"]), [[0, 1, ["w", "a"]]])
        for text in ("blue", "歌", "あ ー", "ー", "あゃ", " "):
            with self.assertRaises(ValueError):
                evaluate.reading(text)
        with self.assertRaises(ValueError):
            evaluate.reading("あ", ["a", "i"])

    def test_end_clamp(self):
        output = evaluate.predict(lambda audio: emissions([1, 1]), bytes(960), ["あ"], [None])
        self.assertEqual(output[0]["end"], 30)

    def test_phase_continuation(self):
        first, later = align.phases(True), align.phases(False)
        self.assertEqual(first.shape, (1, 1500, 1024))
        np.testing.assert_array_equal(first[:, 250:], later[:, 250:])
        np.testing.assert_array_equal(later[:, :250], later[:, 1250:])
        self.assertFalse(np.array_equal(first[:, :250], later[:, :250]))

    def test_silence_features(self):
        signal = np.zeros(16000, dtype=np.float32)
        spectral = align.log_mel(signal)
        self.assertEqual(spectral.shape, (80, 100))
        np.testing.assert_allclose(spectral, -1.5, atol=1e-5)
        with self.assertRaises(ValueError):
            align.log_mel(signal[:10])

    def test_reject_incorrect_hash_before_parsing(self):
        import convert
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "model.pt"
            target = Path(root) / "out"
            path.write_bytes(b"not a checkpoint")
            with patch.object(convert, "SIZE", path.stat().st_size), self.assertRaises(ValueError):
                convert.convert(path, target)
            self.assertFalse(target.exists())


if __name__ == "__main__":
    unittest.main()
