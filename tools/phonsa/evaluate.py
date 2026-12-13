# SPDX-License-Identifier: GPL-3.0-or-later
"""Benchmark Phonsa alignment locally; no default graph download or network."""

import argparse
import hashlib
import json
from pathlib import Path
import resource
import sys
import time

import numpy as np

from align import Encoder, align, MAX_SAMPLES

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from benchmark_boundaries import boundaries, summaries


# Deliberately restricted to the kana score subset. These are supplied
# readings; do not guess kanji, ambiguous particles or out-of-set phones.
KANA = {k: ([c] if c else []) + [v] for c, row in (
    ("", "あいうえお"), ("k", "かきくけこ"), ("g", "がぎぐげご"),
    ("s", "さしすせそ"), ("z", "ざじずぜぞ"), ("t", "たちつてと"),
    ("d", "だぢづでど"), ("n", "なにぬねの"), ("h", "はひふへほ"),
    ("b", "ばびぶべぼ"), ("p", "ぱぴぷぺぽ"), ("m", "まみむめも"),
    ("r", "らりるれろ"),
) for k, v in zip(row, "aiueo", strict=True)}
KANA.update({"し": ["sh", "i"], "じ": ["j", "i"], "ち": ["ch", "i"], "つ": ["ts", "u"],
             "ぢ": ["j", "i"], "づ": ["z", "u"], "ふ": ["f", "u"], "や": ["y", "a"],
             "ゆ": ["y", "u"], "よ": ["y", "o"], "わ": ["w", "a"], "を": ["o"],
             "ん": ["N"], "っ": ["cl"]})


def kana_group(mora):
    base = mora.rstrip("ー")
    if len(base) == 1:
        return KANA[base]
    if base in {"てぃ", "でぃ"}:
        return [KANA[base[0]][0], "i"]
    if len(base) == 2 and base[0] in "ふう" and base[1] in "ぁぃぇぉ":
        return ["f" if base[0] == "ふ" else "w", dict(zip("ぁぃぇぉ", "aieo"))[base[1]]]
    if len(base) == 2 and base[0] in "きぎしじちにひびぴみり" and base[1] in "ゃゅょぇ":
        c = KANA[base[0]][0]
        return [c if c in {"sh", "j", "ch"} else c+"y", dict(zip("ゃゅょぇ", "auoe"))[base[1]]]
    raise ValueError("Unsupported contracted syllable")


def reading(text, phones=None):
    """Return (UTF-16 position, length, phones) tuples without inspecting times."""
    if not 0 < len(text) <= 4096:
        raise ValueError("Empty or oversize reading")
    spans = []
    for pos, ch in enumerate(text):
        if ch.isspace():
            continue
        if spans and ch in "ーゃゅょぁぃぅぇぉ":
            if pos != sum(spans[-1][:2]):
                raise ValueError("Isolated modifier")
            spans[-1][1] += 1
        else:
            if ch not in KANA:
                raise ValueError("Outside CV subset")
            spans.append([pos, 1, KANA[ch]])
    if not spans:
        raise ValueError("Empty line")
    if phones is None:
        for span in spans:
            at, length, _ = span
            span[2] = kana_group(text[at:at+length])
    else:
        # Manual phoneme strings are an oracle input; timing is not.
        start = 0
        n = 0
        for j, p in enumerate(phones):
            if p in ("a", "i", "u", "e", "o", "I", "U", "O", "N", "cl"):
                if n >= len(spans):
                    raise ValueError("Extra phones")
                spans[n][2] = [q.lower() if q != "N" else q for q in phones[start:j+1]]
                start = j+1
                n += 1
        if start != len(phones) or n != len(spans):
            raise ValueError("Missing phones")
    return spans


def predict(encoder, pcm, texts, phones):
    lines = [reading(text, ph) for text, ph in zip(texts, phones, strict=True)]
    groups = [m[2] for row in lines for m in row]
    audio = np.frombuffer(pcm, dtype="<i2").astype(np.float32) / 32768
    limit = len(pcm) // 32
    results = iter(align(encoder(audio), groups))
    out = []
    for tokens, labels in zip(lines, phones, strict=True):
        words = []
        aligned = []
        for at, length, group in tokens:
            block = [(a, min(b, limit)) for a, b in next(results)]
            if any(a >= b for a, b in block):
                raise ValueError("Inverted timing")
            words.append(dict(at=at, length=length, start=block[0][0], end=block[-1][1]))
            if labels is not None:
                for a, b in block:
                    j = len(aligned)
                    aligned.append(dict(index=j, phone=labels[j], start=a, end=b))
        out.append(dict(heard=True, start=words[0]["start"], end=words[-1]["end"],
                        words=words, phones=aligned))
    return out


def evaluate(encoder, manifest, index, oracle=False):
    if not 0 <= index < 10000 or manifest.stat().st_size > 16_000_000:
        raise ValueError("Manifest out of bounds")
    item = json.loads(manifest.read_text())[index]
    path = manifest.parent / item["pcm"]
    if (path.resolve().parent != manifest.parent.resolve() or path.suffix != ".s16"
            or not 640 <= path.stat().st_size <= MAX_SAMPLES * 2):
        raise ValueError("PCM out of bounds")
    pcm = path.read_bytes()
    refs = item["lines"]
    texts = [line["text"] for line in refs]
    phones = [[p["phone"] for p in line["phones"]] if oracle else None for line in refs]
    t0, c0 = time.monotonic(), time.process_time()
    predictions = predict(encoder, pcm, texts, phones)
    elapsed, cpu = time.monotonic()-t0, time.process_time()-c0
    return dict(index=index, oracle=oracle, pcm_sha=hashlib.sha256(pcm).hexdigest(),
                seconds=elapsed, cpu_seconds=cpu, peak_kib=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
                rtf=elapsed*32000/len(pcm), predicted=predictions, duration_ms=len(pcm)/32,
                metrics=summaries(boundaries(refs, predictions)))


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("model", type=Path)
    p.add_argument("manifest", type=Path)
    p.add_argument("indices", nargs="+", type=int)
    p.add_argument("--oracle", action="store_true", help="Use given phone strings; never use reference times")
    args = p.parse_args()
    before = time.monotonic()
    model = Encoder(args.model)
    print(json.dumps({"load_seconds": time.monotonic()-before}))
    for i in args.indices:
        result = evaluate(model, args.manifest, i, args.oracle)
        del result["predicted"], result["pcm_sha"]
        print(json.dumps(result, allow_nan=False))
