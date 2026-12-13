# SPDX-License-Identifier: GPL-3.0-or-later
# Adapted 2026-12-13 for Swiftify from YatingMusic/Phonsa (MIT)
# https://github.com/YatingMusic/Phonsa/tree/8c6abaa82a77a71738698bce745243121484654a
# Copyright (c) 2026 Hsuan-Yu, Yeh. See tools/phonsa/LICENSE.reference.
"""Build a fixed, audio-only Phonsa Japanese ONNX graph without unpickling anything."""

import argparse
import hashlib
import math
from pathlib import Path
import shutil
import tempfile
import zipfile

from onnx import TensorProto as T, checker, helper as h, save_model


SHA256 = "888f76e58ac8a1466f3969bf04b7c99e4d09feaf26bb5176a1e69103f07959dd"
SIZE = 3_072_764_407
SOURCE = "https://huggingface.co/Lonian/Phonsa/tree/c7bde8ad89d011333fab8e6046f3dda43be535b9"
WIDTH = 1024


def stream_graph(archive, output):
    """Numeric slots and contiguous FP32 shapes are specific to the verified release."""
    nodes, constants = [], []

    def weight(slot, *shape):
        info = archive.getinfo(f"best_model/data/{slot}")
        length = math.prod(shape) * 4
        if info.compress_type != zipfile.ZIP_STORED or info.file_size != length:
            raise ValueError(f"Unexpected tensor layout: {slot}")
        name = f"w{slot}"
        tensor = T(name=name, data_type=T.FLOAT, dims=shape, data_location=T.EXTERNAL)
        offset = output.tell()
        for key, value in (("location", "weights.bin"), ("offset", offset), ("length", length)):
            tensor.external_data.add(key=key, value=str(value))
        with archive.open(info) as source:
            shutil.copyfileobj(source, output, 1 << 20)
        if output.tell() != offset + length:
            raise ValueError("Truncated storage")
        constants.append(tensor)
        return name

    def op(kind, *args, **attrs):
        name = f"x{len(nodes)}"
        nodes.append(h.make_node(kind, args, [name], **attrs))
        return name

    def transpose(x, *perm):
        return op("Transpose", x, perm=perm)

    def dense(x, i, width=WIDTH, size=WIDTH, *, bias=True):
        y = op("MatMul", x, transpose(weight(i, size, width), 1, 0))
        return op("Add", y, weight(i+1, size)) if bias else y

    def norm(x, i):
        return op("LayerNormalization", x, weight(i, WIDTH), weight(i+1, WIDTH))

    x = "mel"
    for slot, channels, stride in ((1, 80, 1), (3, WIDTH, 2)):
        x = op("Conv", x, weight(slot, WIDTH, channels, 3), weight(slot+1, WIDTH),
               strides=[stride], pads=[1, 1])
        x = op("Gelu", x)
    x = op("Add", transpose(x, 0, 2, 1), weight(0, 1500, WIDTH))
    constants.extend([h.make_tensor("heads", T.INT64, [4], [1, 1500, 16, 64]),
                      h.make_tensor("out", T.INT64, [3], [1, 1500, WIDTH]),
                      h.make_tensor("scale", T.FLOAT, [], [64 ** -0.5])])
    for i in range(5, 365, 15):
        y = norm(x, i+7)
        q = transpose(op("Reshape", dense(y, i), "heads"), 0, 2, 1, 3)
        k = transpose(op("Reshape", dense(y, i+2, bias=False), "heads"), 0, 2, 3, 1)
        v = transpose(op("Reshape", dense(y, i+3), "heads"), 0, 2, 1, 3)
        a = op("Softmax", op("Mul", op("MatMul", q, k), "scale"), axis=-1)
        y = op("Reshape", transpose(op("MatMul", a, v), 0, 2, 1, 3), "out")
        x = op("Add", x, dense(y, i+5))
        y = op("Gelu", dense(norm(x, i+13), i+9, size=4096))
        x = op("Add", x, dense(y, i+11, width=4096))

    # Upstream attention consumes [1,time,1024] as [sequence,batch,features].
    # At batch one, softmax over the singleton sequence is exactly one. Q/K
    # disappear, and averaging overlapping windows commutes with both affine
    # projections (not with Mish). The caller supplies mean positional codes.
    x = op("Add", norm(x, 365), "phase")
    y = dense(x, 947, size=3072)
    for name, value in [("start", 2048), ("end", 3072), ("axis", 2)]:
        constants.append(h.make_tensor(name, T.INT64, [1], [value]))
    y = op("Slice", y, "start", "end", "axis")
    logits = dense(op("Mish", dense(y, 949)), 951, size=41)

    def spec(name, *dims):
        return h.make_tensor_value_info(name, T.FLOAT, list(dims))

    graph = h.make_graph(nodes, "Phonsa-JA-alignment",
                         [spec("mel", 1, 80, 3000), spec("phase", 1, 1500, WIDTH)],
                         [spec(logits, 1, 1500, 41)], initializer=constants)
    model = h.make_model(graph, opset_imports=[h.make_opsetid("", 20)], ir_version=9)
    h.set_model_props(model, {"source": SOURCE, "author": "Lonian / YatingMusic (Phonsa)",
                              "license": "https://creativecommons.org/licenses/by/4.0/",
                              "changes": "Japanese FP32 encoder and single-item singing alignment only; no decoder."})
    return model


def convert(checkpoint, target):
    if target.exists():
        raise FileExistsError("Choose an unused output directory")
    with checkpoint.open("rb") as source:
        if checkpoint.stat().st_size != SIZE or hashlib.file_digest(source, "sha256").hexdigest() != SHA256:
            raise ValueError("Expected the exact Japanese Phonsa checkpoint")
        # Never deserialize data.pkl, checkpoint code or metadata, including
        # weights_only loaders. Only named numeric ZIP storages enter the graph.
        with tempfile.TemporaryDirectory(dir=target.parent) as tmp, zipfile.ZipFile(source) as archive:
            path = Path(tmp) / "align.onnx"
            with (path.parent / "weights.bin").open("xb") as output:
                model = stream_graph(archive, output)
            save_model(model, path)
            checker.check_model(str(path))
            path.parent.rename(target)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("target", type=Path)
    args = parser.parse_args()
    convert(args.checkpoint, args.target)
