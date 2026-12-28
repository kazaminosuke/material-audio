# SPDX-License-Identifier: GPL-3.0-or-later
"""Portable archive tests; no signing keys, personal data or iOS SDK needed."""
import hashlib
import json
import plistlib
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from zipfile import ZipFile

from package_ipa import APPS, package

EXECUTABLE = "SwiftifyReceiver"
PREFIX = f"Payload/{EXECUTABLE}.app/"


def macho(platform=2, cpu=0x0100000C, signed=False):
    command = struct.pack("<6I", 0x32, 24, platform, 0, 0, 0)
    if signed:
        command += struct.pack("<4I", 0x1D, 16, 0, 0)
    return struct.pack("<8I", 0xFEEDFACF, cpu, 0, 2, 1 + signed, len(command), 0, 0) + command


class SourceTests(unittest.TestCase):
    def test_sources_include_both_localized_privacy_prompts(self):
        receiver = Path(__file__).resolve().parent
        plist = plistlib.loads((receiver / "Info.plist").read_bytes())
        localized = (receiver / "ja.lproj/InfoPlist.strings").read_text(encoding="utf-8")
        for key in ("NSCameraUsageDescription", "NSLocalNetworkUsageDescription"):
            self.assertTrue(plist[key].strip())
            self.assertRegex(localized, rf'(?m)^"{key}"\s*=\s*"[^"]*[^\s"][^"]*";$')

    def test_ipad_app_sources_include_localized_microphone_privacy_prompt(self):
        ipad_app = Path(__file__).resolve().parent.parent / "ipad/App"
        plist = plistlib.loads((ipad_app / "Info.plist").read_bytes())
        localized = (ipad_app / "ja.lproj/InfoPlist.strings").read_text(encoding="utf-8")
        for key in ("NSCameraUsageDescription", "NSLocalNetworkUsageDescription", "NSMicrophoneUsageDescription"):
            self.assertTrue(plist[key].strip())
            self.assertRegex(localized, rf'(?m)^"{key}"\s*=\s*"[^"]*[^\s"][^"]*";$')

    def test_asset_catalog_keeps_selected_art_and_previews(self):
        receiver = Path(__file__).resolve().parent
        assets = receiver / "Assets.xcassets"
        project = (receiver / "SwiftifyReceiver.xcodeproj/project.pbxproj").read_text()
        for setting in ("ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;",
                        "ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES = PulseDark;",
                        "PRODUCT_BUNDLE_IDENTIFIER = org.swiftify.receiver;"):
            self.assertEqual(project.count(setting), 2)  # Debug and Release
        self.assertIn("path = Assets.xcassets;", project)
        for name, digest in (
            ("AppIcon", "a7df0875d4628cbe6e20636b6a5f353cbaad38f67dfbd5446c0e23fb52d17001"),
            ("PulseDark", "e9c97a5b549a4664082a41bf4f68253f40bcdf3ea3966f91d91e49a322559047"),
            ("SleevePreview", None), ("PulsePreview", None),
        ):
            folder = assets / f"{name}.{'appiconset' if digest else 'imageset'}"
            icon, = json.loads((folder / "Contents.json").read_bytes())["images"]
            png = (folder / icon["filename"]).read_bytes()
            self.assertEqual(png[:8], b"\x89PNG\r\n\x1a\n")
            if digest:
                self.assertEqual((icon["platform"], icon["size"]), ("ios", "1024x1024"))
                self.assertEqual(struct.unpack_from(">IIBB", png, 16), (1024, 1024, 8, 2))
                self.assertEqual(hashlib.sha256(png).hexdigest(), digest)
            else:
                self.assertEqual(icon["scale"], "2x")
                self.assertEqual(struct.unpack_from(">II", png, 16), (128, 128))

    def test_archive_keeps_playgrounds_manual_and_xcode_sources_in_sync(self):
        script = Path(__file__).resolve().with_name("package-source.py")
        with tempfile.TemporaryDirectory() as directory:
            archives = [Path(directory) / name for name in ("a.zip", "b.zip")]
            for archive in archives:
                subprocess.run([sys.executable, "-B", str(script), str(archive)], check=True)
            self.assertEqual(archives[0].read_bytes(), archives[1].read_bytes())
            with ZipFile(archives[0]) as source:
                combined = b"\n".join(source.read(f"Xcode/{unit}.swift")
                                      for unit in ("Clock", "Pairing", "SwiftifyReceiver", "ReceiverApp"))
                self.assertEqual(combined.count(b"@main"), 1)
                for name in ("Manual/SwiftifyReceiver.swift", "Manual/SwiftifyReceiver.swift.txt",
                             "SwiftifyReceiver.swiftpm/SwiftifyReceiver.swift"):
                    self.assertEqual(source.read(name).count(b"@main"), 1)
                    self.assertIn(b"struct ReceiverStatusView", source.read(name))
                self.assertIn(b"Pairing.swift", source.read("Xcode/SwiftifyReceiver.xcodeproj/project.pbxproj"))
                manifest = source.read("SwiftifyReceiver.swiftpm/Package.swift")
                self.assertIn(b'.asset("AppIcon")', manifest)
                for path in (script.parent / "Assets.xcassets").rglob("*"):
                    if not path.is_file():
                        continue
                    name = path.relative_to(script.parent).as_posix()
                    self.assertEqual(source.read(f"Xcode/{name}"), path.read_bytes())
                    playground = f"SwiftifyReceiver.swiftpm/{name}"
                    if path.parent.name in {"Assets.xcassets", "AppIcon.appiconset"}:
                        self.assertEqual(source.read(playground), path.read_bytes())
                    else:
                        self.assertNotIn(playground, source.namelist())


class PackageTests(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.app = Path(root.name) / f"{EXECUTABLE}.app"
        self.ipa = self.app.with_suffix(".ipa")
        (self.app / "ja.lproj").mkdir(parents=True)
        (self.app / "ja.lproj/Localizable.strings").write_bytes(b"test")
        (self.app / "ja.lproj/InfoPlist.strings").write_bytes(b"test")
        (self.app / EXECUTABLE).write_bytes(macho())
        self.info = plistlib.loads(Path(__file__).with_name("Info.plist").read_bytes())
        self.info.update(CFBundleExecutable=EXECUTABLE, CFBundleIdentifier="org.swiftify.receiver",
                         CFBundleSupportedPlatforms=["iPhoneOS"], UIDeviceFamily=[2])
        self.info["CFBundleIcons~ipad"] = {
            "CFBundlePrimaryIcon": {"CFBundleIconName": "AppIcon"},
            "CFBundleAlternateIcons": {"PulseDark": {"CFBundleIconName": "PulseDark"}},
        }
        (self.app / "Assets.car").write_bytes(b"compiled catalog")
        self.write_info()

    def write_info(self):
        (self.app / "Info.plist").write_bytes(plistlib.dumps(self.info, fmt=plistlib.FMT_BINARY))

    def reject(self):
        with self.assertRaises(ValueError):
            package(self.app, self.ipa)
        self.assertFalse(self.ipa.exists())

    def test_unsigned_device_layout(self):
        package(self.app, self.ipa)
        with ZipFile(self.ipa) as ipa:
            self.assertEqual(ipa.read(PREFIX + EXECUTABLE), macho())
            self.assertEqual(ipa.getinfo(PREFIX + EXECUTABLE).external_attr >> 16, 0o100755)
        with self.assertRaises(FileExistsError):
            package(self.app, self.ipa)

    def test_accepts_actool_compatibility_pngs_and_generic_metadata(self):
        icons = self.info.pop("CFBundleIcons~ipad")
        self.info["CFBundleIcons"] = icons
        icons["CFBundleAlternateIcons"]["PulseDark"] = {"CFBundleIconFiles": ["PulseDark76x76"]}
        self.write_info()
        png = (Path(__file__).parent / "Assets.xcassets/AppIcon.appiconset/AppIcon.png").read_bytes()
        names = ("AppIcon76x76@2x~ipad.png", "PulseDark76x76@2x~ipad.png", "AppIcon60x60@2x.png")
        for name in names:
            (self.app / name).write_bytes(png)
        package(self.app, self.ipa)
        with ZipFile(self.ipa) as ipa:
            for name in names:
                self.assertEqual(ipa.read(PREFIX + name), png)
            self.assertEqual(ipa.read(PREFIX + "Assets.car"), b"compiled catalog")

    def test_requires_ipad_primary_and_alternate_even_if_generic_is_valid(self):
        icons = self.info["CFBundleIcons~ipad"]
        self.info["CFBundleIcons"] = icons
        for invalid in (None, {}, {"CFBundlePrimaryIcon": icons["CFBundlePrimaryIcon"]},
                        {**icons, "CFBundleAlternateIcons": {"PulseDark": {}}},
                        {**icons, "CFBundlePrimaryIcon": {"CFBundleIconName": "PulseDark"}},
                        {**icons, "CFBundleAlternateIcons": {"PulseDark": {"CFBundleIconName": "AppIcon"}}}):
            self.info["CFBundleIcons~ipad"] = invalid
            self.write_info()
            self.reject()

    def test_packages_the_ipad_app_with_its_own_identity(self):
        app = self.app.with_name("MaterialAudio.app")
        self.app.rename(app)
        (app / EXECUTABLE).rename(app / "MaterialAudio")
        self.app = app
        self.info.update(CFBundleExecutable="MaterialAudio", CFBundleDisplayName="Material Audio",
                         CFBundleIdentifier="org.swiftify.materialaudio")
        self.write_info()
        (app / "en.lproj").mkdir()
        # its English override, the licences of what it carries, shaders, fonts and Japanese
        for name in APPS["MaterialAudio"][2]:
            self.reject()
            (app / name).write_bytes(b"test")
        # MaterialAudio requires NSMicrophoneUsageDescription (unlike SwiftifyReceiver)
        self.reject()
        self.info["NSMicrophoneUsageDescription"] = "Listen through the microphone to identify songs playing nearby."
        self.write_info()
        package(app, self.ipa)
        with ZipFile(self.ipa) as ipa:
            self.assertIn("Payload/MaterialAudio.app/en.lproj/Localizable.strings", ipa.namelist())

    def test_requires_compiled_catalog(self):
        catalog = self.app / "Assets.car"
        catalog.write_bytes(b"")
        self.reject()
        catalog.unlink()
        self.reject()

    def test_excludes_unrelated_pngs_and_disguised_files(self):
        for name in ("AppIconPairing.png", "other.png", "AppIcon76x76@2x~ipad.png"):
            path = self.app / name
            path.write_bytes(b"not an image")
            self.reject()
            path.unlink()

    def test_requires_device_arm64_even_if_plist_claims_device(self):
        for binary in (macho(platform=7), macho(cpu=0x01000007), macho(signed=True),
                       macho()[:-1], macho()[:36] + bytes(20)):
            (self.app / EXECUTABLE).write_bytes(binary)
            self.reject()

    def test_requires_receiver_capabilities(self):
        for key in ("NSCameraUsageDescription", "NSLocalNetworkUsageDescription", "UIBackgroundModes", "UIDeviceFamily",
                    "CFBundleSupportedPlatforms", "CFBundleIdentifier", "CFBundleExecutable", "CFBundleDisplayName"):
            value = self.info.pop(key)
            self.write_info()
            self.reject()
            self.info[key] = value

    def test_requires_the_localized_permission_usage_description_resource(self):
        (self.app / "ja.lproj/InfoPlist.strings").unlink()
        self.reject()

    def test_excludes_signing_material_and_symlinks(self):
        profile = self.app / "embedded.mobileprovision"
        profile.touch()
        self.reject()
        profile.unlink()
        strings = self.app / "ja.lproj/Localizable.strings"
        strings.unlink()
        strings.symlink_to(self.app / "Info.plist")
        self.reject()


if __name__ == "__main__":
    unittest.main()
