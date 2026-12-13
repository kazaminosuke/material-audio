# SPDX-License-Identifier: GPL-3.0-or-later
import unittest
from unittest.mock import Mock

from recheck import fence, refine


class Gap(unittest.TestCase):
    audio = b'\x00\x10' * 16000 + bytes(80000) + b'\x00\x10' * 16000
    spans = [(50,900), (3520,3670), (3730,4150), (4220,4480)]
    lines = [0,0,1,1]

    def test_strict_silence_and_ambiguity(self):
        self.assertEqual(fence(self.audio,self.lines,self.spans), (2,1300,3200))
        self.assertIsNone(fence(self.audio,[0,1,1,1],self.spans))
        self.assertIsNone(fence(self.audio,[0]*4,self.spans))
        self.assertIsNone(fence(bytes(len(self.audio)),self.lines,self.spans))
        self.assertIsNone(fence(self.audio*2,self.lines,self.spans))

    def test_replay_stays_in_its_window(self):
        run = Mock(side_effect=[[(50,450),(470,900)],[(320,970),(1030,1280)]])
        spans = refine(run,self.audio,list('aiue'),self.lines,self.spans)
        self.assertEqual(spans,[(50,450),(470,900),(3520,4170),(4230,4480)])
        self.assertEqual(run.call_count,2)
        self.assertEqual([len(x.args[0]) for x in run.call_args_list],[41600,41600])

    def test_no_unnecessary_inference(self):
        run = Mock()
        values = refine(run,bytes(len(self.audio)),list('aiue'),self.lines,self.spans)
        self.assertIs(values,self.spans)
        run.assert_not_called()


class CoarseVeto(unittest.TestCase):
    def test_reject_local_disagreement(self):
        from disagreement import veto
        self.assertFalse(veto([(0,100),(100,400)], [(250,280),(500,550)]))
        self.assertTrue(veto([(0,100),(100,400)], [(251,280),(500,550)]))
        self.assertTrue(veto([(0,100),(100,400)], [(100,120),(501,550)]))
        self.assertTrue(veto([(0,100),(2222,2300)], [(10,130),(2200,2400)]))
        with self.assertRaises(ValueError):
            veto([(0,100)], [])
