#!/usr/bin/env python3
"""Prepare GitHub release notes and a signed Sparkle feed for the built DMG."""
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

import sparkle

ROOT = Path(__file__).resolve().parents[1]
DIST = ROOT / "dist"
REPOSITORY = "https://github.com/iuxt/Dog"
STABLE = re.compile(r"v?[0-9]+\.[0-9]+\.[0-9]+")
VERSION_TITLE = re.compile(STABLE.pattern + r"(?:-[a-zA-Z0-9.-]+)?(?:\+[a-zA-Z0-9.-]+)?")
NS = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, encoding="utf-8").rstrip("\n")


def should_mark_latest(version, published_tags):
    def numeric(tag):
        return tuple(map(int, tag.lstrip("v").split(".")))

    current = numeric(version)
    return all(current > numeric(tag) for tag in published_tags if STABLE.fullmatch(tag))


def previous_tag(version):
    tags = [tag for tag in git("tag", "--merged", "HEAD").splitlines()
            if STABLE.fullmatch(tag) and tag not in (version, "v" + version)]
    if not tags:
        return None
    # Match exact stable tags, including lightweight tags, by distance from HEAD.
    return git("describe", "--tags", "--abbrev=0", "--candidates=" + str(len(tags)),
               *["--match=" + tag for tag in tags], "HEAD")


def changelog(version):
    previous = previous_tag(version)
    tag = "v" + version
    history = previous + "..HEAD" if previous else "HEAD"
    url = REPOSITORY + (f"/compare/{previous}...{tag}" if previous else f"/commits/{tag}")
    subjects = git("log", "--no-merges", "--format=%s", history).splitlines()
    entries = ["- " + s for s in subjects if s and not VERSION_TITLE.fullmatch(s.strip())][:100]
    sections = ["## 更新日志", "\n".join(entries) or "本次没有其他提交。", f"[完整提交记录]({url})"]
    extra = ROOT / "RELEASE_NOTES.md"
    if extra.is_file():
        sections.append(extra.read_text(encoding="utf-8").strip())
    return "\n\n".join(s for s in sections if s) + "\n"


def sign(version, body, key):
    dmg = DIST / f"Dog-{version}-macOS-universal.dmg"
    prefix = f"{REPOSITORY}/releases/download/v{version}/"
    with tempfile.TemporaryDirectory(dir=DIST) as tmp:
        sdk = Path(tmp) / "sdk"
        sparkle.unpack(sdk)
        archives = Path(tmp) / "archives"
        archives.mkdir()
        os.link(dmg, archives / dmg.name)
        notes = archives / dmg.with_suffix(".md").name
        notes.write_text(body, encoding="utf-8")

        def tool(name, *args):
            subprocess.run([sdk / "bin" / name, "--ed-key-file", "-", *args],
                           input=key, check=True)

        # The macOS Markdown renderer can display Sparkle's signing comment as literal text.
        tool("generate_appcast", "--download-url-prefix", prefix, "--release-notes-url-prefix", prefix,
             "--disable-signing-warning",
             "--full-release-notes-url", f"{REPOSITORY}/releases/tag/v{version}", archives)
        feed = archives / "appcast.xml"
        channel = ET.parse(feed).find("channel")
        if (channel is None or channel.findtext(NS + "bundleIdentifier") != "iuxt.dog"
                or channel.findtext("item/" + NS + "version") != version
                or channel.findtext("item/" + NS + "shortVersionString") != version
                or channel.find("item/description") is not None):
            raise ValueError("更新清单的应用、版本或更新日志不正确")
        link = channel.find("item/" + NS + "releaseNotesLink")
        if (link is None or link.text != prefix + notes.name
                or link.get(NS + "length") != str(notes.stat().st_size)
                or not link.get(NS + "edSignature")):
            raise ValueError("更新清单缺少正确的更新日志下载信息或签名")
        enclosure = channel.find("item/enclosure")
        if (enclosure is None or enclosure.get("url") != prefix + dmg.name
                or enclosure.get("length") != str(dmg.stat().st_size)
                or not enclosure.get(NS + "edSignature")):
            raise ValueError("更新清单缺少正确的 DMG 下载信息或签名")
        tool("sign_update", "--verify", dmg, enclosure.get(NS + "edSignature"))
        tool("sign_update", "--verify", notes, link.get(NS + "edSignature"))
        tool("sign_update", "--verify", feed)
        notes.replace(DIST / notes.name)
        feed.replace(DIST / feed.name)


def main():
    key = os.environ.pop("SPARKLE_PRIVATE_KEY", "").strip().encode()
    version = subprocess.check_output([ROOT / "scripts/version.py", "get"], text=True).strip()
    if sys.argv[1:] == ["--latest-flag"]:
        latest = should_mark_latest(version, sys.stdin.read().splitlines())
        print("--latest=true" if latest else "--latest=false")
        return
    changes = changelog(version)
    installation = (ROOT / ".github/installation.md").read_text(encoding="utf-8").strip()
    body = changes + "\n" + installation + "\n"
    if sys.argv[1:] == ["--notes-only"]:
        print(body, end="")
        return
    if sys.argv[1:]:
        sys.exit("用法：scripts/release.py [--notes-only | --latest-flag]")
    if not key:
        sys.exit("缺少 SPARKLE_PRIVATE_KEY，已停止发布")
    sign(version, changes, key)
    (DIST / "release.md").write_text(body, encoding="utf-8")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"准备发布失败：{error}")
