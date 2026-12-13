#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Strictly join a paired panel by PCM digest and report aggregates only."""
import argparse
from collections import defaultdict
import csv
import json
import math
from pathlib import Path
import statistics
import sys


def describe(values):
    x = sorted(abs(v) for v in values)
    result = dict(n=len(x), mean=statistics.mean(x), median=statistics.median(x),
                  p95=x[math.ceil(.95*len(x))-1], maximum=x[-1])
    for threshold in (100,250,500,1000):
        result['ge_%d' % threshold] = sum(v >= threshold for v in x)
    return result


def edges(rows, case):
    offsets, spans = case['offsets'], case['spans']
    if (len(rows) != case['ref_count'] or len(offsets) != len(rows)+1 or offsets[0] != 0
            or offsets[-1] != len(spans) or any(a >= b for a,b in zip(offsets,offsets[1:]))
            or any(not 0 <= a < b <= case['duration'] * 1000 for a,b in spans)
            or any(a[1] > b[0] for a,b in zip(spans,spans[1:]))):
        raise ValueError('invalid anchors')
    for i, (_, a, b, line, group, vowel) in enumerate(rows):
        left, right = offsets[i:i+2]
        start = spans[left][0] - a
        end = spans[right-1][1] - b
        yield 'mora', 'start', start
        yield 'mora', 'end', end
        if not i or rows[i-1][3] != line:
            yield 'line', 'start', start
        if i == len(rows)-1 or rows[i+1][3] != line:
            yield 'line', 'end', end
        if group is not None:
            if not i or rows[i-1][3:5] != [line,group]:
                yield 'group', 'start', start
            if i == len(rows)-1 or rows[i+1][3:5] != [line,group]:
                yield 'group', 'end', end
        if vowel is not None and case['engine'] in ('hubert','tifa'):
            if right - left != 1 + int(vowel > a):
                raise ValueError('phoneme count mismatch')
            if vowel > a:
                yield 'phone', 'start', start
                yield 'phone', 'end', spans[left][1] - vowel
            yield 'phone', 'start', spans[right-1][0] - vowel
            yield 'phone', 'end', end


def read(log):
    samples = {}
    summary = None
    for raw in log.read_text().splitlines():
        if raw.startswith('Socket creation blocked'):
            continue
        obj = json.loads(raw)
        if summary is not None:
            raise ValueError('unexpected trailing logs')
        if 'cases_end' in obj:
            summary = obj
            continue
        if obj['key'] in samples:
            raise ValueError('duplicate case')
        samples[obj['key']] = obj
    if not summary or not samples or any(x['engine'] != summary['engine'] for x in samples.values()):
        raise ValueError('incomplete run')
    return summary, samples


def report(root, logs, per_mode):
    runs = [read(p) for p in logs]
    keys = list(runs[0][1])
    if any(set(cases) != set(keys) for _,cases in runs):
        raise ValueError('different cases')
    groups = defaultdict(list)
    for key in keys:
        source, _, mode = key.split('-')
        if source not in ('cv','ds','human') or not key.replace('-','').isalnum():
            raise ValueError('unexpected source')
        groups[source].append(key)
        if per_mode and source != 'human':
            groups[source+'-'+mode].append(key)
    for source, selected in groups.items():
        for summary,cases in runs:
            first = cases[keys[0]]
            timings = []
            errors = defaultdict(list)
            failures = 0
            for k in selected:
                case = cases[k]
                ref = json.loads((root/'private'/(k+'.json')).read_text())
                if 'sha256' not in case or case['sha256'] != ref['sha256']:
                    raise ValueError('missing fixture or mismatched recording')
                if 'failed' in case:
                    failures += 1
                if any('failed' in others[k] for _,others in runs):
                    continue
                timings.append(case)
                for unit,edge,delta in edges(ref['rows'],case):
                    errors[unit,edge].append(delta)
            if not timings:
                raise ValueError('no paired cases')
            warm = [x for x in timings if x['key'] != keys[0]]
            row = dict(engine=summary['engine'], source=source, attempted=len(selected),
                       failed=failures, paired=len(timings), audio_s=sum(t['duration'] for t in timings),
                       load_s=first['load'], first_s=first.get('seconds',''),
                       warm_median_s=statistics.median(x['seconds'] for x in warm) if warm else '',
                       median_rtf=statistics.median(t['seconds']/t['duration'] for t in timings),
                       peak_mib=summary['rss_kib']/1024)
            for (unit, edge), values in sorted(errors.items()):
                yield dict(row, unit=unit, edge=edge, **describe(values))


if __name__ == '__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('root',type=Path)
    cli.add_argument('logs',nargs='+',type=Path)
    cli.add_argument('--per-mode',action='store_true')
    args = cli.parse_args()
    rows = list(report(args.root, args.logs, args.per_mode))
    output = csv.DictWriter(sys.stdout, fieldnames=list(rows[0]),lineterminator='\n')
    output.writeheader()
    for row in rows:
        output.writerow({k: round(v,5) if isinstance(v,float) else v for k,v in row.items()})
