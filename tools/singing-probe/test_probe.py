# SPDX-License-Identifier: GPL-3.0-or-later
"""Offline regression checks without a model or audio corpus."""
import tempfile
import unittest
from pathlib import Path

import numpy as np
from fixtures import CV, score
from probe import ctc, units, features, phones
from score import describe, edges, read


class Probe(unittest.TestCase):
    def test_repeated_mora_needs_blank(self):
        x = [[-3,5,1], [3,2,0], [-3,6,5]]
        self.assertEqual(ctc(x,[1,1]),[(0,20),(40,60)])
        with self.assertRaises(ValueError):
            ctc(x[:2],[1,1])

    def test_skip_blank_only_for_distinct_labels(self):
        self.assertEqual(ctc([[4,6,8],[4,2,7]],[1,2]),[(0,20),(20,40)])

    def test_bad_logits_or_empty_prompt(self):
        for logits, labels in [([[1,2]], []), ([[1,2]],[0]), ([[0,1]],[2]), ([[0,np.nan]],[1])]:
            with self.assertRaises(ValueError):
                ctc(logits,labels)

    def test_units(self):
        self.assertEqual(phones('cl'),['cl'])
        self.assertEqual(phones('kyo'),['ky','o'])
        self.assertEqual(units('mms',['cl','chi','N']),[['t'],['c','h','i'],['n']])
        self.assertEqual(units('w2v',['kyo','pe','zo']),[['き','ょ'],['へ'],['そ']])
        self.assertEqual(len(units('romaji',CV)),len(CV))

    def test_zero_signal(self):
        values = features(np.zeros(16000,dtype='int16'))
        self.assertEqual(values.shape,(1,49,160))
        self.assertTrue(np.isfinite(values).all())

    def test_scores_are_independent_of_lyrics_predictions(self):
        for i in range(16):
            mode, notes, frames = score(i)
            self.assertEqual((mode,notes,frames),score(i))
            self.assertEqual(len(notes),36)
            self.assertTrue(all(a[1]+a[2] <= b[1] for a,b in zip(notes, notes[1:])))
            self.assertLess(frames*512,44100*30)

    def test_labels_not_duplicated(self):
        rows = [['ka',10,50,0,0,25],['i',50,100,0,0,50]]
        data = dict(offsets=[0,2,3],spans=[[10,20],[20,50],[50,110]],
                    ref_count=2,engine='hubert',duration=.11)
        events = list(edges(rows,data))
        self.assertEqual(events.count(('line','end',10)),1)
        self.assertEqual(sum(name=='phone' for name,_,_ in events),6)
        self.assertIn(('phone','end',-5),events)
        with self.assertRaises(ValueError):
            list(edges(rows,dict(data,offsets=[0,2,2])))

    def test_reject_incomplete_or_duplicate_case(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d)/'log'
            for n in (1,2):
                path.write_text('{"key":"cv-00-solo"}\n'*n)
                with self.assertRaises(ValueError):
                    read(path)

    def test_absolute_and_nearest_rank(self):
        stats = describe([-1000]+list(range(19)))
        self.assertEqual(stats['p95'],18)
        self.assertEqual(stats['ge_1000'],1)
