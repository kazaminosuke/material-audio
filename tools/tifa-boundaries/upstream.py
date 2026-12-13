#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Offline CPU comparison against a separately installed, reviewed openvpi/TIFA.
This is not an installer or a general checkpoint reader. See the accompanying
notes for the exact upstream revision, dependencies and license restrictions.
"""
import argparse
import hashlib
import io
import json
from pathlib import Path
import resource
import struct
import sys
import time
import zipfile

import torch
import yaml
from g2pflow import G2PGroup, G2PPipelineConfig, G2PReading, G2PWord, build_pipeline_from_config
from inference.backend import ForcedAlignmentInferenceModel
from inference.module import ForcedAlignmentInferenceModule, VoiceEventInferenceModule
from lib.config.schema import ConfigurationScope, InferenceConfig, ModelConfig
from lib.g2p_encoding import encode_paths
from lib.vocabulary import Vocabulary
from modules.event_detection import VoiceEventDetectionModel


# In order: config.yaml, vocabulary.json, model.pt. Even class names in the
# YAML affect imports. Pin them all, and never deserialize a Python object.
PACKAGES = {
    "TIFA-1.0": (
        "30b0f4e6dccf63f737c276232bf223e8dd8658ba9af234be1ebdaa51e6178f42",
        "b1e471955bcfcacc5552f586cff4adbd4bd7e0069ab59935f08a2bc29a485d35",
        "20a0bf2ed21dd2d7160bea76e1805db5365e0339739efd2ada50f83eec879057",
    ),
    "TIFA-1.0-ST": (
        "b4bdfd5c73ca3a01ff8675ca353c54d4c14eefa75a188eac9a22ab94e147f8ac",
        "644c85ac28cfe4f26fcf60de5a6d1fe192c11a6a837746119ef2dbc6dac9246c",
        "8d9bf896da1827f36bf135f80c7ab1fc4f3c1d48f328818b8402c9527c0f014b",
    ),
    "VED-2026.10": (
        "4c8f7a223aec23a1b4dfcbf594b2f4397eab3c068dd5dfa58566e1c3b6a812ed",
        "78c49a432e0c9b67a8085af7f43cb5d46b64fa26d932102509c6e041b4cc556f",
        "41ceebca639b9327db1356480357dd12bd0410c88fccf938fa3aaf59848aae9c",
    ),
}


def checked(path, digest, limit):
    with path.open("rb") as f:
        data = f.read(limit + 1)
    if len(data) > limit or hashlib.sha256(data).hexdigest() != digest:
        raise ValueError("unverified model resource")
    return data


def restore(module, data, is_ved):
    """The three pinned releases contain contiguous FP32 storages, in order."""
    state = module.state_dict()
    if sys.byteorder != "little" or len(state) != (261 if is_ved else 523):
        raise ValueError("incompatible architecture")
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        # Check the consecutive name and storage-id *bytes*. Do not call
        # torch.load or run pickle instructions, including restricted loaders.
        metadata = z.read("model/data.pkl")
        offset = 0
        for i, (key, target) in enumerate(state.items()):
            name = "model." + key if is_ved else key
            for field in (name, str(i)):
                marker = b"X" + struct.pack("<I", len(field)) + field.encode("ascii")
                offset = metadata.index(marker, offset) + len(marker)
            raw = bytearray(z.read(f"model/data/{i}"))
            if target.dtype != torch.float32 or len(raw) != target.numel() * 4:
                raise ValueError("incompatible tensor")
            target.copy_(torch.frombuffer(raw, dtype=torch.float32).reshape(target.shape))
    return module.eval()


def load(folder, name):
    root = folder / name
    cfg, voc, model = PACKAGES[name]
    raw = yaml.safe_load(checked(root / "config.yaml", cfg, 16384))
    vocabulary = json.loads(checked(root / "vocabulary.json", voc, 65536))
    is_ved = name == "VED-2026.10"
    scope = ConfigurationScope.VED if is_ved else ConfigurationScope.FA
    conf = ModelConfig.model_validate(raw["model"], scope=scope)
    inf = InferenceConfig.model_validate(raw["inference"], scope=scope)
    net = VoiceEventDetectionModel(conf) if is_ved else ForcedAlignmentInferenceModel(conf, inf)
    restore(net, checked(root / "model.pt", model, 165_000_000), is_ved)
    if is_ved:
        return VoiceEventInferenceModule(net, vocabulary["events"], inf.features).eval()
    return net, Vocabulary(symbol_to_id=vocabulary["symbols"]), raw["inference"]["g2p"]


def pipeline(spec, root, unidic):
    if not all((unidic / item).is_file() for item in ("sys.dic", "mecabrc")):
        raise ValueError("offline UniDic required")
    checked(root / "dictionaries/japanese_dict_full.txt",
            "96812fcac957d4d393f5ca2d605f04773824a71d1b51175f5b5eda10281298db", 4096)
    checked(root / "dictionaries/ds_cmudict-07b.txt",
            "6604680f94ad57fcdbdc359d867e9f8d2267965f8793bcdbfbbc135c54c49903", 4_000_000)
    japanese = next(c for c in spec["converters"] if c["id"] == "japanese-mecab")
    japanese["kwargs"]["unidic_dir"] = str(unidic.resolve())
    spec["converters"] = [
        japanese,
        {"id": "dictionary", "language": "en",
         "kwargs": {"dict_path": "@dictionaries/ds_cmudict-07b.txt"}},
    ]
    return build_pipeline_from_config(G2PPipelineConfig.model_validate(spec), root_path=root)


def from_native(line, vocab):
    """Score Rust readings as whole-word alternatives, including overrides."""
    phones = line["phones"]
    choices = []
    cursor = 0
    for item in line["words"]:
        after = item["after"]
        if item["first"] != cursor or not cursor < after <= len(phones):
            raise ValueError("word range")
        choices.append([phones[cursor:after]])
        cursor = after
    if cursor != len(phones) or not choices or len(phones) > 1024:
        raise ValueError("coverage")
    for alt in line["alternatives"]:
        index = alt["word"]
        if not 0 <= index < len(choices) or len(choices[index]) >= 4:
            raise ValueError("alternative range")
        choices[index].append(alt["phones"])
    symbols = vocab.symbol_to_id
    words = []
    for options in choices:
        readings = []
        for path in options:
            if not path or len(path) > 256 or any(
                p not in symbols or not p.startswith(("ja/", "en/")) for p in path
            ):
                raise ValueError("unsupported phone")
            # Use one group per phone, as for the pronunciation diagnostic.
            groups = [G2PGroup(script="x", phonemes=[p]) for p in path]
            readings.append(G2PReading(paths=[groups]))
        words.append(G2PWord(text="x", language="ja", readings=readings))
    return words


def covered(source, converted):
    # g2pflow 0.3.1 omits a *standalone* long mark (empty path). Attribute
    # only that case to the preceding kana, never silently lose a base glyph.
    cursor = 0
    kana = False
    for letter in source:
        if letter == "ー" and not kana:
            return False
        if cursor < len(converted) and converted[cursor] == letter:
            cursor += 1
        elif letter != "ー":
            return False
        if letter != "ー":
            kana = "ぁ" <= letter <= "ゖ" or "ァ" <= letter <= "ヶ"
    return cursor == len(converted)


def prepare(lines, pipe, vocab):
    words, owners = [], []
    for i, line in enumerate(lines):
        if pipe is None:
            part = from_native(line, vocab)
            owners.extend((i, j) for j in range(len(part)))
            words.extend(part)
        else:
            for j, word in enumerate(line.split()):
                part = pipe.convert(word, languages=["ja", "en"])
                if not part or not covered(word, "".join(x.text for x in part)):
                    raise ValueError("unsupported word")
                owners.extend([(i, j)] * len(part))
                words.extend(part)
        if not owners or owners[-1][0] != i:
            raise ValueError("empty line")
    grid, lexicon, texts = encode_paths(words, vocab, languages=["ja", "en"])
    if grid["paths"].shape[0] > 2048 or grid["paths"].shape[1] > 64:
        raise ValueError("comparison grid too large")
    return grid, lexicon, texts, owners


def predict(module, waveform, prepared):
    grid, lexicon, texts, owners = prepared
    batch = {k: torch.from_numpy(v)[None] for k, v in grid.items()}
    batch.update(identifier=["clip"], waveform=waveform[None], ved_waveform=waveform[None],
                 duration=torch.tensor([waveform.numel() / 48000], dtype=torch.float32),
                 lexicon=[lexicon], texts=[texts])
    start = time.monotonic()
    result = module.predict_step(batch, 0)[0]
    seconds = time.monotonic() - start
    choices = result["choices"].tolist()
    units = []
    for i, choice in enumerate(choices):
        if choice:
            units.extend([owners[i]] * len(lexicon[i][choice - 1]["phonemes"]))
    # VED may add words or insert events inside a word. Do not project event
    # tokens as extra lyric syllables or count them towards reference phones.
    spans = [[s * 10, e * 10] for phone, (s, e) in
             zip(result["phonemes"], result["spans"].tolist(), strict=True)
             if phone not in ("AP", "EP", "GS")]
    if not spans or len(units) != len(spans):
        raise ValueError("incomplete projection")
    return dict(seconds=seconds, peak_kib=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
                owners=units, choices=choices, spans=spans, events=len(result["phonemes"]) - len(spans))


@torch.inference_mode()
def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("models", type=Path)
    parser.add_argument("--model", choices=["TIFA-1.0", "TIFA-1.0-ST"], default="TIFA-1.0-ST")
    parser.add_argument("--unidic", type=Path, help="preinstalled directory for ordinary text")
    parser.add_argument("--ved", action="store_true")
    parser.add_argument("--first", action="store_true", help="disable acoustic choice")
    args = parser.parse_args()
    if args.ved and args.model != "TIFA-1.0-ST":
        parser.error("VED requires special tags")
    torch.set_num_threads(2)
    torch.set_num_interop_threads(1)
    net, vocab, spec = load(args.models, args.model)
    detector = load(args.models, "VED-2026.10") if args.ved else None
    event_ids = {key: vocab.symbol_to_id[key] for key in detector.events} if detector else None
    module = ForcedAlignmentInferenceModule(net, ved=detector, ved_event_tokens=event_ids,
                                           score_unit="none" if args.first else "levenshtein").eval()
    pipe = pipeline(spec, args.models / args.model, args.unidic) if args.unidic else None
    while header := sys.stdin.buffer.readline(262145):
        if len(header) > 262144 or not header.endswith(b"\n"):
            raise ValueError("invalid header")
        packet = json.loads(header)
        count, lines = packet["samples"], packet["lines"]
        if type(count) is not int or not 4800 <= count <= 60 * 48000:
            raise ValueError("invalid sample count")
        if not isinstance(lines, list) or not 1 <= len(lines) <= 256:
            raise ValueError("invalid lines")
        if pipe and (not all(isinstance(x, str) for x in lines) or sum(map(len, lines)) > 2048):
            raise ValueError("invalid text")
        data = bytearray(sys.stdin.buffer.read(2 * count))
        if len(data) != 2 * count:
            raise ValueError("truncated PCM")
        wave = torch.frombuffer(data, dtype=torch.int16).float() / 32768
        packet = predict(module, wave, prepare(lines, pipe, vocab))
        print(json.dumps(packet, allow_nan=False), flush=True)


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        # Bad input may include private lyrics. Don't log exception values.
        sys.exit("upstream-comparison: " + type(exc).__name__)
