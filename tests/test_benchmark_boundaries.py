# SPDX-License-Identifier: GPL-3.0-or-later
import json
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import benchmark_boundaries as bb


def refs():
    return [{"text": "🎶 あめ", "start_ms": 120, "end_ms": 840, "known_ms": 470,
             "words": [{"at": 3, "length": 2, "start_ms": 120, "end_ms": 840}],
             "morae": [{"at": 3, "length": 1, "start_ms": 120, "end_ms": 400},
                       {"at": 4, "length": 1, "start_ms": 400, "end_ms": 840}],
             "phones": [{"index": 0, "phone": "a", "start_ms": 120, "end_ms": 400},
                        {"index": 1, "phone": "m", "start_ms": 400, "end_ms": 445}]}]


def prediction():
    return [{"heard": True, "start": 150, "end": 900, "words": [
        {"at": 3, "length": 1, "start": 150, "end": 450},
        {"at": 4, "length": 1, "start": 450, "end": 900}]}]


class TestBoundaries(unittest.TestCase):
    def test_nearest_rank_and_inclusive_thresholds(self):
        scores = bb.stats([-100, 0, 250, 500, -1000], 6)
        self.assertEqual([scores[f"ge_{i}_ms"] for i in bb.THRESHOLDS], [4, 3, 2, 1])
        self.assertEqual(scores["ge_100_rate"], .8)
        self.assertEqual(scores["missing_rate"], .166667)
        self.assertEqual(scores["signed_mean_ms"], -70)
        self.assertEqual(scores["median_ms"], 250)
        self.assertEqual(scores["mean_ms"], 370)
        for p in (90, 95, 99):
            self.assertEqual(bb.stats(list(range(1, 101)), 100)[f"p{p}_ms"], p)
        self.assertNotIn("mean_ms", bb.stats([], 2))

    def test_utf16_compound_and_unavailable_phones(self):
        result = bb.summaries(bb.boundaries(refs(), prediction()))
        self.assertEqual(result["line_start"]["mean_ms"], 30)
        self.assertEqual(result["word_end"]["mean_ms"], 60)
        self.assertEqual(result["mora_start"]["matched"], 2)
        self.assertEqual(result["mora_end"]["mean_ms"], 55)
        self.assertEqual(result["phone_end"]["missing"], 2)
        self.assertNotIn("mean_ms", result["phone_start"])

    def test_do_not_compare_across_missing_or_substituted_pieces(self):
        p = prediction()
        p[0]["words"].pop()
        p[0]["phones"] = [{"index": 1, "phone": "n", "start": 400, "end": 445}]
        p[0]["syllables"] = [{"at": 3, "length": 2, "start": 150, "end": 860}]
        r = refs()
        r[0]["syllables"] = r[0]["words"]
        result = bb.summaries(bb.boundaries(r, p))
        self.assertEqual(result["word_start"]["matched"], 1)
        self.assertEqual(result["word_end"]["matched"], 0)
        self.assertEqual(result["syllable_end"]["mean_ms"], 20)
        self.assertEqual(result["phone_end"]["matched"], 0)

    def test_same_exact_boundaries_required_for_paired_comparison(self):
        a, b = prediction(), prediction()
        b[0]["words"][1]["start"] = 700
        a[0]["words"].pop()
        result = bb.paired(bb.boundaries(refs(), a), bb.boundaries(refs(), b))
        self.assertEqual(result["mora_start"]["baseline"]["matched"], 1)
        self.assertEqual(result["mora_start"]["candidate"]["mean_ms"], 30)
        self.assertEqual(result["word_end"]["candidate"]["matched"], 0)

    def test_missed_line_rejected_run_and_case_spread(self):
        p = prediction()
        p[0]["heard"] = False
        missed = bb.boundaries(refs(), p)
        self.assertEqual(missed, bb.boundaries(refs(), None))
        p = prediction()
        p[0]["start"] = 110
        group = bb.aggregate([({"status": "ok", "seconds": 1}, bb.boundaries(refs(), prediction())),
                              ({"status": "rejected"}, missed),
                              ({"status": "ok", "seconds": 3}, bb.boundaries(refs(), p)),
                              ({"status": "timeout", "seconds": 30}, missed)])
        self.assertEqual(group["failure_rate"], .25)
        self.assertEqual(group["no_result_rate"], .5)
        self.assertEqual(group["successful_runtime"]["seconds"]["median"], 2)
        self.assertEqual(group["boundaries"]["line_start"]["missing_rate"], .5)
        self.assertEqual(group["boundaries"]["line_start"]["case_mae_std_ms"], 10)
        self.assertNotIn("peak_vram_kib", group["successful_runtime"])

    def test_invalid_labels_are_not_zeroed(self):
        r = refs()
        r[0]["morae"][1]["at"] = 3
        with self.assertRaises(ValueError):
            bb.boundaries(r, prediction())
        with self.assertRaises(ValueError):
            bb.boundaries(refs(), [])
        p = prediction()
        p[0]["end"] = 2
        with self.assertRaises(ValueError):
            bb.boundaries(refs(), p)

    def test_no_truth_or_paths_in_request_and_report(self):
        result = {"result": {"lines": prediction(), "anchored": True}, "_actual_device": "cpu"}
        with patch.object(bb, "infer", return_value=(result, 1.5, 4096)) as worker:
            row, diffs = bb.trial("worker", bb.BASELINE, Path(__file__), "cpu",
                                  bytes(64_000), refs(), True, 2, 40)
        request = json.loads(worker.call_args.args[1].split(b"\n")[0])
        self.assertEqual(request["known"], [470])
        self.assertEqual(request["lines"], [refs()[0]["text"]])
        self.assertNotIn("end_ms", str(request))
        self.assertNotIn("phones", str(request))
        self.assertEqual(row["rtf"], .75)
        out = json.dumps({"runtime": row, "metrics": bb.summaries(diffs)}, ensure_ascii=False)
        self.assertNotIn("あめ", out)
        self.assertNotIn(__file__, out)

    def test_correction_consequence_keeps_missed_rows_in_denominator(self):
        rows = refs() * 4
        result = bb.correction_impact(rows, {"line_start": {0: 30, 1: None, 2: -450, 3: -350}})
        self.assertEqual(result["kept_on_missing"], 1)
        self.assertEqual(result["original"]["mean_ms"], 350)
        self.assertEqual(result["with_fallback"]["mean_ms"], 295)
        self.assertEqual(result["improved"], 1)
        self.assertEqual(result["harmed"], 1)
        self.assertEqual(result["harmed_ge_100_ms"], 1)
        self.assertEqual(result["unchanged"], 2)
        with self.assertRaises(ValueError):
            bb.correction_impact(rows, {"line_start": {0: 30}})

    def test_unknown_device_and_malformed_output_are_not_successes(self):
        for output, status in [({"result": {"lines": prediction()}}, "device-mismatch"),
                               ({"result": [1]}, "failed"), ({"error": "no-words"}, "unsupported")]:
            with patch.object(bb, "infer", return_value=(output, 1, None)):
                row, diffs = bb.trial("worker", "echora-kara-300m", Path(__file__), "cpu",
                                      bytes(32_000), refs(), False, 1, 10)
            self.assertEqual(row["status"], status)
            self.assertIsNone(diffs["line_end"][0])

    def test_refinement_keeps_original_and_all_starts(self):
        original = prediction()
        other = prediction()
        other[0]["words"][-1]["end"] = other[0]["end"] = 675
        out, count = bb.terminal_refinement(original, other)
        self.assertEqual(count, 1)
        self.assertEqual(out[0]["words"][-1]["end"], 675)
        self.assertEqual(out[0]["end"], 675)
        self.assertEqual(out[0]["words"][-1]["start"], 450)
        self.assertEqual(original, prediction())
        self.assertEqual(bb.terminal_refinement(original, None), (original, 0))

    def test_refinement_requires_matching_span_and_timing(self):
        for bad in [dict(at=3), dict(length=3), dict(start=651), dict(end=805), dict(end=505)]:
            other = prediction()
            other[0]["words"][-1].update({"end": 750, **bad})
            self.assertEqual(bb.terminal_refinement(prediction(), other), (prediction(), 0))
        other = prediction()
        other[0]["start"] += 201
        other[0]["words"][-1]["end"] = 700
        self.assertEqual(bb.terminal_refinement(prediction(), other), (prediction(), 0))

    def test_control_never_subtracts_full_tail_when_clipped(self):
        first, second = prediction()[0], prediction()[0]
        second.update(start=900, end=1800)
        second["words"] = [dict(at=3, length=2, start=950, end=1800)]
        out, count = bb.terminal_refinement([first, second], remove_tail=True)
        self.assertEqual(count, 1)
        self.assertEqual(out[0]["end"], 900)
        self.assertEqual(out[1]["end"], 1500)

    def test_no_wrong_device_or_rejected_runs_masquerading_as_success(self):
        with patch.object(bb, "nvidia_status", return_value=None), patch.object(
                bb, "infer", return_value=({"result": {"anchored": False}, "_actual_device": "cpu"}, 2, None)):
            for device, expected in (("cpu", "rejected"), ("nvidia", "device-mismatch")):
                row, diffs = bb.trial("worker", bb.BASELINE, Path(__file__), device,
                                      bytes(32_000), refs(), True, 3, 10)
                self.assertEqual(row["status"], expected)
                self.assertIsNone(diffs["line_start"][0])


if __name__ == "__main__":
    unittest.main()
