#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Exploratory controls: CTC onset bias and overlong internal gaps, never a product gate."""
import argparse
from collections import defaultdict
import json
import statistics
from pathlib import Path
import numpy as np

import probe
import score


def calibrate(log, root):
    summary, cases = score.read(log)
    train = []
    test = defaultdict(list)
    for key, result in cases.items():
        if 'failed' in result:
            continue
        source, index, _ = key.split('-')
        ref = json.loads((root/'private'/(key+'.json')).read_text())
        if ref['sha256'] != result['sha256']:
            raise ValueError('unpaired')
        for unit, edge, delta in score.edges(ref['rows'],result):
            if unit != 'mora' or edge != 'start':
                continue
            if source != 'human' and int(index) < 8:
                train.append(delta)
            else:
                test[source].append(delta)
    bias = round(statistics.median(train) / 20) * 20
    return dict(engine=summary['engine'], training=len(train), bias=bias,
                test={key: [score.describe(values),score.describe(v-bias for v in values)]
                      for key,values in test.items()})


def fence(audio, lines, spans):
    """Only a contained >=2 s quiet section adjacent to a known line boundary."""
    x = np.frombuffer(audio, '<i2').astype(float)
    rms = np.sqrt((x[:len(x)//160*160].reshape(-1,160)**2).mean(axis=1))
    if len(rms) < 300 or max(rms) < 32:
        return None
    quiet = np.r_[False, rms < .01 * rms.max(), False]
    stops = np.flatnonzero(np.diff(quiet.astype(int))).reshape(-1,2)
    gaps = [(10*int(a),10*int(b)) for a,b in stops
            if b-a >= 200 and a >= 50 and b+50 <= len(rms)]
    if len(gaps) != 1 or len(lines) != len(spans):
        return None
    left,right = gaps[0]
    mid = (left+right)//2
    cut = sum(a < mid for a,_ in spans)
    if not 0 < cut < len(lines) or lines[cut-1] != lines[cut]:
        return None
    if spans[cut-1][1] > left + 200 or spans[cut][0] < right - 200:
        return None
    near = [i for i in (cut-1,cut+1) if 0 < i < len(lines) and lines[i-1] != lines[i]]
    if len(near) == 1:
        return near[0], left + 300, right - 300
    return None


def run_tifa(run, pcm, cvs):
    groups = probe.units('tifa',cvs)
    found = run(pcm, groups)
    offsets = np.cumsum([0]+list(map(len,groups)))
    return [(found[i][0],found[j-1][1]) for i,j in zip(offsets,offsets[1:])]


def refine(run, pcm, cvs, lines, spans):
    plan = fence(pcm,lines,spans)
    if plan is None:
        return spans
    cut, a, b = plan
    first = run_tifa(run,pcm[:32*a],cvs[:cut])
    second = run_tifa(run,pcm[32*b:],cvs[cut:])
    return first + [(x+b,y+b) for x,y in second]


def paired(output):
    return {kind: dict(n=len(pairs), changed=sum(a!=b for a,b in pairs),
                       worse=sum(sum(map(abs,a)) < sum(map(abs,b)) for a,b in pairs),
                       scores=[score.describe(v for pair in pairs for v in pair[i]) for i in (0,1)])
            for kind,pairs in output.items()}


def stems(root, worker):
    """Clean reference vs additive backing; not a trained separator."""
    from fixtures import effects
    summary, cases = score.read(root/'tifa-panel.log')
    if summary['engine'] != 'tifa':
        raise ValueError('expected a TIFA run')
    output = defaultdict(list)
    with probe.engine('tifa',root,worker) as run:
        for key in probe.panel(root/'private'):
            source, _, mode = key.stem.split('-')
            if source == 'human' or mode not in ('solo','fast','high','low'):
                continue
            reference = json.loads(key.read_text())
            case = cases[key.stem]
            if reference['sha256'] != case['sha256']:
                raise ValueError('mixed source mismatch')
            clean = probe.check(key.with_suffix('.s16'),reference['sha256']).read_bytes()
            mixed = effects('backing',np.frombuffer(clean,'<i2').astype(float))
            rows = reference['rows']
            spans = run_tifa(run,mixed,[r[0] for r in rows])
            if len(spans) != len(rows):
                raise ValueError('missing boundaries')
            before = [a-r[1] for (a,_),r in zip(spans,rows)]
            after = [v for u,e,v in score.edges(rows,case) if u=='mora' and e=='start']
            output[source].append((before,after))
    return paired(output)


def gaps(root, worker):
    output = defaultdict(list)
    with probe.engine('tifa', root, worker) as run:
        for key in probe.panel(root/'private'):
            if key.stem.startswith('human-'):
                continue
            ref = json.loads(key.read_text())
            pcm = probe.check(key.with_suffix('.s16'),ref['sha256']).read_bytes()
            rows = ref['rows']
            cvs = [row[0] for row in rows]
            # Grouping by the original prompt. Do not send score times into refine().
            lines = [row[3] for row in rows]
            mode = key.stem.split('-')[-1]
            if mode == 'break':
                groups = [('observed', None)]
            elif mode in ('solo','fast','high','low'):
                # Inter-line and adversarial intra-line controls. Same source audio.
                cut = 9*(1+int(key.stem.split('-')[1])%3)
                groups = [('between',cut),('within',cut-1)]
            else:
                continue
            for category, cut in groups:
                starts = [row[1] for row in rows]
                signal = pcm
                if cut is not None:
                    tick = round((rows[cut-1][2] + rows[cut][1])*8)
                    signal = pcm[:2*tick] + bytes(80000) + pcm[2*tick:]
                    starts = [v + (2500 if i >= cut else 0) for i,v in enumerate(starts)]
                original = run_tifa(run,signal,cvs)
                after = refine(run,signal,cvs,lines,original)
                old = [a-b for (a,_),b in zip(original,starts)]
                new = [a-b for (a,_),b in zip(after,starts)]
                output[category].append((old,new))
    return paired(output)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root',type=Path)
    parser.add_argument('--worker',type=Path)
    parser.add_argument('--ctc-log',type=Path)
    parser.add_argument('--stems',action='store_true')
    opts = parser.parse_args()
    if bool(opts.worker) == bool(opts.ctc_log) or opts.stems and not opts.worker:
        parser.error('choose a worker or a completed CTC log')
    evaluate = stems if opts.stems else gaps
    print(json.dumps(evaluate(opts.root,opts.worker) if opts.worker else calibrate(opts.ctc_log,opts.root)))
