#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Export the selected artwork with a Linux-only, transparent squircle mask.

Requires Inkscape for regeneration, not for the build. Full-bleed masters and
the Windows/iPad/macOS assets are never written by this tool.
"""
import argparse
import math
import os
from pathlib import Path
import subprocess
import tempfile
import xml.etree.ElementTree as ET

SVG = "http://www.w3.org/2000/svg"
SIZES = (16, 24, 32, 48, 64, 128, 256, 512)
ROOT = Path(__file__).resolve().parent.parent
MASTERS = ROOT / "packaging/icons/material-audio"


def svg(name):
    ET.register_namespace("", SVG)
    art = ET.parse(MASTERS / f"{name}.svg").getroot()
    if art.get("viewBox") != "0 0 1024 1024":
        raise ValueError(f"Unexpected viewBox for {name}")
    body = list(art)
    for element in body:
        art.remove(element)

    # x^4 + y^4 = r^4, centered in the original canvas. Uniform polar
    # sampling avoids large chords near the shallow curve where sides meet.
    # 512 segments keep the approximation below a fraction of a master pixel.
    path = []
    for i in range(512):
        t = math.tau * i / 512
        x, y = math.cos(t), math.sin(t)
        radius = 512 / ((x**4 + y**4) ** 0.25)
        path.append(f"{512 + x * radius:.4f} {512 + y * radius:.4f}")
    defs = ET.SubElement(art, f"{{{SVG}}}defs")
    clip = ET.SubElement(defs, f"{{{SVG}}}clipPath", {"id": "material-audio-linux-mask"})
    ET.SubElement(clip, f"{{{SVG}}}path", {"d": "M " + " L ".join(path) + " Z"})
    wrapped = ET.SubElement(art, f"{{{SVG}}}g", {"clip-path": "url(#material-audio-linux-mask)"})
    wrapped.extend(body)
    return ET.tostring(art, encoding="utf-8", xml_declaration=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=MASTERS / "linux")
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as work:
        env = os.environ | {
            "XDG_CONFIG_HOME": str(Path(work) / "config"),
            "XDG_CACHE_HOME": str(Path(work) / "cache"),
            "XDG_DATA_HOME": str(Path(work) / "data"),
        }
        for name in ("default", "alternate"):
            source = Path(work) / f"{name}.svg"
            source.write_bytes(svg(name))
            for size in SIZES:
                subprocess.run(
                    [
                        "inkscape", str(source), "--export-area-page",
                        f"--export-width={size}", f"--export-height={size}",
                        "--export-background-opacity=0",
                        f"--export-filename={output / f'{name}-{size}.png'}",
                    ],
                    env=env,
                    check=True,
                )


if __name__ == "__main__":
    main()
