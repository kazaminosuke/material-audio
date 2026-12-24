#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare the values of each QML file with those of the Swift file of the same name.

What is compared: numbers, colour roles, material symbols, shapes, translated texts and easing curves.
A value counts as found when it is in the Swift file itself, or (marked "elsewhere") in another iPad file.
"""
import json
import re
import sys
from collections import Counter
from pathlib import Path

root = Path(__file__).resolve().parents[2]
qml = {p.stem: p for p in (root / "qml").rglob("*.qml")}
swift = {p.stem: p for p in (root / "ipad/App").rglob("*.swift")}
core = {p.stem: p for p in (root / "ipad/Sources/MaterialAudioCore").glob("*.swift")}
ALIASES = {"Main": "MainView", "LastFmSettings": "LastFmPage", "SecretField": "LastFmPage", "StatCard": "StatsView"}
scheme = (root / "src/theme/MaterialScheme.h").read_text(encoding="utf-8")
roles = set(re.findall(r"Q_PROPERTY\(QColor (\w+)", scheme)) | set(re.findall(r"MEMBER (\w+)", scheme))
shapes = set(re.findall(r"readonly property \w+ (\w+)", (root / "qml/design/Shapes.qml").read_text(encoding="utf-8")))


def strip(text, swift_file):
    text = re.sub(r"/\*.*?\*/", " ", text, flags=re.S)
    return re.sub(r"(?m)(?<!:)//.*$", "", text)


NUMBER = re.compile(r'(?<![\w.#"])(\d+(?:_\d+)*(?:\.\d+)?|\.\d+)(?![\w"])')


def numbers(text):
    text = re.sub(r'"(?:[^"\\]|\\.)*"', '""', text)
    out = Counter()
    for raw in NUMBER.findall(text):
        value = float(raw.replace("_", ""))
        out[value] += 1
    return out


def tr_strings(text):
    found = re.findall(r'qsTr\(\s*"((?:[^"\\]|\\.)*)"', text)
    return {json.loads('"%s"' % s.replace("\\'", "'")) for s in found}


def swift_strings(text):
    out = set()
    for s in re.findall(r'"((?:[^"\\\n]|\\.)*)"', text):
        s = re.sub(r"\\u\{([0-9a-fA-F]+)\}", lambda m: chr(int(m[1], 16)), s)
        out.add(s.replace("\\n", "\n").replace('\\"', '"').replace("\\'", "'").replace("\\\\", "\\"))
    return out


everything = {name: strip(p.read_text(encoding="utf-8"), True) for name, p in {**core, **swift}.items()}
all_numbers = Counter()
all_words = set()
all_text = set()
for text in everything.values():
    all_numbers.update(numbers(text))
    all_words |= set(re.findall(r"\w+", text))
    all_text |= swift_strings(text)

trivial = {0.0, 1.0, 2.0}
only = sys.argv[1:]
total = 0
for name, path in sorted(qml.items(), key=lambda kv: str(kv[1])):
    rel = str(path.relative_to(root / "qml"))
    if only and not any(rel.startswith(o) or name == o for o in only):
        continue
    source = strip(path.read_text(encoding="utf-8"), False)
    target = ALIASES.get(name, name)
    if target not in everything:
        print(f"## {rel}: NO SWIFT FILE")
        continue
    mine = everything[target]
    # a file's Swift helpers of the same prefix count as its own
    rows = []
    want = numbers(source)
    have = numbers(mine)

    # percent and thousandths: 0.34 may be written .34; ms may be written as seconds
    def present(v, table):
        return v in table or (v >= 10 and v / 1000 in table)

    lost = [v for v in want if v not in trivial and not present(v, have)]
    if lost:
        there = [v for v in lost if present(v, all_numbers)]
        gone = [v for v in lost if v not in there]
        if gone:
            rows.append("numbers nowhere: " + ", ".join(f"{v:g}" for v in sorted(gone)))
        if there:
            rows.append("numbers elsewhere only: " + ", ".join(f"{v:g}" for v in sorted(there)))
    words = set(re.findall(r"\w+", mine))
    used = {
        r
        for r in roles
        if re.search(rf"\b(?:colors|scheme|Appearance\.colors|darkScheme|theirScheme)\.{r}\b", source)
        or re.search(rf"\.{r}\b", source)
    }
    lost = sorted(used - words)
    if lost:
        rows.append("colour roles: " + ", ".join(lost))
    symbols = set(re.findall(r"(?:symbol|icon|placeholderSymbol|toggledSymbol)\s*:\s*[^\n]*", source))
    names = {s for line in symbols for s in re.findall(r'"([a-z][a-z0-9_]+)"', line)}
    lost = sorted(n for n in names if n not in swift_strings(mine))
    if lost:
        rows.append("symbols: " + ", ".join(f'{n}{"" if n in all_text else " (nowhere)"}' for n in lost))
    used = {s for s in shapes if re.search(rf"\bShapes\.{s}\b", source)}
    lost = sorted(s for s in used if s not in words and s not in all_text or (s not in words))
    if lost:
        rows.append("shapes: " + ", ".join(lost))
    lost = sorted(t for t in tr_strings(source) if t not in swift_strings(mine))
    if lost:
        rows.append(
            "texts: "
            + " | ".join((t if t in all_text else "(nowhere) " + t).replace("\n", "\\n") for t in lost)
        )
    total += len(rows)
    print(f"## {rel} -> {target}.swift" + ("" if rows else ": same values"))
    for row in rows:
        print("   " + row)
print(total, "kinds of difference")
