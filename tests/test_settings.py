#!/usr/bin/env python3
"""Exercise the SwiftUI settings with real Sparkle and an isolated preferences domain."""
from pathlib import Path
import base64
import os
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
import zlib

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import sparkle
from build import copy_finder_icons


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
            copy_finder_icons(resources)
            # Only the UI fixtures can be "decrypted". Never access a real keyring.
            pgp = contents / "Helpers/dog-pgp"
            pgp.parent.mkdir()
            pgp.write_text("""#!/usr/bin/env python3
import json, os, sys
request = json.load(sys.stdin)
operation = request["operation"]
keys = []
key_mode = os.environ.get("DOG_TEST_PGP_KEYS")
if key_mode:
    marker = os.environ["DOG_KARABINER_CONFIG"] + ".verified"
    trust = "verified" if os.path.isfile(marker) else "unverified"
    keys = [dict(fingerprint=letter * 40, keyID=letter * 16, subkeyIDs=[], validity="valid",
                 identityTrust="own" if own else trust,
                 canEncrypt=True, canSign=own, hasSecret=own, hasEncryptionSecret=own,
                 signingPassphraseRequired=own and key_mode == "locked",
                 identities=[dict(value=name, usable=True)])
            for letter, name, own in [("A", "Alice <a@example.org>", True), ("B", "Bob <b@example.org>", False)]]
    if key_mode == "self":
        keys = [key for key in keys if key["hasSecret"]]
name = os.path.basename(request.get("input", ""))
if operation == "list":
    response = {"keys": keys}
elif operation == "setVerification":
    assert request["fingerprints"] == ["B" * 40] and request["identity"] == "Bob <b@example.org>"
    if request["verified"]:
        open(marker, "x").close()
    else:
        os.remove(marker)
    response = {}
elif operation == "protect" and request.get("compressZIP"):
    response = {"code": "zipCompressionUnsupported"}
elif operation == "protect" and request.get("signingKey") and key_mode == "stale":
    response = {"code": "signingPassphraseRequired"}
elif operation == "protect" and key_mode == "locked" and request.get("signingPassphrase") == "wrong":
    response = {"code": "signingKeyUnlockFailed"}
elif operation == "protect" and key_mode == "partial":
    if os.path.basename(request["files"][0]) == "sample.gpg":
        with open(request["output"], "x") as output:
            output.write("fixture")
        response = {}
    else:
        response = {"code": "keyNotFound"}
elif operation == "verify" and name == "invoice.pdf" and request["signature"] == request["input"] + ".sig":
    signature = dict(keyID="A" * 16, status="valid", fingerprint="A" * 40, identityTrust="unverified")
    response = {"report": dict(recipientIDs=[], signatures=[signature], symmetric=False, needsPassphrase=False,
                               missingSecretKey=False, integrityFailed=False, invalidData=False,
                               hasEncryptedData=False, hasPlaintext=False, diagnostics="")}
elif operation in ("inspect", "decrypt") and name in ("ready.pgp", "locked.pgp", "missing-key.pgp"):
    success = operation == "decrypt" and (name == "ready.pgp" or
                                         (name == "locked.pgp" and request.get("password") == "fixture"))
    if success:
        with open(request["output"], "w") as output:
            output.write("fixture")
    response = {"report": dict(recipientIDs=[], signatures=[], symmetric=name != "missing-key.pgp",
                               needsPassphrase=name == "locked.pgp" and not success, missingSecretKey=name == "missing-key.pgp",
                               integrityFailed=False, invalidData=False, hasEncryptedData=True,
                               hasPlaintext=success, diagnostics="")}
else:
    response = {"error": "Invalid test input"}
json.dump(response, sys.stdout)
""")
            pgp.chmod(0o755)
            subprocess.run(["codesign", "--force", "--sign", "-", pgp], check=True)
            sevenzip = contents / "Helpers/7zz"
            shutil.copy(ROOT / "Vendor/7zip/7zz", sevenzip)
            subprocess.run(["codesign", "--force", "--sign", "-", sevenzip], check=True)
            for name in ("AppIcon.icns", "Lake.svg"):
                shutil.copy(ROOT / "Resources" / name, resources)
            for name in ("THIRD_PARTY_NOTICES.md", "sync_rules.py", "Karabiner-Elements.json"):
                shutil.copy(ROOT / name, resources)
            info = plistlib.loads((ROOT / "Info.plist").read_bytes())
            info["CFBundleIdentifier"] = f"iuxt.dog.settings-test.{uuid.uuid4()}"
            info["CFBundleDisplayName"] = info["CFBundleName"] = "DogSettingsTest"
            (contents / "Info.plist").write_bytes(plistlib.dumps(info))
            with zipfile.ZipFile(root / "Test.ZIP", "w") as fixture:
                fixture.writestr("folder/hello.txt", "Dog archive preview")
                fixture.writestr("table.csv", 'Name,Count\n"Dog\nApp",2')
                # One black 16x16 H.264 frame, no audio. Exercise the actual AVPlayer preview.
                fixture.writestr("video.mp4", zlib.decompress(base64.b64decode("""
                    eNpjYGBQSCupLMgszs9lYGBiANFAbJRYlmyYW2BiyMDAwJFWlJoKpGVyUxJLgLRAakcLg+j/f99P
                    vj+w7PXt+41AfR9y8/PLgHI5uWUZKQwogPkFGDMygBACMKKqQuc7MOAFTEBkX1KUmA1kx5Rkg+1k
                    xjQNZDd+e7DaKwDFDAwqqSklxSC/p+YUlyB0QM0F62XcnpuSmQhkKOSmoPvdAYxDj4A5uhkpOUUw
                    mbLMlFRklWFAfr5HYl5KTipIDWNSbmZeGpAhUpYLNhTZmSopEDmZlKLUNCRv8JQW5ShA2IxKxSVJ
                    OUD2vuKS4hQkNetAEYsjKECeFmDwANIeMBU8PkD1CjmZSRVGZibYIkLi/38gaQJU5cyYwsD1/yGD
                    eDqQXnMz7oALKEpYQASHjce0CEYGtozXj08rHfj74wfYroLE4gKoK0BYJKmkCBbEC2CmF5eAg58B
                    oQ4cQTJAXyWjiiPMAcpVQeVEEGLJ+UjqDYDYtjSlBBRtprmpYBoEFJGjCBitRYkFBTnI3uXIBKYD
                    AIBIc3s=
                """)))
            with zipfile.ZipFile(root / "Nested.zip", "w") as nested:
                nested.writestr("a/" * 20 + "leaf.txt", "Deeply nested file")
            for name in ("first.txt", "second.txt"):
                (root / name).write_text("Encrypted preview fixture")
            subprocess.run(["/usr/bin/zip", "-q", "-P", "fixture", "locked.zip", "first.txt", "second.txt"],
                           cwd=root, check=True)
            sparkle.unpack(root / "sdk")
            frameworks = contents / "Frameworks"
            frameworks.mkdir()
            (root / "sdk/Sparkle.framework").rename(frameworks / "Sparkle.framework")
            target = f"{platform.machine()}-apple-macosx{info['LSMinimumSystemVersion']}"
            subprocess.run([
                "swiftc", "-target", target, "-warnings-as-errors", "-F", frameworks,
                "-framework", "Sparkle", "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                *sorted((ROOT / "src").glob("Settings*.swift")), ROOT / "src/FileToolTasks.swift", ROOT / "src/Updates.swift",
                ROOT / "src/CommandSocket.swift", ROOT / "src/KeepAwake.swift",
                *sorted((ROOT / "src").glob("Finder*.swift")),
                *sorted((ROOT / "src/Archive").rglob("*.swift")),
                *sorted((ROOT / "src/PGP").glob("*.swift")),
                *sorted((ROOT / "tests/settings").glob("*.swift")), "-o", binary,
            ], check=True)
            # Let the signed test executable act as both peers of the Finder socket.
            plugin = contents / "PlugIns/DogFinder.appex"
            plugin.parent.mkdir()
            plugin.symlink_to("../MacOS/Dog")
            subprocess.run(["codesign", "--force", "--sign", "-", app], check=True)
            config = root / "karabiner.json"
            config.write_text('{"profiles":[{"name":"Test","selected":true},{"name":"Other"}]}')
            env = dict(os.environ, DOG_KARABINER_CONFIG=str(config), DOG_KARABINER_ASSETS_DIR=str(root / "assets"),
                       DOG_SOCKET="/tmp/dog-settings-test.sock")
            result = subprocess.run([binary], check=True, timeout=40, text=True, stdout=subprocess.PIPE, env=env)
            self.assertIn("Settings tests passed", result.stdout)
            for trigger in ("menu", "queue"):
                marker = root / trigger
                subprocess.run([binary, marker], check=True, timeout=10)
                self.assertEqual(marker.read_text(), "cleaned")
            # build.sh requests termination from a separate process.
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
