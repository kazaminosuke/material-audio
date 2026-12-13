#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""HubertFA: fixed-phone probe, with a separate adapter for text-only comparison."""
import argparse
import json
from pathlib import Path
import subprocess
import sys

# Use exactly the offline kana / English readings used in the short TIFA experiment.
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tifa-boundaries"))
import compare as lexicon


def prepare(texts, dictionaries):
    phones, groups = [], []
    for line in texts:
        names, [(first, after, words, morae)] = lexicon.prepare([line], *dictionaries)
        offset = len(phones)
        def shift(regions):
            return [(at, size, a + offset, b + offset) for at, size, a, b in regions]
        groups.append((first + offset, after + offset, shift(words), shift(morae)))
        phones.extend(names)
        if len(phones) > 2048:
            raise ValueError("phone-limit")
    if not phones:
        raise ValueError("empty")
    return phones, groups


def command(directory, probe, repeat):
    args = ["bwrap", "--unshare-all", "--new-session", "--die-with-parent",
            "--ro-bind", "/usr", "/usr", "--symlink", "usr/lib", "/lib",
            "--symlink", "usr/lib", "/lib64", "--dev", "/dev", "--proc", "/proc",
            "--tmpfs", "/tmp", "--dir", "/model", "--clearenv",
            "--setenv", "PATH", "/usr/bin", "--setenv", "HOME", "/tmp"]
    for name in ("hfa.onnx", "hfa-vocab.json"):
        path = directory / name
        if path.is_symlink() or not path.is_file():
            raise ValueError("missing-asset")
        args.extend(["--ro-bind", str(path.resolve()), "/model/" + name])
    args.extend(["--ro-bind", str(probe.resolve()), "/probe", "--", "/probe"])
    return args + (["--repeat"] if repeat else []) + ["/model"]


def infer(command_line, pcm, names):
    if not 3200 <= len(pcm) <= 9600000 or len(pcm) % 2:
        raise ValueError("duration")
    audio = subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-threads", "1",
                            "-filter_threads", "1", "-f", "s16le", "-ar", "16000", "-ac", "1",
                            "-i", "pipe:0", "-ar", "44100", "-f", "s16le", "pipe:1"],
                           input=pcm, timeout=15, capture_output=True, check=True).stdout
    if abs(len(audio) / 2 - len(pcm) * 441 / 320) > 1:
        raise ValueError("resample")
    header = json.dumps(dict(samples=len(audio) // 2, phones=names)).encode()
    packet = subprocess.run(command_line, timeout=240, input=header + b"\n" + audio,
                            capture_output=True, check=True)
    result = json.loads(packet.stdout)
    spans = result["spans"]
    if (len(names) != len(spans) or any(not 0 <= a < b <= len(pcm) // 32 for a, b in spans)
            or any(b > a for (_, b), (a, _) in zip(spans, spans[1:]))):
        raise ValueError("invalid-output")
    return result


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("directory", type=Path, help="Verified HFA graph and vocabulary")
    ap.add_argument("probe", type=Path)
    ap.add_argument("lexicons", type=Path, help="Pinned TIFA comparison archives")
    ap.add_argument("manifest", type=Path)
    ap.add_argument("--repeat", action="store_true", help="Also time a second run in the same session")
    args = ap.parse_args()
    cmd = command(args.directory, args.probe, args.repeat)
    dictionaries = lexicon.load_dictionaries(args.lexicons)
    failed = False
    for i, case in enumerate(json.loads(args.manifest.read_text(encoding="utf-8"))):
        try:
            path = args.manifest.parent / case["pcm"]
            if (path.is_symlink() or path.resolve().parent != args.manifest.resolve().parent
                    or not path.is_file() or path.stat().st_size > 9600000):
                raise ValueError("invalid-clip")
            names, groups = prepare([line["text"] for line in case["lines"]], dictionaries)
            data = infer(cmd, path.read_bytes(), names)
            print(json.dumps(dict(index=i, status="ok", predicted=lexicon.project(
                data.pop("spans"), groups), **data)), flush=True)
        except (OSError, ValueError, subprocess.SubprocessError):
            print(json.dumps(dict(index=i, status="not-aligned")), flush=True)
            failed = True
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
