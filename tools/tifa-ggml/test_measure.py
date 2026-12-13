# SPDX-License-Identifier: GPL-3.0-or-later
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

import measure


class ProbeTests(unittest.TestCase):
    def test_no_hardware_device_in_sandbox(self):
        cpu = measure.command(Path("probe"), Path("fixed.gguf"), "cpu")
        vk = measure.command(Path("probe"), Path("fixed.gguf"), "lavapipe")
        self.assertEqual(cpu[-2], "cpu")
        self.assertEqual(vk[-2], "vulkan")
        self.assertIn("--unshare-all", vk)
        self.assertIn("--clearenv", vk)
        self.assertIn("/usr/share/vulkan/icd.d/lvp_icd.json", vk)
        self.assertNotIn("/dev/dri", vk)

    def test_pcm(self):
        self.assertRaises(ValueError, measure.request, bytes(9598), ["ja/k"])
        self.assertRaises(ValueError, measure.request, bytes(9601), ["ja/k"])
        self.assertRaises(ValueError, measure.request, bytes(96000 * 36 + 2), ["ja/k"])
        text, pcm = measure.request(bytes(9600), ["ja/k"]).split(b"\n")
        self.assertIn(b'"samples": 4800', text)
        self.assertEqual(len(pcm), 9600)

    def test_phone_abstention_is_not_a_correct_hit(self):
        actual = {"spans": [[0, 100], [100, 100], [100, 150]]}
        truth = [("a", 0, 100), ("b", 100, 100), ("c", 109, 149)]
        errors = measure.errors(actual, (truth, None))
        self.assertEqual(errors["phone_start"], {0: 0, 1: None, 2: -9})
        self.assertEqual(errors["phone_end"], {0: 0, 1: None, 2: 1})

    def test_text_abstention_is_local(self):
        actual = {"spans": [[0, 70], [70, 70], [80, 190]]}
        truth = [{"text": "か", "start_ms": 0, "end_ms": 70}, {"text": "あ", "start_ms": 89, "end_ms": 190}]
        groups = [(0, 2, [(0, 1, 0, 2)], []), (2, 3, [(0, 1, 2, 3)], [])]
        error = measure.errors(actual, (truth, groups))
        self.assertEqual(error["line_start"], {0: None, 1: -9})
        self.assertEqual(error["line_end"], {0: None, 1: 0})

    def test_missing_spans_fail_closed(self):
        self.assertRaises(ValueError, measure.errors, {"spans": []}, ([("ja/k", 0, 20)], None))

    def test_packet_order(self):
        result = subprocess.CompletedProcess([], 0, b'{"index": 1}\n{"index": 0}\n')
        with patch.object(measure.subprocess, "run", return_value=result):
            self.assertRaises(ValueError, measure.measure, [], [(b"example",), (b"example",)])


if __name__ == "__main__":
    unittest.main()
