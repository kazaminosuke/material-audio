#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Offline conversion of two checksum-pinned openvpi TIFA releases, without unpickling."""
import argparse
from collections import Counter
import hashlib
import io
import json
import math
import os
from pathlib import Path
import pickletools
import sys
from tempfile import TemporaryDirectory
import zipfile

import gguf
import numpy as np
import yaml

ARCHIVES = {
    "TIFA-1.0": (150808541, "36595b2746f0d1183346fd448c7b99df9d7c51fd403bc45025438c3ebf439396"),
    "TIFA-1.0-ST": (150789526, "6da6832cd2cb981aae1ccc2d9330f8f7c085ce7977d1eb13bff63531d038a88b"),
}
LAYOUT = "f474b78cb694d7e014d5da4d637201471f4081190cc9a5e47b86dc311eeeef51"
TYPES = ("F32", "F16", "Q8_0", "Q4_0")


def tensors(pt):
    # These two archives have the *same* reviewed 523 contiguous FloatStorages
    # and protocol-2 layout. genops only reads literals; nothing is invoked.
    layout = pt.read("model/data.pkl")
    if hashlib.sha256(layout).hexdigest() != LAYOUT or pt.read("model/byteorder") != b"little":
        raise ValueError("unknown checkpoint layout")
    out = {}
    stream = iter(pickletools.genops(layout))
    for op, arg, _ in stream:
        if op.name == "SETITEMS":
            break
        if op.name != "BINUNICODE" or not arg.startswith("model."):
            continue
        name = arg.removeprefix("model.")
        storage = None
        for op, arg, _ in stream:
            if op.name == "BINUNICODE" and arg.isdigit():
                storage = arg
            if op.name == "BINPERSID":
                break
        if storage != str(len(out)) or name in out or next(stream)[1] != 0:
            raise ValueError("storage index or offset")
        shape = []
        for op, arg, _ in stream:
            if op.name == "TUPLE" + str(len(shape)):
                break
            if op.name not in ("BININT", "BININT1", "BININT2") or arg <= 0:
                raise ValueError("shape")
            shape.append(arg)
        raw = pt.read("model/data/" + storage)
        if len(raw) != math.prod(shape) * 4:
            raise ValueError("non-contiguous storage")
        out[name] = np.frombuffer(raw, "<f4").reshape(shape)
    if len(out) != 523:
        raise ValueError("incomplete checkpoint")
    return out


def load(archive, name):
    size, digest = ARCHIVES[name]
    if archive.is_symlink() or not archive.is_file() or archive.stat().st_size != size:
        raise ValueError("archive size")
    with archive.open("rb") as f:
        blob = f.read(size + 1)
    if hashlib.sha256(blob).hexdigest() != digest:
        raise ValueError("release checksum")
    with zipfile.ZipFile(io.BytesIO(blob)) as z:
        cfg = yaml.safe_load(z.read(name + "/config.yaml"))
        vocab = json.loads(z.read(name + "/vocabulary.json"))
        with zipfile.ZipFile(io.BytesIO(z.read(name + "/model.pt"))) as pt:
            return cfg, vocab, tensors(pt)


def write(path, name, cfg, vocab, weights, dtype):
    # See the public tifa.cpp 0.2.0 GGUF loader schema. Do not package G2P.
    writer = gguf.GGUFWriter(path, "tifa-fa")
    writer.add_name(name)
    writer.add_string("general.version", "1")
    writer.add_string("general.license", "cc-by-nc-sa-4.0")
    writer.add_string("general.author", "openvpi")
    writer.add_string("general.source.url", "https://github.com/openvpi/TIFA/releases/tag/v1.0.0")
    writer.add_string("tifa.source.sha256", ARCHIVES[name][1])
    writer.add_string("tifa.conversion", "Swiftify offline GGUF " + dtype)
    model = cfg["model"]
    features = cfg["inference"]["features"]
    for key in ("max_vocab_size", "in_dim", "embedding_dim", "out_dim"):
        writer.add_int32("tifa.model." + key, model[key])
    for key in ("dim", "num_layers", "num_heads", "head_dim"):
        writer.add_int32("tifa.backbone." + key, model["backbone"]["kwargs"][key])
    for key in ("audio_sample_rate", "hop_size", "fft_size", "win_size"):
        writer.add_int32("tifa.features." + key, features[key])
    mel = features["spectrogram"]
    writer.add_int32("tifa.features.num_bins", mel["num_bins"])
    for key in ("fmin", "fmax"):
        writer.add_float32("tifa.features." + key, mel[key])
    symbols = vocab["symbols"]
    packed = dict(symbols=symbols, global_symbols=[k for k in symbols if "/" not in k])
    writer.add_string("tifa.vocab.json", json.dumps(packed, sort_keys=True, separators=(",", ":")))
    counts = Counter()
    for key, weight in sorted(weights.items()):
        # Only project matrices and embeddings are compressed. Keep all
        # convolutions, biases, norms and gains unchanged at FP32.
        actual = dtype if weight.ndim == 2 else "F32"
        if actual.startswith("Q") and weight.shape[-1] % 32:
            actual = "F16"
        kind = gguf.GGMLQuantizationType[actual]
        data = gguf.quants.quantize(weight, kind)
        writer.add_tensor(key, data, raw_dtype=kind)
        counts[actual] += 1
    writer.write_header_to_file()
    writer.write_kv_data_to_file()
    writer.write_tensors_to_file()
    writer.close()
    return counts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("model", choices=ARCHIVES)
    parser.add_argument("out", type=Path)
    parser.add_argument("--dtype", choices=TYPES, nargs="+", default=TYPES)
    args = parser.parse_args()
    if sys.byteorder != "little":
        raise ValueError("little endian required")
    source = load(args.archive, args.model)
    args.out.mkdir(mode=0o700, exist_ok=True)
    with TemporaryDirectory(dir=args.out) as folder:
        for dtype in args.dtype:
            target = args.out / f"{args.model}-{dtype}.gguf"
            tmp = Path(folder) / target.name
            counts = write(tmp, args.model, *source, dtype)
            with tmp.open("rb") as f:
                digest = hashlib.file_digest(f, "sha256").hexdigest()
            os.link(tmp, target)  # no overwrites or symlink following
            print(target.name, target.stat().st_size, digest, dict(counts), flush=True)


if __name__ == "__main__":
    main()
