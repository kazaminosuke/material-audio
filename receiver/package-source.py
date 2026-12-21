#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Make a deterministic *source-only* transfer archive; never inspect user state."""
import argparse
from pathlib import Path
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED

HERE = Path(__file__).resolve().parent


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path, help="new .zip path")
    args = parser.parse_args()
    if args.archive.suffix.lower() != ".zip":
        parser.error("choose a new .zip path")
    clock = (HERE / "Clock.swift").read_bytes()
    pairing = (HERE / "Pairing.swift").read_bytes()
    app = (HERE / "SwiftifyReceiver.swift").read_bytes()
    entry = (HERE / "ReceiverApp.swift").read_bytes()
    combined = clock + b"\n" + pairing + b"\n" + app + b"\n" + entry
    if combined.count(b"@main") != 1:
        raise ValueError("expected one app entry point")
    files = {
        "README.md": (HERE / "README.md").read_bytes(),
        "LICENSE": (HERE.parent / "LICENSE").read_bytes(),
        "SwiftifyReceiver.swiftpm/Package.swift": (HERE / "Playgrounds.swift.in").read_bytes(),
        "SwiftifyReceiver.swiftpm/SwiftifyReceiver.swift": combined,
        "Manual/SwiftifyReceiver.swift": combined,
        "Manual/SwiftifyReceiver.swift.txt": combined,
    }
    for name in (
        "SwiftifyReceiver.xcodeproj/project.pbxproj", "Info.plist",
        "SwiftifyReceiver.xcodeproj/xcshareddata/xcschemes/SwiftifyReceiver.xcscheme",
        "Clock.swift", "Pairing.swift", "SwiftifyReceiver.swift", "ReceiverApp.swift", "ja.lproj/Localizable.strings", "ja.lproj/InfoPlist.strings",
    ):
        files[f"Xcode/{name}"] = (HERE / name).read_bytes()
    # Only ship the catalog's known files. The Playground has one icon;
    # the Xcode app declares the alternate and its two in-app previews.
    catalog = "Assets.xcassets"
    root = f"{catalog}/Contents.json"
    for prefix in ("SwiftifyReceiver.swiftpm", "Xcode"):
        files[f"{prefix}/{root}"] = (HERE / root).read_bytes()
    for key, kind in (("AppIcon", "appiconset"), ("PulseDark", "appiconset"),
                      ("SleevePreview", "imageset"), ("PulsePreview", "imageset")):
        for filename in ("Contents.json", f"{key}.png"):
            name = f"{catalog}/{key}.{kind}/{filename}"
            files[f"Xcode/{name}"] = (HERE / name).read_bytes()
            if key == "AppIcon":
                files[f"SwiftifyReceiver.swiftpm/{name}"] = files[f"Xcode/{name}"]
    with ZipFile(args.archive, "x") as output:
        for name, data in sorted(files.items()):
            entry = ZipInfo(name)
            entry.create_system = 3
            entry.external_attr = 0o100644 << 16
            output.writestr(entry, data, compress_type=ZIP_DEFLATED)
    with ZipFile(args.archive) as result:
        if result.testzip() or set(files) != set(result.namelist()):
            raise ValueError("failed to verify source archive")
        print(f"{args.archive}: {len(files)} source, guide and license files; no app binary")


if __name__ == "__main__":
    main()
