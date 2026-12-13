# SPDX-License-Identifier: GPL-3.0-or-later
"""Label-blind partition, reading and coverage invariants. No model needed."""
from array import array
import copy
import io
import struct
import unittest

import long_song as ls
import benchmark_song as bench
from pathlib import Path
from unittest.mock import patch
from types import SimpleNamespace


def reading(count):
    return dict(phones=["ja/a"] * count, words=[dict(at=0, length=1, first=0, after=count)])


def anchor(start, end, confidence=.9):
    return dict(start=start, end=end, confidence=confidence, heard=True, words=[])


class LongSong(unittest.TestCase):
    def test_repeated_long_sections_split_with_bounded_overlap(self):
        rows = [reading(48)] * 56
        duration = 140000
        blocks = list(ls.windows(rows, ls.ranges(rows, duration), duration, set(range(56))))
        self.assertGreater(len(blocks), 5)
        self.assertEqual({i for span, _, _ in blocks for i in span}, set(range(56)))
        for span, a, b in blocks:
            self.assertLessEqual(b - a, 30000)
            self.assertLessEqual(48 * len(span), 512)
        self.assertTrue(any(a[0][-1] == b[0][0] for a, b in zip(blocks, blocks[1:])))

    def test_infeasible_context_does_not_discard_valid_target(self):
        blocks = ls.windows([reading(450), reading(40)], [(0, 300), (310, 900)], 1040, {1})
        self.assertEqual([list(segment) for segment, _, _ in blocks], [[1]])

    def test_phone_budget_alone_can_split(self):
        rows = [reading(220)] * 4
        blocks = list(ls.windows(rows, ls.ranges(rows, 16000), 16000, set(range(4))))
        self.assertEqual(len(blocks), 2)
        self.assertTrue(all(len(span) == 2 for span, _, _ in blocks))

    def test_unsupported_line_in_mixed_track_never_substituted(self):
        rows = [reading(3), dict(phones=["en/a"]), reading(5)]
        with self.assertRaises(ValueError):
            ls.ranges(rows, 3600)
        coarse = [anchor(i, i + 1000) for i in range(0, 3600, 1200)]
        self.assertEqual([list(ids) for ids, _, _ in ls.windows(
            rows, ls.ranges(rows, 3600, coarse), 3600, {0, 1, 2})], [[0], [2]])

    def test_instrumental_or_pause_kept_out_of_window(self):
        anchors = [(1400, 4200), (60000, 63000)]
        [(a, _, end), (b, start, _)] = ls.windows([reading(20)] * 2, anchors, 80000, {0, 1})
        self.assertLess(end, 10000)
        self.assertGreater(start, 50000)
        self.assertEqual([*a, *b], [0, 1])

    def test_uninformative_activity_does_not_create_synchronization(self):
        rows = [reading(2)] * 2
        self.assertEqual(ls.acoustic_ranges(rows, bytes(32000)), ls.ranges(rows, 1000))

    def test_silent_intro_and_outro(self):
        active = array('h', [1000, -1000] * 16000).tobytes()
        pcm = bytes(32000) + active + bytes(32000)
        [(a, b)] = ls.acoustic_ranges([reading(1)], pcm)
        self.assertTrue(900 <= a <= 1100)
        self.assertTrue(2900 <= b <= 3100)

    def test_reading_length_change_updates_offsets_not_reference(self):
        row = dict(phones=["ja/a", "ja/u"], alternatives=[dict(word=0, phones=["ja/k", "ja/a"])],
                   words=[dict(at=0, length=1, first=0, after=1), dict(at=2, length=1, first=1, after=2)])
        row["morae"] = copy.deepcopy(row["words"])
        original = copy.deepcopy(row)
        new = ls.variant(row)
        self.assertEqual(row, original)
        self.assertEqual(new["words"][1]["first"], 2)
        self.assertEqual(new["morae"], [dict(at=2, length=1, first=2, after=3)])

    def test_selective_cost_only_for_requested_lines(self):
        rows = [reading(2)] * 4
        coarse = [anchor(i, i + 1000) for i in range(0, 4000, 1000)]
        coarse[1]["confidence"] = .66
        def model(pcm, phones):
            return [(i * 200, i * 200 + 90, .8) for i in range(len(phones))]
        pred, calls, selected = ls.align(bytes(128000), rows, model, coarse=coarse, selective=True)
        self.assertEqual([bool(x) for x in pred], [False, True, False, False])
        self.assertEqual((len(calls), selected), (1, 1))

    def test_acoustic_decision_does_not_use_annotation(self):
        row = dict(reading(1), alternatives=[dict(word=0, phones=["ja/i"])])
        def model(pcm, phones):
            return [(0, 200, .82 if phones[0] == "ja/i" else .7)]
        pred, calls, _ = ls.align(bytes(32000), [row], model, alternate=True)
        self.assertEqual(len(calls), 2)
        self.assertTrue(pred[0]["alternative"])
        self.assertEqual(pred[0]["phones"][0]["phone"], "ja/i")

    def test_impossible_and_empty_do_not_launch(self):
        for seed in [dict(phones=[]), reading(513)]:
            with self.assertRaisesRegex(ValueError, "every reading"):
                ls.align(bytes(32000), [seed], self.fail)
        pred, calls, _ = ls.align(bytes(32000), [reading(400)], self.fail)
        self.assertEqual((pred, calls), ([None], []))

    def test_rejected_crossing_cannot_evict_a_nonconflicting_neighbour(self):
        first = dict(start=0, end=300, score=.9)
        second = dict(start=300, end=500, score=.1)
        third = dict(start=200, end=400, score=.5)
        rows = [first, second, third]
        ls.resolve_crossings(rows)
        self.assertEqual(rows, [first, second, None])
        third["score"] = .98
        rows = [first, second, third]
        ls.resolve_crossings(rows)
        self.assertEqual(rows, [None, None, third])

    def test_worker_protects_init_and_windows_and_cancels_deadline(self):
        stream = io.BytesIO(struct.pack("<IIIIf", ls.MAGIC, 1, 10, 100, .75))
        with (patch("long_song.subprocess.Popen") as popen, patch("long_song.Timer") as timer,
              patch.object(Path, "stat", return_value=SimpleNamespace(st_size=146909691)),
              patch.object(Path, "open", return_value=io.BytesIO(b"model"))):
            child = popen.return_value.__enter__.return_value
            child.stdin, child.stdout = io.BytesIO(), stream
            child.wait.return_value = 0
            with ls.session("local-worker", "fixture") as (run, _):
                self.assertEqual(run(bytes(3200), ["ja/a"]), [(10, 100, .75)])
            self.assertEqual(timer.call_count, 2)
            self.assertEqual(timer.return_value.cancel.call_count, 2)
            self.assertEqual(timer.return_value.join.call_count, 2)

    def test_missing_archive_fails_before_worker_launch(self):
        with self.assertRaisesRegex(ValueError, "archive size"):
            with ls.session("does-not-exist", __file__):
                self.fail()


class BenchInput(unittest.TestCase):
    def test_untrusted_pcm_path_rejected(self):
        for filename in ["../x", "/tmp/x", "folder/x"]:
            with self.assertRaisesRegex(ValueError, "local filename"):
                bench.read_pcm(Path("manifest"), {"pcm": filename})

    def test_no_timing_annotations_reach_reader(self):
        row = dict(text="本", start_ms=12889, end_ms=14598,
                   phones=[dict(phone="N", index=0)])
        opts = SimpleNamespace(phones=False, reader=Path("reader"), english=None)
        with patch("benchmark_song.subprocess.run", return_value=SimpleNamespace(stdout=b"[{}]")) as run:
            bench.readings(opts, [row])
            packet = run.call_args.kwargs["input"]
            self.assertNotIn(b"12889", packet)
            self.assertNotIn(b"14598", packet)
            self.assertNotIn(b"phones", packet)
        opts.phones = True
        self.assertEqual(bench.readings(opts, [row])[0]["phones"], ["ja/N"])

    def test_phone_mismatch_drops_entire_line_of_phone_scores(self):
        ref = [dict(text="あ", start_ms=50, end_ms=150,
                    phones=[dict(index=0, phone="a", start_ms=50, end_ms=150)])]
        pred = [ls.project(reading(2), [(20, 90, .8), (90, 150, .8)], 0)]
        result = bench.exact_labels(ref, pred)
        self.assertEqual(result["line_start"][0], -30)
        self.assertIsNone(result["phone_start"][(0, 0)])
        hit = [ls.project(reading(1), [(60, 140, .8)], 0)]
        self.assertEqual(bench.exact_labels(ref, hit)["phone_end"][(0, 0)], -10)
        self.assertEqual(hit[0]["phones"][0]["phone"], "ja/a")


if __name__ == "__main__":
    unittest.main()
