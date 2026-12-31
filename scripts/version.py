#!/usr/bin/env python3
"""Manage Dog's version without reformatting the bundle manifest."""
import argparse
import os
from pathlib import Path
import plistlib
import re
import stat
import sys
import tempfile
from xml.parsers.expat import ExpatError

ROOT = Path(__file__).resolve().parents[1]
VERSION = ROOT / "VERSION"
INFO = ROOT / "Info.plist"
KEYS = ("CFBundleShortVersionString", "CFBundleVersion")
PARTS = ("major", "minor", "patch")


def parse(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9]{1,5}(?:\.[0-9]{1,5}){2}", value):
        raise ValueError(f"无效版本号 {value!r}，需要 major.minor.patch")
    parts = list(map(int, value.split(".")))
    if max(parts) > 65534 or ".".join(map(str, parts)) != value:
        raise ValueError("版本号各段必须在 0 到 65534 之间，且无多余前导零")
    return parts


def manifest(data, version):
    info = plistlib.loads(data)
    if not isinstance(info, dict) or info.get("CFBundleIdentifier") != "iuxt.dog":
        raise ValueError("Info.plist 不是 Dog 应用清单")
    text = data.decode("utf-8")
    for key in KEYS:
        value = info.get(key)
        parse(value)
        pattern = rf"(<key>{key}</key>\s*<string>){re.escape(value)}(</string>)"
        if text.count(f"<key>{key}</key>") != 1:
            raise ValueError(f"Info.plist 必须包含唯一的 {key}")
        text, count = re.subn(pattern, rf"\g<1>{version}\g<2>", text)
        if count != 1:
            raise ValueError(f"Info.plist 中的 {key} 格式错误")
    result = text.encode()
    if plistlib.loads(result) != dict(info, **dict.fromkeys(KEYS, version)):
        raise ValueError("Info.plist 更新校验失败")
    return result


def replace_files(changes):
    # Stage every write before replacing either file. Keep the old bytes for rollback.
    with tempfile.TemporaryDirectory(dir=ROOT) as directory:
        staged = Path(directory)
        for path, (original, new) in changes.items():
            if path.is_symlink() or not path.is_file():
                raise ValueError(f"无法更新 {path.name}")
            for prefix, data in (("old-", original), ("new-", new)):
                tmp = staged / (prefix + path.name)
                tmp.write_bytes(data)
                tmp.chmod(stat.S_IMODE(path.stat().st_mode))
        replaced = []
        try:
            for path in changes:
                os.replace(staged / ("new-" + path.name), path)
                replaced.append(path)
        except OSError:
            for path in replaced:
                os.replace(staged / ("old-" + path.name), path)
            raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["get", "check", "sync"] + ["bump-" + p for p in PARTS])
    command = parser.parse_args().command
    raw = VERSION.read_bytes()
    current = re.sub(r"\r?\n\Z", "", raw.decode("ascii"))
    parts = parse(current)
    if command == "get":
        print(current)
        return
    version = current
    if command.startswith("bump-"):
        index = PARTS.index(command[5:])
        parts[index] += 1
        parts[index + 1:] = [0] * (2 - index)
        version = ".".join(map(str, parts))
        parse(version)

    info = INFO.read_bytes()
    files = {INFO: (info, manifest(info, version)),
             VERSION: (raw, version.encode() + raw[len(current):])}
    changes = {p: pair for p, pair in files.items() if pair[0] != pair[1]}
    if changes and command == "check":
        raise ValueError("Info.plist 与 VERSION 不一致，请运行 ./scripts/version.py sync")
    if changes:
        replace_files(changes)
    print(version)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, ExpatError, plistlib.InvalidFileException) as error:
        sys.exit(f"版本校验失败：{error}")
