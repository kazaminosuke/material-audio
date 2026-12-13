#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Private Japanese singing fixtures. No network, embedded recordings or model weights."""
import argparse
import hashlib
import io
import json
import math
import os
from pathlib import Path
import tarfile
import wave
import zipfile

import numpy as np
from scipy.signal import resample_poly

os.environ["ORT_DISABLE_TELEMETRY"] = "1"

PINS = {
    'UTAU.zip': '863a5f2e4d03d7ba8139f5bbc219a39cc37e5a0bebb72378a56afae4121e7e30',
    'DiffSinger.zip': '3fed3be7766f8f5c87be031fa808f74b7fdfa87a5db5fc3577839dcb84668ef8',
    'nit.tar.bz2': '5bbcc1c8046c940b2f231b9fc991ae9d8a77a92533c5b453fd1dcdfdf4377f89',
}
# Non-lexical CV sequences: no commercial melody, artist lyrics or playback data.
CV = 'a i u e o ka ki ku ke ko sa shi su se so ta chi tsu te to na ni nu ne no ha hi fu he ho ma mi mu me mo ya yu yo ra ri ru re ro wa ga gi gu ge go za ji zu ze zo da de do ba bi bu be bo pa pi pu pe po kya kyu kyo sha shu sho cha chu cho ja ju jo'.split()
MODES = ('solo', 'fast', 'high', 'low', 'backing', 'harmony', 'effect', 'break')
FPS = 44100 / 512


def verified(path):
    with path.open('rb') as f:
        if hashlib.file_digest(f, 'sha256').hexdigest() != PINS[path.name]:
            raise ValueError('wrong source archive')
    return path


def cpu(graph):
    import onnxruntime as ort
    ort.disable_telemetry_events()
    options = ort.SessionOptions()
    options.intra_op_num_threads = options.inter_op_num_threads = 1
    options.log_severity_level = 3
    return ort.InferenceSession(graph, options, providers=['CPUExecutionProvider'])


def score(idx):
    rng = np.random.default_rng(20261214 + idx)
    mode = MODES[idx % len(MODES)]
    beat = {'fast': 13, 'high': 19, 'low': 33}.get(mode, 21)
    base = {'high': 72, 'low': 49}.get(mode, 60)
    notes = []
    t = 40
    for line in range(4):
        for i in range(9):
            cv = str(rng.choice(CV))
            n = int(beat + rng.integers(-2, 3) + (beat // 2 if i == 8 else 0))
            pitch = base + int(rng.choice([0, 2, 4, 5, 7]))
            notes.append((cv, t, n, pitch, line, i // 3))
            t += n
        t += 260 if line == 1 and mode == 'break' else 32
    return mode, notes, t


class DiffSinger:
    def __init__(self, root):
        # Use the voicebank as supplied: no source code import or tensor conversion.
        import onnxruntime as ort
        ort.disable_telemetry_events()
        ort.set_seed(20261214)
        with zipfile.ZipFile(verified(root / 'DiffSinger.zip')) as z:
            self.vocab = json.loads(z.read('Chiaki/files/phonemes.json'))
            self.embed = np.frombuffer(z.read('Chiaki/embeds/chiaki.emb'), '<f4')
            self.acoustic = cpu(z.read('Chiaki/files/acoustic.onnx'))
            self.vocoder = cpu(z.read('Chiaki/dsvocoder/chiaki_vocoder_2026.12.1.onnx'))

    def render(self, notes, frames):
        tokens, lengths, refs = [], [], []
        f0 = np.zeros((1, frames), np.float32)
        last = 0
        for cv, start, n, pitch, line, word in notes:
            if start > last:
                tokens.append('SP')
                lengths.append(start - last)
            onset = min(6, n // 3) if len(cv) > 1 else 0
            if onset:
                tokens.append('ja/' + cv[:-1])
                lengths.append(onset)
            tokens.append('ja/' + cv[-1])
            lengths.append(n - onset)
            t = np.arange(n) / FPS
            f0[0, start:start+n] = 440 * 2**((pitch - 69 + .16*np.sin(2*np.pi*5.5*t))/12)
            refs.append([cv, start, start + n, line, word, start + onset])
            last = start + n
        tokens.append('SP')
        lengths.append(frames - last)
        data = dict(tokens=np.array([[self.vocab[k] for k in tokens]], dtype='int64'),
                    languages=np.array([[0 if k == 'SP' else 7 for k in tokens]], dtype='int64'),
                    durations=np.array([lengths], dtype='int64'), f0=f0, tension=np.zeros_like(f0),
                    breathiness=np.full_like(f0, -35), gender=np.zeros_like(f0),
                    velocity=np.ones_like(f0), spk_embed=np.broadcast_to(self.embed, (1, frames, 384)).copy(),
                    depth=np.array(.3, np.float32), steps=np.array(20, np.int64))
        mel, = self.acoustic.run(None, data)
        wav, = self.vocoder.run(None, {'mel': mel, 'f0': f0})
        if wav.size != frames * 512:
            raise ValueError('bad synthesized length')
        return resample_poly(wav[0], 160, 441), refs


class CVBank:
    def __init__(self, root):
        self.parts = {}
        with zipfile.ZipFile(verified(root / 'UTAU.zip')) as z:
            for cv in CV:
                with wave.open(io.BytesIO(z.read('ChiakiCV_tandoku/' + cv + '.wav'))) as w:
                    assert w.getnchannels() == 1 and w.getsampwidth() == 2 and w.getframerate() == 44100
                    src = np.frombuffer(w.readframes(w.getnframes()), '<i2').astype(float)
                a = max(0, int(np.flatnonzero(abs(src) > abs(src).max() * .025)[0]) - 60)
                self.parts[cv] = src[a:] / abs(src).max()

    def render(self, notes, frames):
        refs = []
        data = np.zeros(round(frames / FPS * 16000))
        for cv, start, n, pitch, line, word in notes:
            left, right = (round(t / FPS * 16000) for t in (start, start + n))
            length = right - left
            rate = round(44100 * 2**((pitch - 60) / 12))
            src = resample_poly(self.parts[cv][:math.ceil(rate * length / 16000) + 128],
                                160, round(rate / 100))[:length]
            if len(src) != length:
                raise ValueError('short CV')
            src[:48] *= np.linspace(0, 1, 48)
            src[-128:] *= np.linspace(1, 0, 128)
            data[left:right] = src
            refs.append([cv, start, start + n, line, word, None])
        return data, refs


def effects(mode, data):
    if not np.isfinite(data).all() or np.max(abs(data)) < 1e-5:
        raise ValueError('invalid synthesis')
    data /= np.max(abs(data))
    t = np.arange(len(data)) / 16000
    if mode == 'backing':
        backing = np.tanh(2 * np.sin(2*np.pi*110*t) + np.sin(2*np.pi*165*t))
        backing += np.sin(2*np.pi*48*t) * np.exp(-20*(t % .5))
        data += backing * np.std(data) / np.std(backing)
    elif mode == 'harmony':
        # Add a delayed copy at a perfect fifth, resetting the phase every 50 ms.
        shift = np.arange(len(data)) - 496
        source = shift // 800 * 800 + (shift % 800) * 3 // 2
        data += .48 * np.where(shift < 0, 0, data[source.clip(0, len(data)-1)])
    elif mode == 'effect':
        data = np.tanh(4 * data)
        data[1920:] += .45 * data[:-1920].copy()
    return np.rint(data / np.max(abs(data)) * 28000).astype('<i2').tobytes()


def emit(out, key, audio, rows):
    blob = hashlib.sha256(audio).hexdigest()
    (out / (key+'.s16')).write_bytes(audio)
    (out / (key+'.json')).write_text(json.dumps(dict(sha256=blob, rows=rows)))
    print(key, len(audio)/32000, blob[:12], flush=True)


def human(root, out):
    # Use all NIT-SONG070 F001 recordings. Split in pauses to fit a 30 s worker;
    # do not provide any pause labels or times to the aligners.
    labels = {}
    with tarfile.open(verified(root / 'nit.tar.bz2'), 'r|bz2') as archive:
        for member in archive:
            if not member.isfile():
                continue
            if '/labels/mono/' in member.name and member.name.endswith('.lab'):
                label = archive.extractfile(member).read().decode().splitlines()
                labels[Path(member.name).stem] = [s.split() for s in label if s.strip()]
            if '/data/raw/' not in member.name or not member.name.endswith('.raw'):
                continue
            tag = Path(member.name).stem
            pcm = np.frombuffer(archive.extractfile(member).read(), '<i2').astype(float)
            pcm = np.rint(resample_poly(pcm, 1, 3)).clip(-32768, 32767).astype('<i2')
            rows = []
            onset = None
            line = 0
            for a, b, token in labels[tag]:
                a, b = int(a)/10000, int(b)/10000
                if token in ('pau', 'br', 'sil'):
                    if onset:
                        raise ValueError('unpaired onset')
                    line += 1
                elif token in ('a', 'i', 'u', 'e', 'o', 'cl', 'N'):
                    rows.append([onset[0]+token if onset else token, onset[1] if onset else a,
                                 b, line, None, a])
                    onset = None
                elif onset is None:
                    onset = (token, a)
                else:
                    raise ValueError('unexpected consonant group')
            if onset or not rows:
                raise ValueError('invalid pronunciation')
            left = 0
            part = 0
            while rows:
                stop = len(rows)
                right = len(pcm)
                if right - left > 480000:
                    # No dropped syllables. Fallback to a mora boundary if needed.
                    places = [(i, round((prev[2]+cur[1])*8)) for i, (prev, cur) in
                              enumerate(zip(rows, rows[1:]), 1)
                              if left + 160000 < (prev[2]+cur[1])*8 < left + 464000]
                    if not places:
                        raise ValueError('cannot segment')
                    stop, right = next(((i, t) for i, t in reversed(places)
                                        if rows[i-1][3] != rows[i][3]), places[-1])
                local = [[c, a-left/16, b-left/16, l, w, v-left/16]
                         for c, a, b, l, w, v in rows[:stop]]
                emit(out, 'human-'+tag[-3:]+'-%02d' % part, pcm[left:right].tobytes(), local)
                left = right
                part += 1
                rows = rows[stop:]


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('root', type=Path)
    p.add_argument('source', choices=['cv', 'ds', 'human'])
    p.add_argument('--count', type=int, default=16, choices=range(1, 65))
    args = p.parse_args()
    folder = args.root / 'private'
    folder.mkdir(exist_ok=True, mode=0o700)
    if args.source == 'human':
        human(args.root, folder)
    else:
        singer = (CVBank if args.source == 'cv' else DiffSinger)(args.root)
        for i in range(args.count):
            mode, notes, frames = score(i)
            pcm, refs = singer.render(notes, frames)
            for row in refs:
                for k in [1, 2, 5]:
                    if row[k] is not None:
                        row[k] *= 1000 / FPS
            emit(folder, '%s-%02d-%s' % (args.source, i, mode), effects(mode, pcm), refs)
