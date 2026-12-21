#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Every string the iPad app shows, including the receiver's, has Japanese."""
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parent
sources = sorted((root / "App").glob("*.swift")) + [
    root.parent / "receiver" / name for name in ("SwiftifyReceiver.swift", "Pairing.swift", "Clock.swift")]
text = "\n".join(path.read_text(encoding="utf-8") for path in sources)

literal = r'"((?:[^"\\\n]|\\.|\\\([^()]*(?:\([^()]*\))?[^()]*\))*)"'
# The first argument of views and calls that take a LocalizedStringKey.
calls = (r"Text|Button|Label|Toggle|Picker|Section|TextField|LabeledContent|Link|Menu|DisclosureGroup|Slider"
         r"|navigationTitle|accessibilityLabel|accessibilityHint|alert|String\(localized:")
patterns = [
    rf'(?:\b(?:{calls})\s*\(\s*|String\(localized:\s*){literal}',
    rf'\b(?:title|label|detail|prompt):\s*(?:Text\()?{literal}',
    rf'\b(?:choice|Label)\(\s*{literal}',
    rf'(?:\breason\s*=|return|case [^:\n]+:\s*return)\s+{literal}',
    rf'\? Text\({literal}\) : Text\(',
]
keys = set()
for pattern in patterns:
    keys.update(re.findall(pattern, text))
# Ternaries between two shown strings.
for first, second in re.findall(rf'\? {literal} : {literal}', text):
    keys.update((first, second))


def is_shown(key):
    # not a symbol name, identifier or bare interpolation
    if not key or key.startswith("\\(") and key.endswith(")"):
        return False
    return bool(re.search(r"[A-Z]|\s", key)) and not re.fullmatch(r"[a-z0-9.]+", key)


def normalise(key):
    return re.sub(r"\\\([^()]*(?:\([^()]*\))?[^()]*\)", "%@", key)


def table(path):
    entry = r'^\s*"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";\s*$'
    found = {}
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        match = re.match(entry, line)
        if match:
            if match[1] in found:
                sys.exit(f"{path}:{number}: duplicate {match[1]}")
            found[match[1]] = match[2]
        elif line.strip() and not line.startswith("/*"):
            sys.exit(f"{path}:{number}: not a strings entry")
    return found


japanese = table(root / "App/ja.lproj/Localizable.strings")
# An interpolated number is %lld, an interpolated string %@.
known = {re.sub(r"%lld|%ld|%d", "%@", key) for key in japanese}
missing = sorted({normalise(k) for k in keys if is_shown(k)} - known)
if missing:
    sys.exit("missing Japanese:\n" + "\n".join(f'"{key}"' for key in missing))
receiver = table(root.parent / "receiver/ja.lproj/Localizable.strings")
if set(receiver) - set(japanese):
    sys.exit(f"receiver strings missing: {sorted(set(receiver) - set(japanese))}")
print(f"{len(japanese)} Japanese strings cover {len(keys)} literals")
