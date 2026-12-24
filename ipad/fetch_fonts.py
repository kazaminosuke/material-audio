#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Fetch the fonts of the interface into App/Fonts, which git ignores.

CMakeLists.txt pins their addresses and checksums for the PC app; the iPad app
carries the same files.
"""
import hashlib
import re
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

root = Path(__file__).resolve().parent
folder = root / "App/Fonts"
FONTS = ("MaterialSymbolsRounded.ttf", "GoogleSansFlex.ttf", "GoogleSansFlex-OFL.txt")


def pinned():
    text = (root.parent / "CMakeLists.txt").read_text(encoding="utf-8")
    variables = dict(re.findall(r'set\((\w+)\s+"?([^\s")]+)"?\)', text))

    def expand(value):
        return re.sub(r"\$\{(\w+)\}", lambda m: expand(variables[m[1]]) if m[1] in variables else m[0], value)

    assets = re.findall(r'swiftify_download_asset\(\s*"([^"]+)"\s*"([^"]+)"\s*([0-9a-f]{64})\)', text)
    return {expand(path).rsplit("/", 1)[-1]: (expand(url), digest) for url, path, digest in assets}


def fetch(url):
    """Tries again for a few minutes when the server is busy or out of reach."""
    for wait in (5, 20, 60, 120, None):
        try:
            with urllib.request.urlopen(url, timeout=120) as reply:
                return reply.read()
        except (urllib.error.URLError, TimeoutError, ConnectionError) as error:
            busy = getattr(error, "code", 503) in (429, 500, 502, 503, 504)
            if wait is None or not busy:
                raise
            print(f"{url}: {error}, again in {wait} s", file=sys.stderr)
            time.sleep(wait)


def main():
    assets = pinned()
    folder.mkdir(parents=True, exist_ok=True)
    for name in FONTS:
        url, digest = assets[name]
        target = folder / name
        if target.is_file() and hashlib.sha256(target.read_bytes()).hexdigest() == digest:
            continue
        data = fetch(url)
        if hashlib.sha256(data).hexdigest() != digest:
            sys.exit(f"{name}: not the file CMakeLists.txt pins")
        target.write_bytes(data)
        print(f"{name}: {len(data)} bytes")


if __name__ == "__main__":
    main()
