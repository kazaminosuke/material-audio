#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Every text the iPad app shows has Japanese.

The app's own go through tr(), whose keys are the PC app's English
(translations/ja.json) or the iPad's (App/Strings/ja-ipad.json). The
receiver's sources, which the app shares, use Apple's tables.
"""
import json
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parent
pc = json.loads((root.parent / "translations/ja.json").read_text(encoding="utf-8"))
sources = sorted((root / "App").rglob("*.swift")) + sorted((root / "Sources/MaterialAudioCore").glob("*.swift"))
problems = []

own = {}
for name, value in json.loads((root / "App/Strings/ja-ipad.json").read_text(encoding="utf-8"),
                              object_pairs_hook=lambda pairs: pairs):
    if name in own:
        problems.append(f"ja-ipad.json has twice: {name}")
    if name in pc:
        problems.append(f"the PC app has it already: {name}")
    own[name] = value

literal = r'"((?:[^"\\\n]|\\.)*)"'
escapes = {"n": "\n", "t": "\t", '"': '"', "\\": "\\", "'": "'", "0": "\0"}


def unescape(text):
    text = re.sub(r"\\u\{([0-9a-fA-F]+)\}", lambda m: chr(int(m[1], 16)), text)
    return re.sub(r"\\(.)", lambda m: escapes[m[1]], text)


def placeholders(text):
    return set(re.findall(r"%(?:\d|n)", text))


shown = set()
for path in sources:
    text = path.read_text(encoding="utf-8")
    code = re.sub(r"(?m)^\s*//.*$", "", text)
    where = path.relative_to(root)
    # tr("…"), tr(choice ? "…" : "…") and tables of texts marked with /* tr */
    for call in re.finditer(r"\btr\(\s*", code):
        rest = code[call.end():]
        first = re.match(rf"{literal}|[^\"\n]*?\?\s*{literal}\s*:\s*{literal}", rest)
        if first:
            shown.update(unescape(key) for key in first.groups() if key is not None)
    for key in re.findall(rf"/\* tr \*/\s*{literal}", code):
        shown.add(unescape(key))
    if path.is_relative_to(root / "App"):
        views = r"Text|Button|Label|Toggle|Picker|Section|TextField|Link|Menu|navigationTitle|accessibilityLabel|help"
        for key in re.findall(rf"\b(?:{views})\(\s*{literal}", code):
            if re.search(r"[A-Za-z]{2}", re.sub(r"\\\([^()]*(?:\([^()]*\))?[^()]*\)", "", key)):
                problems.append(f'{where}: "{key}" is shown without tr()')

for key in sorted(shown):
    found = own.get(key, pc.get(key))
    text = found[-1] if isinstance(found, list) and found else found
    if not text:
        problems.append(f"no Japanese: {key!r}")
    elif not placeholders(text) <= placeholders(key):
        problems.append(f"other placeholders in the Japanese of {key!r}")
for key in own:
    if key not in shown:
        problems.append(f"ja-ipad.json has a text nothing shows: {key!r}")


def table(path):
    entry = r'^\s*"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";\s*$'
    found = {}
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        match = re.match(entry, line)
        if match and match[1] not in found:
            found[match[1]] = match[2]
        elif line.strip() and not line.startswith("/*"):
            sys.exit(f"{path}:{number}: not an entry, or there twice")
    return found


receiver = table(root.parent / "receiver/ja.lproj/Localizable.strings")
if set(receiver) != set(table(root / "App/ja.lproj/Localizable.strings")):
    problems.append("App/ja.lproj/Localizable.strings and the receiver's differ in what they hold")

if problems:
    sys.exit("\n".join(problems))
print(f"{len(shown)} texts, {len(own)} of them the iPad's own, all have Japanese")
