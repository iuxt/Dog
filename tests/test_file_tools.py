#!/usr/bin/env python3
"""Exercise the real bundled tools with disposable inputs and OpenPGP keys."""
from pathlib import Path
import platform
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import file_tools


class FileToolTests(unittest.TestCase):
    def test_round_trips(self):
        def sign(path, identity, identifier, entitlements=None):
            subprocess.run(["codesign", "--force", "--sign", "-", "--identifier", identifier, path], check=True)

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            contents = root / "Test.app/Contents"
            binary = contents / "MacOS/Test"
            binary.parent.mkdir(parents=True)
            (contents / "Resources").mkdir()
            info = {"CFBundleIdentifier": "iuxt.dog.tools-test", "CFBundleExecutable": "Test",
                    "CFBundlePackageType": "APPL"}
            (contents / "Info.plist").write_bytes(plistlib.dumps(info))
            with patch.object(file_tools.signing, "sign", sign):
                file_tools.embed(contents, [platform.machine()], "13.0", "-")
            subprocess.run(["swiftc", "-parse-as-library", "-warnings-as-errors",
                            "-target", platform.machine() + "-apple-macosx13.0",
                            ROOT / "src/FileToolTasks.swift", ROOT / "src/FinderFormWindow.swift",
                            ROOT / "src/FinderMenu.swift", ROOT / "src/FinderIPC.swift",
                            *sorted(p for p in (ROOT / "src/Archive").rglob("*.swift") if p.stem != "ArchiveView"),
                            *sorted(p for p in (ROOT / "src/PGP").glob("*.swift")
                                    if not p.stem.endswith(("Window", "Settings"))),
                            *sorted((ROOT / "tests/file_tools").glob("*.swift")), "-o", binary], check=True)
            subprocess.run([binary, root], check=True, timeout=90)


if __name__ == "__main__":
    unittest.main()
