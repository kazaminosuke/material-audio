#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Verify two release downloads and materialize only pinned files. Never unpickle a model."""
from collections import Counter
import hashlib
import io
from pathlib import Path
import re
import sys
import zipfile

import numpy as np
import onnx


def verified(path, size, sha):
    if path.stat().st_size != size:
        raise ValueError("archive size")
    with path.open("rb") as reader:
        raw = reader.read(size + 1)
    if len(raw) != size or hashlib.sha256(raw).hexdigest() != sha:
        raise ValueError("archive checksum")
    return zipfile.ZipFile(io.BytesIO(raw))


def files(directory):
    with verified(directory / "tifa-source.zip", 150789526,
                  "6da6832cd2cb981aae1ccc2d9330f8f7c085ce7977d1eb13bff63531d038a88b") as official:
        vocab = official.read("TIFA-1.0-ST/vocabulary.json")
        english = official.read("TIFA-1.0-ST/dictionaries/ds_cmudict-07b.txt")
        with zipfile.ZipFile(io.BytesIO(official.read("TIFA-1.0-ST/model.pt"))) as tensors:
            # Only read numbered raw storage blobs. No torch.load, pickle or remote code.
            blobs = Counter(hashlib.sha256(tensors.read(name)).digest()
                            for name in tensors.namelist() if re.fullmatch(r"model/data/\d+", name))
    if sum(blobs.values()) != 523:
        raise ValueError("unexpected tensor count")
    with verified(directory / "tifa-export.zip", 146909691,
                  "0081418f92cf4229bb77e3dcba36ea593c721c05f769701811d56a33e763ef15") as remote:
        payloads = {name: remote.read("TIFA_model/TIFA-1.0-ST/" + name)
                    for name in ("model.onnx", "spectrogram.onnx", "vocabulary.json")}
        payloads["ja.tsv"] = remote.read("TIFA_model/TIFA-1.0-ST/ja-hira-假名.txt")
        payloads["en.tsv"] = english
    if payloads["vocabulary.json"] != vocab:
        raise ValueError("different vocabulary")
    matched = Counter()
    for initializer in onnx.load_model_from_string(payloads["model.onnx"]).graph.initializer:
        raw = initializer.raw_data
        key = hashlib.sha256(raw).digest()
        if blobs[key]:
            matched["identical"] += 1
        elif len(initializer.dims) == 2 and initializer.data_type == onnx.TensorProto.FLOAT:
            original = np.frombuffer(raw, "<f4").reshape(tuple(initializer.dims)).T.copy()
            key = hashlib.sha256(original).digest()
            if not blobs[key]:
                raise ValueError("unmatched matrix")
            matched["transposed"] += 1
        else:
            matched["other_bytes"] += len(raw)
            continue
        blobs[key] -= 1
    if any(blobs.values()) or matched != {"identical": 407, "transposed": 116, "other_bytes": 328}:
        raise ValueError("tensor mismatch")
    print(dict(matched))
    return payloads


if __name__ == "__main__":
    folder = Path(sys.argv[1])
    for filename, content in files(folder).items():
        path = folder / filename
        if path.is_symlink():
            raise ValueError("symlink")
        if path.exists():
            if path.read_bytes() != content:
                raise ValueError("existing file differs")
        else:
            with path.open("xb") as out:
                out.write(content)
