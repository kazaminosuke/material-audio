# SPDX-License-Identifier: GPL-3.0-or-later
"""Portable archive tests; no signing keys, personal data or iOS SDK needed."""
import plistlib
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from zipfile import ZipFile

from package_ipa import EXECUTABLE, PREFIX, package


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

    def test_archive_keeps_playgrounds_manual_and_xcode_sources_in_sync(self):
        script = Path(__file__).resolve().with_name("package-source.py")
        with tempfile.TemporaryDirectory() as directory:
            archives = [Path(directory) / name for name in ("a.zip", "b.zip")]
            for archive in archives:
                subprocess.run([sys.executable, "-B", str(script), str(archive)], check=True)
            self.assertEqual(archives[0].read_bytes(), archives[1].read_bytes())
            with ZipFile(archives[0]) as source:
                combined = b"\n".join(source.read(f"Xcode/{unit}.swift")
                                      for unit in ("Clock", "Pairing", "SwiftifyReceiver"))
                self.assertEqual(combined.count(b"@main"), 1)
                for name in ("Manual/SwiftifyReceiver.swift", "Manual/SwiftifyReceiver.swift.txt",
                             "SwiftifyReceiver.swiftpm/SwiftifyReceiver.swift"):
                    self.assertEqual(source.read(name), combined)
                self.assertIn(b"Pairing.swift", source.read("Xcode/SwiftifyReceiver.xcodeproj/project.pbxproj"))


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

    def test_requires_device_arm64_even_if_plist_claims_device(self):
        for binary in (macho(platform=7), macho(cpu=0x01000007), macho(signed=True),
                       macho()[:-1], macho()[:36] + bytes(20)):
            (self.app / EXECUTABLE).write_bytes(binary)
            self.reject()

    def test_requires_receiver_capabilities(self):
        for key in ("NSCameraUsageDescription", "NSLocalNetworkUsageDescription", "UIBackgroundModes", "UIDeviceFamily",
                    "CFBundleSupportedPlatforms", "CFBundleIdentifier", "CFBundleExecutable"):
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
