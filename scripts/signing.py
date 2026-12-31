#!/usr/bin/env python3
"""Select the same Apple Development identity for installation and packaging."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys

PIN = Path.home() / "Library/Application Support/Dog/signing-identity"
FINGERPRINT = re.compile(r"[a-fA-F0-9]{40}")
IDENTITY = re.compile(r'\s*\d+\)\s+([a-fA-F0-9]{40})\s+"(Apple Development: [^"]+)"')


def select_identity():
    keychain = os.environ.get("MACOS_SIGN_KEYCHAIN")
    requested = os.environ.get("MACOS_SIGN_IDENTITY")
    if not requested and not keychain and PIN.is_file():
        requested = PIN.read_text().rstrip("\n")
        if not FINGERPRINT.fullmatch(requested):
            raise ValueError(f"签名指纹文件无效，请用 MACOS_SIGN_IDENTITY 重新指定证书：{PIN}")
    if requested and FINGERPRINT.fullmatch(requested):
        requested = requested.upper()

    command = ["security", "find-identity", "-v", "-p", "codesigning"]
    if keychain:
        command.append(keychain)
    candidates = set()
    for line in subprocess.check_output(command, text=True).splitlines():
        match = IDENTITY.fullmatch(line)
        if match:
            fingerprint, name = match.groups()
            if not requested or requested in (fingerprint.upper(), name):
                candidates.add(fingerprint.upper())
    if not candidates:
        raise ValueError("找不到匹配的 Apple Development 身份，请检查 security find-identity -v -p codesigning")
    if len(candidates) > 1:
        raise ValueError("匹配到多个 Apple Development 身份，请用 MACOS_SIGN_IDENTITY 指定完整 SHA-1 指纹")
    return candidates.pop()


def requirement(identity, identifier):
    return f'identifier "{identifier}" and anchor apple generic and certificate leaf = H"{identity}"'


def verify(path, identity, identifier):
    subprocess.run(["codesign", "--verify", "--strict", "--deep", "-R=" + requirement(identity, identifier), path],
                   check=True)


def sign(path, identity, identifier=None, entitlements=None):
    command = ["codesign", "--force", "--timestamp=none", "--sign", identity]
    if entitlements:
        command += ["--entitlements", entitlements]
    if path.suffix != ".dmg":
        command += ["--options", "runtime"]
    if identifier:
        command += ["--identifier", identifier]
    subprocess.run([*command, path], check=True)
    if identifier:
        verify(path, identity, identifier)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify-app", type=Path)
    args = parser.parse_args()
    try:
        fingerprint = select_identity()
        if args.verify_app:
            verify(args.verify_app, fingerprint, "iuxt.dog")
        else:
            print(fingerprint)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"签名检查失败：{error}")
