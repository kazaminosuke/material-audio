#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Package an unsigned Release-iphoneos app of this repository for re-signing on iPad."""
import argparse
import plistlib
import re
import struct
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

# Neither app has embedded dependencies, extensions or signing resources.
# executable -> (bundle identifier, display name, extra resources)
APPS = {
    "SwiftifyReceiver": ("org.swiftify.receiver", "Material Audio Receiver", set()),
    # Licenses.txt: the texts for everything of others' inside the app; its
    # shaders, its fonts and the Japanese of the PC app and of its own beside them.
    "MaterialAudio": ("org.swiftify.materialaudio", "Material Audio",
                      {"en.lproj/Localizable.strings", "Licenses.txt",
                       "MaterialSymbolsRounded.ttf", "GoogleSansFlex.ttf", "GoogleSansFlex-OFL.txt",
                       "ja.json", "ja-ipad.json"}),
}
# actool may emit compatibility PNGs alongside the compiled asset catalog.
# Never allow arbitrary PNGs or directories into this unsigned payload.
ICON_PNG = re.compile(r"(?:AppIcon|PulseDark)(?:\d+(?:\.5)?x\d+(?:\.5)?)?(?:@[123]x)?(?:~i(?:pad|phone))?\.png")


def check_icons(plist):
    # An iPad-specific dictionary takes precedence over generic icon metadata.
    icons = plist.get("CFBundleIcons~ipad", plist.get("CFBundleIcons"))
    if not isinstance(icons, dict):
        raise ValueError("missing iPad app icons")
    primary = icons.get("CFBundlePrimaryIcon")
    alternatives = icons.get("CFBundleAlternateIcons")
    if not isinstance(primary, dict) or primary.get("CFBundleIconName") != "AppIcon":
        raise ValueError("missing the default sleeve icon")
    if not isinstance(alternatives, dict) or not isinstance(alternatives.get("PulseDark"), dict):
        raise ValueError("missing the alternate record icon")
    dark = alternatives["PulseDark"]
    # Depending on the SDK, the alternate references the catalog by name
    # or declares icon files only.
    if "CFBundleIconName" in dark:
        if dark["CFBundleIconName"] != "PulseDark":
            raise ValueError("incorrect alternate icon name")
    elif not dark.get("CFBundleIconFiles"):
        raise ValueError("empty alternate icon")


def check_executable(binary):
    # Apple's mach-o/loader.h: an arm64 simulator binary can pass lipo, too.
    if len(binary) < 32:
        raise ValueError("truncated Mach-O header")
    magic, cpu, _, kind, count, size, _, _ = struct.unpack_from("<8I", binary)
    if (magic, cpu, kind) != (0xFEEDFACF, 0x0100000C, 2):
        raise ValueError("expected a thin arm64 Mach-O executable")
    offset, end = 32, 32 + size
    if end > len(binary) or count > size // 8:
        raise ValueError("malformed Mach-O command table")
    platforms = []
    for _ in range(count):
        if offset + 8 > end:
            raise ValueError("missing Mach-O command")
        cmd, length = struct.unpack_from("<2I", binary, offset)
        if length < 8 or length % 8 or offset + length > end:
            raise ValueError("invalid Mach-O command length")
        if cmd == 0x1D:  # LC_CODE_SIGNATURE
            raise ValueError("expected an unsigned device build")
        if cmd == 0x32:  # LC_BUILD_VERSION
            if length < 24:
                raise ValueError("truncated platform metadata")
            platforms.append(struct.unpack_from("<I", binary, offset + 8)[0])
        offset += length
    if offset != end or platforms != [2]:  # PLATFORM_IOS, not PLATFORM_IOSSIMULATOR (7)
        raise ValueError("expected an iOS device binary, not a simulator")


def package(app, output):
    executable = app.name.removesuffix(".app")
    if executable not in APPS or app.suffix != ".app" or app.is_symlink() or not app.is_dir():
        raise ValueError("expected the product directory of one of this repository's apps")
    identifier, display, extra = APPS[executable]
    prefix = f"Payload/{executable}.app/"
    required = {executable, "Info.plist", "Assets.car", "ja.lproj/Localizable.strings",
                "ja.lproj/InfoPlist.strings"} | extra
    allowed = required | {"PkgInfo"} | ({"default.metallib"} if executable == "MaterialAudio" else set())
    languages = {name.split("/")[0] for name in required if "/" in name}
    if output.suffix != ".ipa":
        raise ValueError("choose a new .ipa path")
    files = {}
    for path in app.rglob("*"):
        name = path.relative_to(app).as_posix()
        if path.is_symlink():
            raise ValueError("unexpected symlink in receiver")
        if path.is_dir() and name in languages:
            continue
        if not path.is_file() or (name not in allowed and not ICON_PNG.fullmatch(name)):
            raise ValueError(f"unexpected receiver resource: {name}")
        files[name] = path.read_bytes()
        if name.endswith(".png") and not files[name].startswith(b"\x89PNG\r\n\x1a\n"):
            raise ValueError("invalid icon PNG")
    if not required.issubset(files) or not files["Assets.car"]:
        raise ValueError("incomplete receiver product")
    plist = plistlib.loads(files["Info.plist"])
    expected = {
        "CFBundleIdentifier": identifier,
        "CFBundleDisplayName": display,
        "CFBundleExecutable": executable,
        "CFBundlePackageType": "APPL",
        "CFBundleSupportedPlatforms": ["iPhoneOS"],
        "UIDeviceFamily": [2],
        "UIBackgroundModes": ["audio"],
    }
    for key, value in expected.items():
        if plist.get(key) != value:
            raise ValueError(f"unexpected {key} in device Info.plist")
    required_keys = ["CFBundleVersion", "CFBundleShortVersionString",
                     "NSCameraUsageDescription", "NSLocalNetworkUsageDescription"]
    if executable == "MaterialAudio":
        required_keys.append("NSMicrophoneUsageDescription")
    for key in required_keys:
        if not isinstance(plist.get(key), str) or not plist[key].strip():
            raise ValueError(f"missing {key} in device Info.plist")
    check_icons(plist)
    check_executable(files[executable])
    # Preserve executable permissions inside the IPA, independent of the outer artifact ZIP.
    with ZipFile(output, "x") as ipa:
        for name, data in sorted(files.items()):
            member = ZipInfo(prefix + name)
            member.create_system = 3
            member.external_attr = (0o100755 if name == executable else 0o100644) << 16
            ipa.writestr(member, data, compress_type=ZIP_DEFLATED)
    with ZipFile(output) as ipa:
        if sorted(ipa.namelist()) != sorted(prefix + name for name in files):
            raise ValueError("unexpected archive layout")
        for name, data in files.items():
            if ipa.read(prefix + name) != data:
                raise ValueError("packaged data does not match device build")
        if ipa.getinfo(prefix + executable).external_attr >> 16 != 0o100755:
            raise ValueError("missing executable permissions")
    capabilities = "camera, microphone, local network, background audio" if executable == "MaterialAudio" else "camera, local network, background audio"
    print(f"Verified {output.name}: unsigned iPad arm64, primary + alternate icons, {capabilities}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("ipa", type=Path)
    args = parser.parse_args()
    package(args.app, args.ipa)
