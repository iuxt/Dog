#!/usr/bin/env python3
"""Exercise the SwiftUI settings with real Sparkle and an isolated preferences domain."""
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
import uuid
import zipfile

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
            # Simulate a failed import followed by a successful key listing without
            # letting any of the test windows access a real keyring.
            pgp = contents / "Helpers/dog-pgp"
            pgp.parent.mkdir()
            pgp.write_text("""#!/usr/bin/env python3
import json, sys
operation = json.load(sys.stdin)["operation"]
json.dump({"keys": []} if operation == "list" else {"error": "Invalid test input"}, sys.stdout)
""")
            pgp.chmod(0o755)
            subprocess.run(["codesign", "--force", "--sign", "-", pgp], check=True)
            for name in ("AppIcon.icns", "Lake.svg", "DogMenuTemplate.svg"):
                shutil.copy(ROOT / "Resources" / name, resources)
            shutil.copy(ROOT / "THIRD_PARTY_NOTICES.md", resources)
            info = plistlib.loads((ROOT / "Info.plist").read_bytes())
            info["CFBundleIdentifier"] = f"iuxt.dog.settings-test.{uuid.uuid4()}"
            info["CFBundleDisplayName"] = info["CFBundleName"] = "DogSettingsTest"
            (contents / "Info.plist").write_bytes(plistlib.dumps(info))
            with zipfile.ZipFile(root / "Test.ZIP", "w") as fixture:
                fixture.writestr("folder/hello.txt", "Dog archive preview")
                fixture.writestr("world.txt", "Second file")
            sparkle.unpack(root / "sdk")
            frameworks = contents / "Frameworks"
            frameworks.mkdir()
            (root / "sdk/Sparkle.framework").rename(frameworks / "Sparkle.framework")
            target = f"{platform.machine()}-apple-macosx{info['LSMinimumSystemVersion']}"
            subprocess.run([
                "swiftc", "-target", target, "-warnings-as-errors", "-F", frameworks,
                "-framework", "Sparkle", "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                *sorted((ROOT / "src").glob("Settings*.swift")), ROOT / "src/FileToolTasks.swift", ROOT / "src/Updates.swift",
                *sorted((ROOT / "src").glob("Finder*.swift")),
                *sorted((ROOT / "src/Archive").rglob("*.swift")),
                *sorted((ROOT / "src/PGP").glob("*.swift")),
                ROOT / "tests/settings/main.swift", "-o", binary,
            ], check=True)
            # Let the signed test executable act as both peers of the Finder socket.
            plugin = contents / "PlugIns/DogFinder.appex"
            plugin.parent.mkdir()
            plugin.symlink_to("../MacOS/Dog")
            subprocess.run(["codesign", "--force", "--sign", "-", app], check=True)
            result = subprocess.run([binary], check=True, timeout=30, text=True, stdout=subprocess.PIPE)
            self.assertIn("Settings tests passed", result.stdout)
            for trigger in ("menu", "queue"):
                marker = root / trigger
                subprocess.run([binary, marker], check=True, timeout=10)
                self.assertEqual(marker.read_text(), "cleaned")
            # update.sh requests termination from a separate process.
            marker = root / "external"
            with subprocess.Popen([binary, marker]) as worker:
                try:
                    deadline = time.monotonic() + 5
                    while not marker.exists() and time.monotonic() < deadline:
                        time.sleep(0.05)
                    self.assertEqual(marker.read_text(), "working")
                    subprocess.run(["swift", "-e", """
                        import AppKit
                        let pid = Int32(CommandLine.arguments[1])!
                        guard let app = NSRunningApplication(processIdentifier: pid),
                              app.bundleIdentifier == CommandLine.arguments[2], app.terminate() else { exit(1) }
                    """, str(worker.pid), info["CFBundleIdentifier"]], check=True, timeout=10)
                    self.assertEqual(worker.wait(timeout=8), 0)
                    self.assertEqual(marker.read_text(), "cleaned")
                finally:
                    if worker.poll() is None:
                        worker.kill()


if __name__ == "__main__":
    unittest.main()
