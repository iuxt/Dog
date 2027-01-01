"""Offline regression tests for versioning and the release history."""
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name)
        shutil.copytree(ROOT / "scripts", self.repo / "scripts")
        (self.repo / ".github").mkdir()
        shutil.copy(ROOT / ".github/installation.md", self.repo / ".github")
        self.version = self.repo / "VERSION"
        self.info = self.repo / "Info.plist"
        shutil.copy(ROOT / "Info.plist", self.info)
        self.version.write_bytes(b"1.2.3\r\n")
        self.command("version.py", "sync")

    def command(self, name, *args, success=True):
        result = subprocess.run([self.repo / "scripts" / name, *args], cwd=self.repo.parent,
                                text=True, capture_output=True)
        self.assertEqual(result.returncode == 0, success, result.stderr)
        return result.stdout.strip() if success else result.stderr

    def test_latest_release_never_regresses(self):
        for tags, expected in [("", "true"), ("v1.2.2\n1.1.99\nv2.0.0-beta.1", "true"),
                               ("v1.2.3", "false"), ("v1.10.0\nv1.2.1", "false"), ("2.0.0", "false")]:
            flag = subprocess.check_output([self.repo / "scripts/release.py", "--latest-flag"],
                                           text=True, input=tags)
            self.assertEqual(flag.strip(), "--latest=" + expected)

    def test_bumps_and_newlines(self):
        for action, version in (("patch", "1.2.4"), ("minor", "1.3.0"), ("major", "2.0.0")):
            self.command("version.py", "bump-" + action)
            self.assertEqual(self.version.read_bytes(), version.encode() + b"\r\n")
            self.assertNotIn(b"\r", self.info.read_bytes())
            info = plistlib.loads(self.info.read_bytes())
            for key in ("CFBundleVersion", "CFBundleShortVersionString"):
                self.assertEqual(info[key], version)
            self.assertEqual(self.command("version.py", "get"), version)
            self.command("version.py", "check")

        self.info.write_bytes(self.info.read_bytes().replace(b"\n", b"\r\n"))
        self.version.write_bytes(b"4.5.6\n")
        old = self.info.read_bytes()
        self.command("version.py", "check", success=False)
        self.assertEqual(self.info.read_bytes(), old)
        self.command("version.py", "sync")
        self.assertEqual(self.info.read_bytes(), old.replace(b"2.0.0", b"4.5.6"))
        self.assertEqual(self.version.read_bytes(), b"4.5.6\n")

    def test_preflight_and_limits(self):
        original = self.info.read_bytes()
        for bad in ("1.2", "-1.2.3", "1.2.3-rc", "1.0.65535", "1.2.3\n\n", "1. 2.3"):
            self.version.write_text(bad)
            self.command("version.py", "sync", success=False)
            self.assertEqual(self.info.read_bytes(), original)
        self.version.write_text("65534.65534.65534")
        for part in ("major", "minor", "patch"):
            self.command("version.py", "bump-" + part, success=False)
            self.assertEqual(self.version.read_text(), "65534.65534.65534")
            self.assertEqual(self.info.read_bytes(), original)
        self.version.write_text("1.2.3")
        for broken in (original.replace(b"CFBundleVersion", b"Missing"),
                       original.replace(b"</dict>", b"<key>CFBundleVersion</key><string>1.2.3</string></dict>"),
                       original.replace(b"1.2.3", b"bad", 1), original[:-12]):
            self.info.write_bytes(broken)
            self.command("version.py", "bump-major", success=False)
            self.assertEqual(self.version.read_text(), "1.2.3")
            self.assertEqual(self.info.read_bytes(), broken)

    def test_check_precedes_build_and_requires_explicit_opt_out(self):
        self.version.write_text("3.2.1")
        message = self.command("build.py", success=False)
        self.assertIn("version.py sync", message)
        self.assertFalse((self.repo / "dist").exists())
        self.command("build.py", "--no", success=False)
        message = self.command("build.py", "--no-check", success=False)
        self.assertNotIn("version.py sync", message)  # fixture lacks the client source
        self.assertEqual(self.command("version.py", "get"), "3.2.1")

    def test_signing_identity_and_ci_isolation(self):
        first, other = "A1" * 20, "B2" * 20
        security = self.repo / "security"
        security.write_text("""#!/bin/sh
test "$*" = "find-identity -v -p codesigning${MACOS_SIGN_KEYCHAIN:+ $MACOS_SIGN_KEYCHAIN}" || exit 2
cat "$HOME/identities"
""")
        security.chmod(0o755)
        identities = self.repo / "identities"
        identities.write_text(f'  1) {first} "Apple Development: First"\n'
                              f'  2) {other} "Apple Development: Other"\n')
        pin = self.repo / "Library/Application Support/Dog/signing-identity"
        pin.parent.mkdir(parents=True)
        with patch.dict(os.environ, HOME=str(self.repo), PATH=str(self.repo) + os.pathsep + os.environ["PATH"],
                        MACOS_SIGN_IDENTITY="", MACOS_SIGN_KEYCHAIN=""):
            self.assertIn("多个", self.command("signing.py", success=False))
            pin.write_text(first.lower())
            self.assertEqual(self.command("signing.py"), first)
            os.environ["MACOS_SIGN_IDENTITY"] = "Apple Development: Other"
            self.assertEqual(self.command("signing.py"), other)
            os.environ["MACOS_SIGN_IDENTITY"] = "-"
            self.command("signing.py", success=False)
            os.environ["MACOS_SIGN_IDENTITY"] = ""
            pin.write_text("invalid")
            self.assertIn("指纹文件无效", self.command("signing.py", success=False))
            os.environ["MACOS_SIGN_KEYCHAIN"] = str(self.repo / "CI.keychain-db")
            identities.write_text(f'  1) {other} "Apple Development: Other"\n')
            self.assertEqual(self.command("signing.py"), other)
            identities.write_text("")
            self.assertIn("找不到匹配", self.command("signing.py", success=False))
            if sys.platform == "darwin":
                self.assertIn("找不到匹配", self.command("build.py", "--no-check", success=False))
                self.assertFalse((self.repo / "dist").exists())

    def test_ci_requires_both_secrets(self):
        with patch.dict(os.environ, MACOS_CERTIFICATE_P12="", MACOS_CERTIFICATE_PASSWORD=""):
            self.assertIn("Missing MACOS_CERTIFICATE_P12", self.command("ci-build.sh", success=False))
            os.environ["MACOS_CERTIFICATE_P12"] = "placeholder"
            self.assertIn("Missing MACOS_CERTIFICATE_PASSWORD", self.command("ci-build.sh", success=False))

    def git(self, *args):
        subprocess.run(["git", "-c", "user.name=Dog", "-c", "user.email=dog@example.org",
                        "-c", "commit.gpgSign=false", "-c", "tag.gpgSign=false", *args],
                       cwd=self.repo, capture_output=True, check=True)

    def commit(self, subject):
        self.git("commit", "--allow-empty", "-m", subject)

    def test_release_range_and_fallbacks(self):
        self.git("init", "-b", "main")
        self.commit("initial")
        self.git("tag", "v0.9.0-beta.2")
        self.commit("first change")
        first = self.command("release.py", "--notes-only")
        self.assertIn("- first change\n- initial", first)
        self.assertIn("/commits/v1.2.3", first)
        self.git("tag", "1.0.0")
        self.git("checkout", "-b", "feature")
        self.commit("feature #23")
        self.git("checkout", "main")
        self.git("merge", "--no-ff", "feature", "-m", "merge title")
        self.git("tag", "v1.2.3-rc.1")
        self.commit("fix: 中文 & spaces")
        self.commit("1.2.2")
        self.commit("1.2.3-beta.1")
        self.commit("v1.2.3")
        (self.repo / "RELEASE_NOTES.md").write_text("补充说明")
        body = self.command("release.py", "--notes-only")
        self.assertIn("- fix: 中文 & spaces\n- feature #23", body)
        self.assertIn("/compare/1.0.0...v1.2.3", body)
        self.assertIn("补充说明", body)
        self.assertIn("## 安装说明", body)
        for excluded in ("merge title", "first change", "- v1.2.3", "- 1.2.2", "- 1.2.3-beta.1"):
            self.assertNotIn(excluded, body)

    def test_limit_after_filtering(self):
        self.git("init", "-b", "main")
        for i in range(102):
            self.commit(f"change {i}")
        self.commit("v1.2.3")
        body = self.command("release.py", "--notes-only")
        self.assertEqual(body.count("- change "), 100)
        self.assertIn("- change 101\n- change 100", body)
        self.assertNotIn("- change 1\n", body)

    def test_signed_changelog_is_published_separately(self):
        self.git("init", "-b", "main")
        self.commit("修复显示问题")
        dist = self.repo / "dist"
        dist.mkdir()
        name = "Dog-1.2.3-macOS-universal"
        (dist / (name + ".dmg")).write_bytes(b"DMG")
        # Stand in for the SDK so this test needs neither a network nor a signing identity.
        (self.repo / "scripts/sparkle.py").write_text("""
from pathlib import Path
def unpack(sdk):
    sdk.mkdir()
    (sdk / "bin").symlink_to(Path.cwd())
""")
        generator = self.repo / "generate_appcast"
        generator.write_text('''#!/usr/bin/env python3
from pathlib import Path
import sys
assert "--embed-release-notes" not in sys.argv
prefix = sys.argv[sys.argv.index("--release-notes-url-prefix") + 1]
root = Path(sys.argv[-1])
notes = next(root.glob("*.md"))
dmg = next(root.glob("*.dmg"))
(root / "appcast.xml").write_text(f"""<rss xmlns:s="http://www.andymatuschak.org/xml-namespaces/sparkle">
<channel><s:bundleIdentifier>iuxt.dog</s:bundleIdentifier><item>
<s:version>1.2.3</s:version><s:shortVersionString>1.2.3</s:shortVersionString>
<s:releaseNotesLink s:edSignature="notes" s:length="{notes.stat().st_size}">{prefix}{notes.name}</s:releaseNotesLink>
<enclosure url="{prefix}{dmg.name}" length="3" s:edSignature="dmg"/>
</item></channel></rss>""")
''')
        generator.chmod(0o755)
        verifier = self.repo / "sign_update"
        verifier.write_text("""#!/bin/sh
test "$3" = "--verify" || exit 1
echo "$(basename "$4") $5" >> verified
""")
        verifier.chmod(0o755)
        with patch.dict(os.environ, SPARKLE_PRIVATE_KEY="test"):
            subprocess.run([self.repo / "scripts/release.py"], cwd=self.repo, check=True)
        notes = (dist / (name + ".md")).read_text()
        self.assertIn("- 修复显示问题", notes)
        self.assertNotIn("## 安装说明", notes)
        self.assertIn("## 安装说明", (dist / "release.md").read_text())
        self.assertNotIn("- 修复显示问题", (dist / "appcast.xml").read_text())
        self.assertIn(name + ".md notes", (self.repo / "verified").read_text().splitlines())


if __name__ == "__main__":
    unittest.main(verbosity=2)
