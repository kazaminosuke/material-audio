#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Offline two-model experiment on independently labelled manifests, not an app fallback."""

import argparse
import json
from pathlib import Path
import sys

from benchmark_lyrics import errors, infer, measure


# Fixed before testing. Never rank raw confidence from different models.
AGREE_MS = 150
MUSIC = "w2v-bert-lyrics"
PARTNERS = ("hubert-ja", "wav2vec2-en-960h")


def consensus(left, right, known):
    """No reference times enter the estimator. Refusals keep the original or abstain."""
    if len(left) != len(right) or (known is not None and len(known) != len(left)):
        raise ValueError("unpaired predictions")
    for index, (a, b) in enumerate(zip(left, right)):
        if (a["heard"] and b["heard"] and abs(a["start"] - b["start"]) <= AGREE_MS):
            yield True, (a["start"] + b["start"] + 1) // 2
        else:
            yield False, None if known is None else known[index]


def evaluate(lines, left, right, correction):
    """Compare on the same accepted subset AND indicate how much was skipped."""
    if not lines or len(lines) != len(left):
        raise ValueError("missing reference labels")
    known = [line["known_ms"] for line in lines] if correction else None
    output = list(consensus(left, right, known))
    reference = [line["start_ms"] for line in lines]
    accepted = [i for i, (ok, _) in enumerate(output) if ok]
    covered = [i for i, (_, start) in enumerate(output) if start is not None]
    predicted = [start for _, start in output]
    comparisons = {}
    for tag, starts in (("music", [row["start"] for row in left]),
                        ("partner", [row["start"] for row in right]),
                        ("pair", predicted)):
        comparisons[tag] = errors([starts[i] - reference[i] for i in accepted], len(accepted))
    return dict(accepted=len(accepted), retained=len(output) - len(accepted) if correction else 0,
                output=errors([predicted[i] - reference[i] for i in covered], len(reference)),
                accepted_only=comparisons)


def trial(helper, models, pcm, lines, threads, correction, timeout):
    """Sequential cold trials. Only summary statistics leave this function."""
    if (list(models)[:1] != [MUSIC] or len(models) != 2 or list(models)[1] not in PARTNERS
            or len(pcm) % 2 or not 32_000 <= len(pcm) <= 900 * 32_000 or not lines):
        raise ValueError("expected two compatible models and a labelled clip")
    payload = dict(id=1, job="timing", device="cpu", threads=threads, samples=len(pcm) // 2,
                   lines=[line["text"] for line in lines])
    if correction:
        payload["known"] = [line["known_ms"] for line in lines]
    results, predictions = {}, []
    for name, path in models.items():
        request = dict(payload, modelId=name, model=str(path))
        reply, seconds, rss = infer(helper, json.dumps(request).encode() + b"\n" + pcm, timeout)
        report = dict(seconds=seconds, peak_rss_kib=rss, model_bytes=path.stat().st_size)
        result = reply.get("result")
        if not result:
            report["status"] = "failed"
        elif correction and not result["anchored"]:
            report["status"] = "rejected"
        else:
            report.update(status="ok", confidence=round(result["confidence"], 4),
                          **measure(lines, result["lines"], correction))
            predictions.append(result["lines"])
        results[name] = report
    elapsed = round(sum(row["seconds"] for row in results.values()), 3)
    if len(predictions) == 2:
        pair = dict(status="ok", seconds=elapsed,
                    **evaluate(lines, predictions[0], predictions[1], correction))
    else:
        pair = dict(status="incomplete", seconds=elapsed, accepted=0)
    return dict(threads=threads, audio_ms=len(pcm)//32, line_count=len(lines),
                mode="correct" if correction else "generate", models=results, pair=pair)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("helper", type=Path)
    parser.add_argument("manifest", help="labelled benchmark_lyrics.py manifest or '-' for stdin")
    parser.add_argument("--music", type=Path, required=True)
    parser.add_argument("--partner", choices=PARTNERS, required=True)
    parser.add_argument("--partner-file", type=Path, required=True)
    parser.add_argument("--threads", type=int, choices=range(1, 5), default=1)
    parser.add_argument("--timeout", type=int, default=300)
    args = parser.parse_args()
    source = Path(args.manifest)
    entries = json.loads(source.read_text()) if args.manifest != "-" else json.load(sys.stdin)
    models = {MUSIC: args.music, args.partner: args.partner_file}
    for index, entry in enumerate(entries, 1):
        path = source.parent / entry["pcm"]
        if path.stat().st_size > 900 * 32_000:
            parser.error("clip exceeds 15 minutes")
        pcm, lines = path.read_bytes(), entry["lines"]
        for correct in (False, True):
            if correct and not all("known_ms" in line for line in lines):
                continue
            result = trial(args.helper.resolve(), models, pcm, lines, args.threads, correct, args.timeout)
            print(json.dumps({"case": index, **result}, allow_nan=False), flush=True)


if __name__ == "__main__":
    main()
