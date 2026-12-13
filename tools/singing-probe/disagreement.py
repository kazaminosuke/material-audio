#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare coarse vs fine starts and a line-level veto, without trusting either model."""
import argparse
from collections import defaultdict
from itertools import groupby
import json
from pathlib import Path

import score


def project(case):
    offsets, spans = case['offsets'], case['spans']
    return [(spans[a][0],spans[b-1][1]) for a,b in zip(offsets,offsets[1:])]


def veto(base, candidate):
    """Subset of the production vetoes. No confidence, anchoring or split windows."""
    if len(base) != len(candidate) or not base:
        raise ValueError('inconsistent line')
    return (abs(base[0][0]-candidate[0][0]) > 250 or
            any(abs(a[0]-b[0]) > 400 for a,b in zip(base,candidate)) or
            any(b[0]-a[1] > 2000 for a,b in zip(candidate,candidate[1:])))


def compare(root):
    runs = []
    for name in ('w2v','tifa'):
        header, cases = score.read(root/(name+'-panel.log'))
        if header['engine'] != name:
            raise ValueError('wrong engine')
        runs.append(cases)
    if set(runs[0]) != set(runs[1]):
        raise ValueError('unpaired clips')
    results = defaultdict(lambda: defaultdict(list))
    for key in runs[0]:
        source = key.split('-')[0]
        ref = json.loads((root/'private'/(key+'.json')).read_text())
        rows = ref['rows']
        cases = [r[key] for r in runs]
        for case in cases:
            if 'failed' in case or ref['sha256'] != case['sha256']:
                raise ValueError('unpaired case')
            list(score.edges(rows, case))  # validate the native boundaries
        base, fine = map(project, cases)
        for _, group in groupby(range(len(rows)), lambda idx: rows[idx][3]):
            indices = list(group)
            left, right = indices[0], indices[-1]+1
            reject = veto(base[left:right],fine[left:right])
            output = results[source]
            output['veto'].append(reject)
            for idx in indices:
                for name, pick in (('w2v',base), ('tifa',fine), ('guard',base if reject else fine)):
                    output[name].append(pick[idx][0]-rows[idx][1])
    for source, result in results.items():
        vetoes = result.pop('veto')
        print(source, 'veto', sum(vetoes), '/', len(vetoes))
        for label, values in result.items():
            print(label,score.describe(values))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root',type=Path)
    compare(parser.parse_args().root)
