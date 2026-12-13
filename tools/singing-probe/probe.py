#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Offline known-pronunciation Japanese alignment. Never decode unprompted text."""
import argparse
import contextlib
import hashlib
import json
from pathlib import Path
import resource
import sys
import time
import zipfile
import numpy as np

from fixtures import CV, MODES, cpu

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / 'tifa-boundaries'))
import long_song

MODELS = {
    'romaji': ('model_onnx.zip', '8aa7e5c6f66cbe00018a33717531bd7f14e096fb6a7f0fcaf4e7c21623e62166'),
    'hubert': ('hubert-ja.onnx', '0151f5bd899a86aab0d34c06dba74689e60a95e6dce0a6642b6c005b74aef630'),
    'mms': ('mms.onnx', 'bef3271b8f4496fd173da1d2392c4bc7d496e0245cf1e8700481f812795b4abe'),
    'w2v': ('w2v/model.onnx', 'f8f99fbd8c598fc2dbba0f52c0afb952053afee0774596f5a194243f79354b4b'),
    'tifa': ('tifa-export.zip', '0081418f92cf4229bb77e3dcba36ea593c721c05f769701811d56a33e763ef15'),
}
HUBERT = 'PAD UNK SOS EOS a i u e o I U k g s z t d n h b p m y r w f j v N cl sh ch ts ky gy hy by py my ny ry fy ty dy kw gw pau sil'.split()
MMS = "PAD UNK SOS EOS a i e n o u t s r m k l d g h y b p w c v j z f ' q x".split()
BASIC = 'あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわがぎぐげござじずぜぞだでどばびぶべぼぱぴぷぺぽ'
KANA = dict(zip(CV[:len(BASIC)], BASIC))
for prefix, base in zip(('ky','sh','ch','j','ny','py','ry','ty'), 'きしちじにぴりち'):
    for v, suffix in zip('auo','ゃゅょ'):
        KANA[prefix + v] = base + suffix
KANA.update(N='ん', cl='っ')


def check(path, digest):
    with path.open('rb') as f:
        if hashlib.file_digest(f, 'sha256').hexdigest() != digest:
            raise ValueError('unexpected model')
    return path


def ctc(logits, target):
    """Constrained Viterbi. Equal consecutive tokens must be separated by blank."""
    x = np.asarray(logits, dtype=np.float32)
    if (x.ndim != 2 or not np.isfinite(x).all() or not target or
            min(target) < 1 or max(target) >= x.shape[1]):
        raise ValueError('invalid scores or target')
    n = 1 + 2*len(target)
    path = np.zeros(n, dtype=np.int32)
    path[1::2] = target
    can_skip = np.zeros(n, bool)
    can_skip[3::2] = np.diff(target) != 0
    scores = np.full(n, -np.inf)
    scores[0] = 0
    steps = np.full((3,n), -np.inf)
    back = np.empty((len(x),n), dtype=np.uint8)
    for i, frame in enumerate(x):
        steps[0] = scores
        steps[1,1:] = scores[:-1]
        steps[2,2:] = scores[:-2]
        steps[2,~can_skip] = -np.inf
        scores = steps.max(axis=0) + frame[path]
        back[i] = steps.argmax(axis=0)
    state = n - 2 + int(scores[-1] > scores[-2])
    if not np.isfinite(scores[state]):
        raise ValueError('too few frames')
    ticks = np.zeros(len(x), dtype=int)
    for i in reversed(range(len(x))):
        ticks[i] = state
        state -= int(back[i, state])
    starts = np.searchsorted(ticks, np.arange(1,n,2))
    ends = np.searchsorted(ticks, np.arange(2,n,2))
    if state != 0 or np.any(starts >= ends):
        raise ValueError('invalid path')
    # Use raw CTC occupancy; a blank is NOT evidence of a note ending.
    return list(zip((20*starts).tolist(), (20*ends).tolist()))


def phones(cv):
    return [cv] if len(cv) == 1 or cv == 'cl' else [cv[:-1], cv[-1]]


def units(name, cvs):
    if name in ('hubert','tifa'):
        return [phones(cv) for cv in cvs]
    if name == 'romaji':
        return [[cv] for cv in cvs]
    if name == 'w2v':
        return [list(KANA[cv].translate(str.maketrans('ゅぴぺぞぷ','ゆひへそふ'))) for cv in cvs]
    if name != 'mms':
        raise ValueError('unknown engine')
    rows = []
    for i, cv in enumerate(cvs):
        if cv == 'cl':
            following = cvs[i+1][:1] if i+1 < len(cvs) else ''
            if not following:
                raise ValueError('no geminate onset')
            cv = 't' if following == 'c' else following
        rows.append(list(cv.lower()))
    return rows


def features(clip):
    # Same mel scale, sample variance, pre-emphasis and 2-frame stack as ai/src/sound.rs.
    x = np.lib.stride_tricks.sliding_window_view(clip, 400)[::160].astype(float)
    x -= x.mean(axis=1, keepdims=True)
    x -= .97 * np.column_stack((x[:, 0], x[:, :-1]))
    power = abs(np.fft.rfft(x * np.hanning(400)**.85, n=512))**2
    bins = np.log1p(np.arange(257) * (16000/512/700))
    low = np.log1p(20/700)
    freq = (bins-low) * 81 / (bins[-1]-low)
    weights = np.maximum(0, 1-abs(freq[:,None] - np.arange(1,81)))
    y = np.log(np.maximum(power @ weights, np.finfo(np.float32).eps))
    y = (y-y.mean(axis=0))/np.sqrt(y.var(axis=0, ddof=1)+1e-7)
    return y[:len(y)//2*2].reshape(1,-1,160).astype(np.float32)


def ort_model(name, path):
    if name == 'romaji':
        import onnx
        with zipfile.ZipFile(path) as z:
            vocab = json.loads(z.read('phoneme_vocab.json'))
            model = onnx.load_model_from_string(z.read('model.onnx'))
        final = model.graph.node[-1]
        if final.op_type != 'ArgMax' or list(final.output) != ['pred_ids']:
            raise ValueError('unexpected ONNX graph')
        before = next(v for v in model.graph.value_info if v.name == final.input[0])
        # Keep both outputs, check frame-by-frame equivalence; never export a modified model.
        model.graph.output.append(before)
        session = cpu(model.SerializeToString())
    elif name == 'w2v':
        check(path.with_suffix('.onnx.data'),
              '2dd380bb6ddaa5581804d18c6da949107f4bf8c12f677c232b02bdd75fb29331')
        letters = (HERE.parents[1]/'ai/data/letters.txt').read_text().splitlines()[-1]
        vocab = {c: i for i,c in enumerate(letters,3)}
        session = cpu(str(path))
    else:
        vocab = {c: i for i,c in enumerate(HUBERT if name == 'hubert' else MMS)}
        session = cpu(path.read_bytes())
    return session, vocab


@contextlib.contextmanager
def engine(name, root, worker):
    filename, pin = MODELS[name]
    path = check(root / filename, pin)
    if name == 'tifa':
        with long_song.session(worker, path, threads=1) as (run, _):
            def infer(pcm, parts):
                return [(a,b) for a,b,_ in run(pcm, ['ja/'+p for row in parts for p in row])]
            yield infer
        return
    session, vocab = ort_model(name, path)

    def infer(pcm, parts):
        ids = [vocab[p] for row in parts for p in row]
        x = np.frombuffer(pcm, '<i2')
        data = x.astype(np.float32).reshape(1,-1)/32768
        if name == 'mms':
            data = (data-data.mean()) / np.sqrt(data.var()+1e-7)
        feeds = {'input_features': features(x)} if name=='w2v' else {'input_values': data}
        for param in session.get_inputs():
            if param.name == 'attention_mask':
                feeds[param.name] = np.ones_like(data, dtype=np.int64)
        outputs = session.run(None, feeds)
        if name == 'romaji' and not np.array_equal(outputs[1].argmax(-1), outputs[0]):
            raise ValueError('ArgMax mismatch')
        return ctc(outputs[-1][0], ids)
    yield infer


def panel(folder):
    # One shortest continuous excerpt per human song, chosen before inference.
    # Two sets of eight fixed scores, with the same settings for each source.
    for index in range(8):
        for source in ('cv','ds'):
            yield folder / ('%s-%02d-%s.json' % (source,index,MODES[index]))
    human = sorted(folder.glob('human-*.json'))
    for song in sorted({path.stem.split('-')[1] for path in human}):
        yield min((p for p in human if p.name.startswith('human-'+song+'-')),
                  key=lambda p: p.with_suffix('.s16').stat().st_size)
    for index in range(8,16):
        for source in ('cv','ds'):
            yield folder / ('%s-%02d-%s.json' % (source,index,MODES[index-8]))


def run(name, root, worker, count, all_human=False):
    started = time.monotonic()
    with engine(name, root, worker) as infer:
        load = time.monotonic()-started
        paths = sorted((root/'private').glob('human-*.json')) if all_human else panel(root/'private')
        for idx, path in enumerate(paths):
            if idx == count:
                break
            if not path.exists():
                print(json.dumps(dict(engine=name, key=path.stem, failed='missing-fixture')), flush=True)
                continue
            case = json.loads(path.read_text())
            pcm = check(path.with_suffix('.s16'), case['sha256']).read_bytes()
            rows = case['rows']
            parts = units(name, [r[0] for r in rows])
            report = dict(key=path.stem, engine=name, load=load, sha256=case['sha256'],
                          duration=len(pcm)/32000, ref_count=len(rows))
            try:
                start = time.monotonic()
                spans = infer(pcm, parts)
                report.update(seconds=time.monotonic()-start)
                if not len(spans) == sum(map(len,parts)):
                    raise ValueError('incomplete output')
                report['offsets'] = np.cumsum([0]+list(map(len,parts))).tolist()
                report['spans'] = spans
            except (KeyError, ValueError, RuntimeError) as e:
                report['failed'] = type(e).__name__
            print(json.dumps(report),flush=True)
    print(json.dumps(dict(engine=name, cases_end=True, rss_kib=resource.getrusage(
          resource.RUSAGE_CHILDREN if name == 'tifa' else resource.RUSAGE_SELF).ru_maxrss)))


if __name__ == '__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('root', type=Path)
    cli.add_argument('engine', choices=MODELS)
    cli.add_argument('--worker', type=Path)
    cli.add_argument('--count', type=int, default=-1)
    cli.add_argument('--all-human', action='store_true', help='run every NIT clip, not the panel')
    args = cli.parse_args()
    if args.engine == 'tifa' and not args.worker:
        cli.error('TIFA requires --worker')
    run(args.engine, args.root, args.worker, args.count, args.all_human)
