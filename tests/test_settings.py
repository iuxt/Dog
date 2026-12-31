#!/usr/bin/env python3
"""Exercise the SwiftUI settings with real Sparkle and an isolated preferences domain."""
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
import uuid

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import sparkle


class SettingsTests(unittest.TestCase):
    def test_settings(self):
        sparkle.CACHE.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=sparkle.CACHE) as directory:
            root = Path(directory)
            app = root / "DogSettingsTest.app"
            contents = app / "Contents"
            binary = contents / "MacOS/Dog"
            resources = contents / "Resources"
            binary.parent.mkdir(parents=True)
            resources.mkdir()
            for name in ("AppIcon.icns", "Lake.svg", "DogMenuTemplate.svg"):
                shutil.copy(ROOT / "Resources" / name, resources)
            info = plistlib.loads((ROOT / "Info.plist").read_bytes())
            info["CFBundleIdentifier"] = f"iuxt.dog.settings-test.{uuid.uuid4()}"
            info["CFBundleDisplayName"] = info["CFBundleName"] = "DogSettingsTest"
            (contents / "Info.plist").write_bytes(plistlib.dumps(info))
            sparkle.unpack(root / "sdk")
            frameworks = contents / "Frameworks"
            frameworks.mkdir()
            (root / "sdk/Sparkle.framework").rename(frameworks / "Sparkle.framework")
            target = f"{platform.machine()}-apple-macosx{info['LSMinimumSystemVersion']}"
            subprocess.run([
                "swiftc", "-target", target, "-warnings-as-errors", "-F", frameworks,
                "-framework", "Sparkle", "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                *sorted((ROOT / "src").glob("Settings*.swift")), ROOT / "src/Updates.swift",
                *sorted((ROOT / "src").glob("Finder*.swift")),
                *sorted((ROOT / "src/Archive").glob("*.swift")),
                *sorted((ROOT / "src/PGP").glob("*.swift")),
                ROOT / "tests/settings/main.swift", "-o", binary,
            ], check=True)
            subprocess.run(["codesign", "--force", "--sign", "-", app], check=True)
            result = subprocess.run([binary], check=True, timeout=20, text=True, stdout=subprocess.PIPE)
            self.assertIn("Settings tests passed", result.stdout)


if __name__ == "__main__":
    unittest.main()
