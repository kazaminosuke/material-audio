#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Offline comparison only. Read timing text, not the reference times, to align a clip."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import time
import zipfile


def dictionary(archive, member, length, digest):
    with zipfile.ZipFile(archive) as z:
        info = z.getinfo(member)
        if info.file_size != length:
            raise ValueError("dictionary-size")
        raw = z.read(info)
    if hashlib.sha256(raw).hexdigest() != digest:
        raise ValueError("dictionary-checksum")
    return dict(row.split("\t", 1) for row in raw.decode("utf-8-sig").splitlines() if "\t" in row)


def load_dictionaries(directory):
    ja = dictionary(directory / "tifa-export.zip", "TIFA_model/TIFA-1.0-ST/ja-hira-假名.txt",
                    4963, "fd0fae4354a3b36fd7691ec46ab1d95247cb52d93c60dad46df582eee3588e44")
    en = dictionary(directory / "tifa-source.zip", "TIFA-1.0-ST/dictionaries/ds_cmudict-07b.txt",
                    3370331, "6604680f94ad57fcdbdc359d867e9f8d2267965f8793bcdbfbbc135c54c49903")
    return ja, en


def utf16(text):
    return len(text.encode("utf-16-le")) // 2


def prepare(texts, ja, en):
    """Return model inputs and token ranges. No label time or reference phoneme is read."""
    phones, groups = [], []
    for text in texts:
        start = len(phones)
        words, morae = [], []
        for part in re.finditer(r"[A-Za-z]+(?:['’][A-Za-z]+)*|[ぁ-ゖー]+|[^\s]", text):
            value = part.group()
            at = utf16(text[:part.start()])
            left = len(phones)
            if value[0].isascii() and value[0].isalpha():
                pronunciation = en.get(value.lower().replace("’", "'"))
                if not pronunciation:
                    raise ValueError("unknown-english-word")
                phones.extend("en/" + symbol for symbol in pronunciation.split())
            elif "ぁ" <= value[0] <= "ゖ":
                i = 0
                while i < len(value):
                    j = i + 1
                    if j < len(value) and value[j] in "ぁぃぅぇぉゃゅょゎ":
                        j += 1
                    pronunciation = ja.get(value[i:j])
                    if not pronunciation:
                        raise ValueError("unknown-kana")
                    first = len(phones)
                    phones.extend(pronunciation.split())
                    while j < len(value) and value[j] == "ー":
                        j += 1
                    morae.append((at + i, j - i, first, len(phones)))
                    i = j
            elif value in ".,!?;:()\"「」！？。、…-":
                continue
            else:
                raise ValueError("unsupported-text")
            words.append((at, utf16(value), left, len(phones)))
        if len(phones) == start:
            raise ValueError("empty-line")
        groups.append((start, len(phones), words, morae))
    if not 1 <= len(phones) <= 512:
        raise ValueError("phone-count")
    return phones, groups


def project(spans, groups):
    def entries(regions):
        return [dict(at=at, length=length, start=spans[first][0], end=spans[last - 1][1])
                for at, length, first, last in regions]
    return [dict(start=spans[first][0], end=spans[last - 1][1], heard=True,
                 words=entries(words), morae=entries(morae))
            for first, last, words, morae in groups]


def command(directory, probe, lyrics=False):
    # The child sees no network, session, actual sound card, user HOME or GPU.
    argv = ["bwrap", "--unshare-all", "--new-session", "--die-with-parent",
            "--ro-bind", "/usr", "/usr", "--symlink", "usr/lib", "/lib",
            "--symlink", "usr/lib", "/lib64", "--dev", "/dev", "--proc", "/proc",
            "--tmpfs", "/tmp", "--dir", "/model", "--clearenv",
            "--setenv", "PATH", "/usr/bin", "--setenv", "HOME", "/tmp"]
    for name in ("spectrogram.onnx", "vocabulary.json", "model.onnx"):
        argv.extend(["--ro-bind", str(directory / name), "/model/" + name])
    if lyrics:
        for name in ("ja.tsv", "en.tsv"):
            argv.extend(["--ro-bind", str(directory / name), "/model/" + name])
    argv.extend(["--ro-bind", str(probe.resolve()), "/probe", "--", "/probe"])
    return argv + (["--lyrics"] if lyrics else []) + ["/model"]


def native(directory, probe, pcm, lines):
    if len(pcm) % 2 or not 3200 <= len(pcm) <= 960000:
        raise ValueError("duration")
    request = dict(lines=[line["text"] for line in lines], samples=len(pcm) // 2)
    proc = subprocess.run(command(directory, probe, lyrics=True),
                          input=json.dumps(request, ensure_ascii=False).encode() + b"\n" + pcm,
                          capture_output=True, timeout=45, check=True)
    return json.loads(proc.stdout)["lines"]


def infer(directory, probe, pcm, lines, dictionaries):
    if len(pcm) % 2 or not 3200 <= len(pcm) <= 960000:
        raise ValueError("duration")
    phones, groups = prepare([line["text"] for line in lines], *dictionaries)
    raw = subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-threads", "1",
                          "-filter_threads", "1", "-f", "s16le", "-ac", "1", "-ar", "16000",
                          "-i", "pipe:0", "-ar", "48000", "-f", "s16le", "pipe:1"],
                         timeout=10, input=pcm, capture_output=True, check=True).stdout
    if len(raw) != len(pcm) * 3:
        raise ValueError("resample-length")
    start = time.monotonic()
    proc = subprocess.run(command(directory, probe),
                          input=json.dumps(dict(phones=phones, samples=len(raw) // 2)).encode() + b"\n" + raw,
                          capture_output=True, timeout=45, check=True)
    elapsed = time.monotonic() - start
    result = json.loads(proc.stdout)
    spans = result["spans"]
    if (len(spans) != len(phones) or any(not 0 <= s < e <= len(pcm) // 32 for s, e in spans)
            or any(e > s for (_, e), (s, _) in zip(spans, spans[1:]))):
        raise ValueError("bad-output")
    return project(spans, groups), elapsed, result['peak_kib']


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="Pinned ONNX files and both source archives")
    parser.add_argument("probe", type=Path)
    parser.add_argument("manifest", type=Path, help="Short 16 kHz mono S16LE files beside this manifest")
    parser.add_argument("--check-native", action="store_true", help="Compare the independent C++ text path")
    args = parser.parse_args()
    dictionaries = load_dictionaries(args.directory)
    failed = False
    for index, case in enumerate(json.loads(args.manifest.read_text())):
        path = args.manifest.parent / case["pcm"]
        if path.is_symlink() or path.resolve().parent != args.manifest.resolve().parent:
            raise ValueError("clip-outside-manifest")
        if path.stat().st_size > 960000:
            failed = True
            print(json.dumps(dict(index=index, status="duration")))
            continue
        pcm = path.read_bytes()
        try:
            predicted, seconds, rss = infer(args.directory, args.probe, pcm, case["lines"], dictionaries)
            if args.check_native and native(args.directory, args.probe, pcm, case["lines"]) != predicted:
                failed = True
                print(json.dumps(dict(index=index, status="native-mismatch")))
                continue
        except (ValueError, subprocess.SubprocessError):
            failed = True
            print(json.dumps(dict(index=index, status="not-aligned")))
            continue
        print(json.dumps(dict(index=index, status="ok", predicted=predicted, seconds=seconds,
                              rtf=seconds * 32000 / len(pcm), peak_kib=rss)))
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
