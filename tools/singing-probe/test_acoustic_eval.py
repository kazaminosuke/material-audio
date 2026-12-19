# SPDX-License-Identifier: GPL-3.0-or-later
"""Unit tests for the stdlib-only AcousticLyrics policy mirror in acoustic_eval.py."""

import unittest

import acoustic_eval as ev


def _line(start: int, text: str, conf: float, *, heard: bool = True, clarity: float | None = None):
    n_u16 = len(text.encode("utf-16-le")) // 2
    item = {
        "start": start,
        "end": start + 600,
        "confidence": conf,
        "heard": heard,
        "words": [{"at": 0, "length": n_u16, "start": start, "end": start + 600}],
    }
    if clarity is not None:
        item["clarity"] = clarity
    return item


class AcousticEvalPolicyTest(unittest.TestCase):
    def test_moderate_synthetic_song_requires_and_passes_recheck(self):
        texts = ["そらのうた", "うみのうた", "ほしのうた", "かぜのうた"]
        source = [1200, 3200, 5200, 7200]
        pass1 = {
            "backend": "ggml-vulkan",
            "lines": [_line(s - 200, t, 0.60) for s, t in zip(source, texts)],
        }
        # Legacy flat 0.76 skips the entire song as weak
        st_old, _ = ev.assess_acoustic(texts, source, pass1, 12000, policy="legacy")
        self.assertEqual(st_old, "weak")

        # Patched triggers Pass 2 confirmation instead of rejecting
        st1, _ = ev.assess_acoustic(texts, source, pass1, 12000, policy="patched")
        self.assertEqual(st1, "check_large_move")

        # Consistent +10 ms Pass 2 confirms and applies the correction
        pass2_ok = {
            "backend": "ggml-vulkan",
            "lines": [_line(s - 200 + 10, t, 0.58) for s, t in zip(source, texts)],
        }
        st2, starts = ev.assess_acoustic(texts, source, pass1, 12000, policy="patched", check=pass2_ok)
        self.assertEqual(st2, "applied")
        self.assertEqual(starts, [1000, 3000, 5000, 7000])

        # Discrepant Pass 2 rejects as disagree (never hallucinates)
        pass2_bad = {
            "backend": "ggml-vulkan",
            "lines": [_line(s - 200 + 250, t, 0.58) for s, t in zip(source, texts)],
        }
        st_bad, starts_bad = ev.assess_acoustic(texts, source, pass1, 12000, policy="patched", check=pass2_bad)
        self.assertEqual(st_bad, "disagree")
        self.assertEqual(starts_bad, source)

    def test_tifa_clarity_promotes_moderate_synthetic_track_and_untimed(self):
        texts = ["きみのうた", "ぼらのそら", "あしたへ"]
        source = [1000, 3000, 5000]
        pass1 = {
            "backend": "ggml-vulkan",
            "confidence": 0.48,
            "tifa": {"accepted": 3, "backend": "ort-cpu"},
            "lines": [_line(s + 90, t, 0.48, clarity=0.58) for s, t in zip(source, texts)],
        }
        pass2 = {
            "backend": "ggml-vulkan",
            "confidence": 0.48,
            "tifa": {"accepted": 3, "backend": "ort-cpu"},
            "lines": [_line(s + 100, t, 0.48, clarity=0.58) for s, t in zip(source, texts)],
        }
        # Sub-0.76 TIFA lines trigger Pass 2 confirmation (never bypasses guards) and then apply +90 ms
        st1, _ = ev.assess_acoustic(texts, source, pass1, 10000, policy="patched")
        self.assertEqual(st1, "check_large_move")
        st, starts = ev.assess_acoustic(texts, source, pass1, 10000, policy="patched", check=pass2)
        self.assertEqual(st, "applied")
        self.assertEqual(starts, [1090, 3090, 5090])

        # Only 2/4 TIFA lines on a low-mean (0.53) 4-line wrong song cannot bypass songNeedsConfirm
        four_t = ["きみのうた", "ぼらのそら", "あしたへ", "かぜのうた"]
        four_s = [1000, 3000, 5000, 7000]
        weak_tifa = {
            "backend": "ggml-vulkan",
            "tifa": {"accepted": 2, "backend": "ort-cpu"},
            "lines": [
                _line(1200, four_t[0], 0.56, clarity=0.60),
                _line(3200, four_t[1], 0.58, clarity=0.62),
                _line(5200, four_t[2], 0.48),
                _line(7200, four_t[3], 0.50),
            ],
        }
        st_u9, _ = ev.assess_acoustic(four_t, four_s, weak_tifa, 10000, policy="patched")
        self.assertEqual(st_u9, "weak")

        # Untimed Vocaloid track with conf=0.44 and strong TIFA clarity is accepted on patched, weak on legacy
        untimed_res = dict(pass1, confidence=0.44)
        self.assertEqual(ev.assess_untimed(untimed_res, 3, "legacy"), "weak")
        self.assertEqual(ev.assess_untimed(untimed_res, 3, "patched"), "applied")

    def test_zero_ms_unshift_and_single_char_line(self):
        texts = ["空", "海"]
        source = [500, 2500]
        pass1 = {
            "backend": "ggml-vulkan",
            "lines": [_line(0, "空", 0.62), _line(2000, "海", 0.64)],
        }
        pass2 = {
            "backend": "ggml-vulkan",
            "lines": [_line(0, "空", 0.60), _line(2010, "海", 0.63)],
        }
        st, starts = ev.assess_acoustic(texts, source, pass1, 5000, policy="patched", check=pass2)
        self.assertEqual(st, "applied")
        self.assertEqual(starts, [0, 2000])

    def test_wrapped_one_line_shift_negative_control_rejected(self):
        texts = ["いちばん", "にばんめ", "さんばん", "よんばん"]
        # Lyrics shifted 1 line earlier: line 1 matches line 0's source, line 0 unsupported
        source = [1000, 3000, 5000, 7000]
        pass1 = {
            "backend": "ggml-vulkan",
            "lines": [
                _line(100, texts[0], 0.10, heard=False),
                _line(1020, texts[1], 0.62),
                _line(3010, texts[2], 0.64),
                _line(5030, texts[3], 0.60),
            ],
        }
        st, starts = ev.assess_acoustic(texts, source, pass1, 10000, policy="patched")
        self.assertEqual(st, "disagree")
        self.assertEqual(starts, source)

    def test_chaotic_wrong_song_and_unanimous_tifa_rejection_blocked(self):
        texts = ["そらのうた", "うみのうた", "ほしのうた", "かぜのうた"]
        source = [1000, 3500, 6000, 8500]
        # Low mean confidence (0.50) despite 2 moderate lines -> weak
        low_mean = {
            "backend": "ggml-vulkan",
            "lines": [
                _line(1200, texts[0], 0.60),
                _line(3700, texts[1], 0.60),
                _line(6200, texts[2], 0.40),
                _line(8700, texts[3], 0.40),
            ],
        }
        st_low, _ = ev.assess_acoustic(texts, source, low_mean, 12000, policy="patched")
        self.assertEqual(st_low, "weak")

        # Chaotic per-line jumps on a moderate song -> disagree
        chaotic = {
            "backend": "ggml-vulkan",
            "lines": [
                _line(2200, texts[0], 0.62),  # +1200
                _line(2900, texts[1], 0.64),  # -600
                _line(8800, texts[2], 0.63),  # +2800
                _line(9100, texts[3], 0.61),  # +600
            ],
        }
        st_chaos, _ = ev.assess_acoustic(texts, source, chaotic, 15000, policy="patched")
        self.assertEqual(st_chaos, "disagree")

        # Smooth monotonic drift (0 -> +1800 ms) on a moderate song -> still accepted after Pass 2
        drift1 = {
            "backend": "ggml-vulkan",
            "lines": [
                _line(1000, texts[0], 0.64),
                _line(4100, texts[1], 0.65),
                _line(7200, texts[2], 0.64),
                _line(10300, texts[3], 0.66),
            ],
        }
        drift2 = {
            "backend": "ggml-vulkan",
            "lines": [
                _line(1010, texts[0], 0.63),
                _line(4120, texts[1], 0.64),
                _line(7210, texts[2], 0.65),
                _line(10320, texts[3], 0.65),
            ],
        }
        st_drift, _ = ev.assess_acoustic(texts, source, drift1, 15000, policy="patched", check=drift2)
        self.assertEqual(st_drift, "applied")

        # TIFA scanned Japanese windows and rejected 100% of them -> weak
        tifa_zero = {
            "backend": "ggml-vulkan",
            "tifa": {"windows": 2, "accepted": 0, "backend": "ort-cpu"},
            "lines": [_line(s + 500, t, 0.85) for s, t in zip(source, texts)],
        }
        st_tifa, _ = ev.assess_acoustic(texts, source, tifa_zero, 15000, policy="patched")
        self.assertEqual(st_tifa, "weak")

    def test_pass2_wrapped_edge_and_short_clip_two_thirds_survival(self):
        # Wrapped lyric whose wrapped end line was moderate on Pass 1 but jumped on Pass 2 -> disagree
        texts = ["one", "two", "three", "four"]
        source = [1000, 3000, 5000, 7000]
        p1 = {
            "backend": "ggml-vulkan",
            "lines": [
                _line(3010, texts[0], 0.98),
                _line(5020, texts[1], 0.99),
                _line(7000, texts[2], 0.97),
                _line(8500, texts[3], 0.62),
            ],
        }
        p2 = {
            "backend": "ggml-vulkan",
            "lines": [
                _line(3020, texts[0], 0.98),
                _line(5030, texts[1], 0.99),
                _line(7010, texts[2], 0.97),
                _line(9130, texts[3], 0.56),  # jumped 620 ms & dropped < 0.58
            ],
        }
        st_wrap, _ = ev.assess_acoustic(texts, source, p1, 12000, policy="patched", check=p2)
        self.assertEqual(st_wrap, "disagree")

        # 4-line moderate clip where 2/4 lines break on Pass 2 (< 3/4) -> disagree
        m1 = {
            "backend": "ggml-vulkan",
            "lines": [_line(s - 300, t, 0.62) for s, t in zip(source, texts)],
        }
        m2 = {
            "backend": "ggml-vulkan",
            "lines": [
                _line(710, texts[0], 0.62),
                _line(2710, texts[1], 0.62),
                _line(4900, texts[2], 0.60),  # jumped 190 ms
                _line(6710, texts[3], 0.54),  # dropped < 0.58
            ],
        }
        st_half, _ = ev.assess_acoustic(texts, source, m1, 12000, policy="patched", check=m2)
        self.assertEqual(st_half, "disagree")

    def test_confirmed_offset_propagates_without_overlay_domino_collapse(self):
        # Mirrors T5 +2000 ms: line 1 fails Pass 2 while lines 0/2/3 confirm at -2000 ms.
        # Propagation shifts line 1 cleanly instead of leaving it at +2000 ms to domino-wipe 2 & 3.
        texts = ["そらのうた", "うみのうた", "ほしのうた", "かぜのうた"]
        source = [2575, 4905, 6810, 8850]
        p1 = {
            "backend": "ggml-vulkan",
            "lines": [
                _line(570, texts[0], 0.73),
                _line(2890, texts[1], 0.65),
                _line(4810, texts[2], 0.74),
                _line(6850, texts[3], 0.72),
            ],
        }
        p2 = {
            "backend": "ggml-vulkan",
            "lines": [
                _line(590, texts[0], 0.81),   # unshifted 580 -> avg 575
                _line(3090, texts[1], 0.60),  # unshifted 3080 -> delta 190 > 60 -> unconfirmed
                _line(4820, texts[2], 0.75),  # unshifted 4810 -> avg 4810
                _line(6860, texts[3], 0.74),  # unshifted 6850 -> avg 6850
            ],
        }
        st, starts = ev.assess_acoustic(texts, source, p1, 12000, policy="patched", check=p2)
        self.assertEqual(st, "applied")
        self.assertEqual(starts[0], 575)
        self.assertEqual(starts[2], 4810)
        self.assertEqual(starts[3], 6850)
        self.assertTrue(2800 <= starts[1] <= 3000, starts)

        # Untimed heard gate matches production LyricsPreparation.cpp (75% heard).
        half_heard = {
            "confidence": 0.85,
            "lines": [
                _line(1000, texts[0], 0.85, heard=True),
                _line(3000, texts[1], 0.85, heard=True),
                _line(5000, texts[2], 0.10, heard=False),
                _line(7000, texts[3], 0.10, heard=False),
            ],
        }
        self.assertEqual(ev.assess_untimed(half_heard, 4, "patched"), "weak")
        three_quarter_heard = {
            "confidence": 0.85,
            "lines": [
                _line(1000, texts[0], 0.85, heard=True),
                _line(3000, texts[1], 0.85, heard=True),
                _line(5000, texts[2], 0.85, heard=True),
                _line(7000, texts[3], 0.10, heard=False),
            ],
        }
        self.assertEqual(ev.assess_untimed(three_quarter_heard, 4, "patched"), "applied")

        # Edge-pinned low-confidence free alignment (U11 untimed w2v) is rejected as weak.
        edge_pinned = {
            "confidence": 0.525,
            "lines": [
                {"start": 30, "end": 2200, "confidence": 0.52, "heard": True},
                {"start": 2400, "end": 4800, "confidence": 0.53, "heard": True},
                {"start": 5000, "end": 7400, "confidence": 0.52, "heard": True},
                {"start": 7600, "end": 9950, "confidence": 0.53, "heard": True},
            ],
        }
        self.assertEqual(ev.assess_untimed(edge_pinned, 4, "patched", duration_ms=10000), "weak")

    def test_strong_move_coherence_pass2_hysteresis_wrap_exemption_and_speech_ctc(self):
        # 1. Strong 2-line wrong song (PJSsuite:neg_wrong_song: both >= 0.76, +1.8s vs +32s) -> disagree
        two_t = ["そらのうた", "うみのうた"]
        two_s = [2700, 5600]
        wrong2 = {
            "backend": "ggml-vulkan",
            "lines": [_line(4550, two_t[0], 0.92), _line(37660, two_t[1], 0.95)],
        }
        st_wrong2, _ = ev.assess_acoustic(two_t, two_s, wrong2, 122652, policy="patched")
        self.assertEqual(st_wrong2, "disagree")

        # Genuine 2-line 0..2000ms drift and +20s constant shift still pass
        drift2_s = [2700, 7600]
        drift2_p1 = {
            "backend": "ggml-vulkan",
            "lines": [_line(2710, two_t[0], 0.95), _line(5610, two_t[1], 0.88)],
        }
        drift2_p2 = {
            "backend": "ggml-vulkan",
            "lines": [_line(2720, two_t[0], 0.94), _line(5620, two_t[1], 0.87)],
        }
        st_d2, _ = ev.assess_acoustic(two_t, drift2_s, drift2_p1, 12000, policy="patched", check=drift2_p2)
        self.assertEqual(st_d2, "applied")

        # 2. Pass-2 confidence dip hysteresis on !songNeedsConfirm (U2 +2000) -> applied
        four_t = ["そらのうた", "うみのうた", "ほしのうた", "かぜのうた"]
        shifted = [2575, 4905, 6810, 8850]
        u2_p1 = {
            "backend": "ggml-vulkan",
            "tifa": {"accepted": 4, "backend": "ort-cpu"},
            "lines": [
                _line(575, four_t[0], 0.50, clarity=0.72),
                _line(2905, four_t[1], 0.64, clarity=0.72),
                _line(4810, four_t[2], 0.81, clarity=0.74),
                _line(6850, four_t[3], 0.77, clarity=0.70),
            ],
        }
        u2_p2 = {
            "backend": "ggml-vulkan",
            "lines": [
                _line(645, four_t[0], 0.23),
                _line(2925, four_t[1], 0.36),
                _line(4850, four_t[2], 0.48),
                _line(6910, four_t[3], 0.42),
            ],
        }
        st_u2, _ = ev.assess_acoustic(four_t, shifted, u2_p1, 12000, policy="patched", check=u2_p2)
        self.assertEqual(st_u2, "applied")

        # 3. High-clarity TIFA promotes U6 L00 cleanly, while weak anchored wrap edges (T7:neg_wrap_1)
        #    and reversing 4-line unanchored wraps (T4:neg_wrap_1) are rejected as disagree.
        sp2 = [3000, 5000, 7000, 9000]
        u6_p1 = {
            "backend": "ggml-vulkan",
            "tifa": {"accepted": 4, "backend": "ort-cpu"},
            "lines": [
                _line(1010, four_t[0], 0.43, clarity=0.73),
                _line(3000, four_t[1], 0.74, clarity=0.72),
                _line(5010, four_t[2], 0.86, clarity=0.73),
                _line(7020, four_t[3], 0.69, clarity=0.74),
            ],
        }
        u6_p2 = {
            "backend": "ggml-vulkan",
            "tifa": {"accepted": 4, "backend": "ort-cpu"},
            "lines": [
                _line(1020, four_t[0], 0.44, clarity=0.73),
                _line(3010, four_t[1], 0.75, clarity=0.72),
                _line(5020, four_t[2], 0.87, clarity=0.73),
                _line(7030, four_t[3], 0.70, clarity=0.74),
            ],
        }
        st_u6, _ = ev.assess_acoustic(four_t, sp2, u6_p1, 12000, policy="patched", check=u6_p2)
        self.assertEqual(st_u6, "applied")

        var_gap = [1000, 2600, 4800, 6500]
        t7_wrap = {
            "backend": "ggml-vulkan",
            "lines": [
                _line(2620, four_t[0], 0.85),
                _line(4810, four_t[1], 0.88),
                _line(6530, four_t[2], 0.82),
                _line(8365, four_t[3], 0.43),
            ],
        }
        self.assertEqual(ev.assess_acoustic(four_t, var_gap, t7_wrap, 12000, policy="patched")[0], "disagree")

        four_src = [1000, 3500, 6000, 8500]
        t4_wrap = {
            "backend": "ggml-vulkan",
            "lines": [
                _line(950, four_t[0], 0.74),
                _line(3605, four_t[1], 0.69),
                _line(6716, four_t[2], 0.62),
                _line(9024, four_t[3], 0.64),
            ],
        }
        self.assertEqual(ev.assess_acoustic(four_t, four_src, t4_wrap, 12000, policy="patched")[0], "disagree")

        # 4. rten-cpu speech CTC 0.52 moderate floor recovers 0.54..0.56 tracks while ggml-vulkan stays weak
        hub_p1 = {
            "backend": "rten-cpu",
            "lines": [
                _line(575, four_t[0], 0.54),
                _line(2905, four_t[1], 0.55),
                _line(4810, four_t[2], 0.56),
                _line(6850, four_t[3], 0.53),
            ],
        }
        hub_p2 = {
            "backend": "rten-cpu",
            "lines": [
                _line(585, four_t[0], 0.54),
                _line(2915, four_t[1], 0.55),
                _line(4820, four_t[2], 0.56),
                _line(6860, four_t[3], 0.53),
            ],
        }
        self.assertEqual(ev.assess_acoustic(four_t, shifted, hub_p1, 12000, policy="patched")[0], "check_large_move")
        self.assertEqual(ev.assess_acoustic(four_t, shifted, hub_p1, 12000, policy="patched", check=hub_p2)[0], "applied")
        w2v_same = dict(hub_p1, backend="ggml-vulkan")
        self.assertEqual(ev.assess_acoustic(four_t, shifted, w2v_same, 12000, policy="patched")[0], "weak")

    def test_has_kana_helper_for_japanese_fallback_gate(self):
        self.assertTrue(ev._has_kana(["きみのうた", "hello"]))
        self.assertTrue(ev._has_kana(["ボカロ"]))
        self.assertTrue(ev._has_kana(["ﾊｰﾓﾆｰ"]))
        self.assertFalse(ev._has_kana(["English only", "line two"]))
        self.assertFalse(ev._has_kana(["未来", "世界"]))


if __name__ == "__main__":
    unittest.main()
