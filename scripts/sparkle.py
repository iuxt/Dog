"""Fetch the pinned Sparkle distribution, including its signing tools."""
import hashlib
from pathlib import Path
import shutil
import subprocess
import tempfile

import signing

CACHE = Path(__file__).resolve().parents[1] / ".build"
VERSION = "2.11.2"
SHA256 = "5bf1bedbee125ed4de7fa2499969976ba5bd8e2a5bd0c2e3a6ad8757178ac528"


def unpack(destination):
    CACHE.mkdir(exist_ok=True)
    archive = CACHE / f"Sparkle-{VERSION}.tar.xz"
    if not archive.exists():
        url = f"https://github.com/sparkle-project/Sparkle/releases/download/{VERSION}/{archive.name}"
        with tempfile.TemporaryDirectory(dir=CACHE) as tmp:
            download = Path(tmp) / archive.name
            subprocess.run(["curl", "-fsSL", "--retry", "3", "-o", download, url], check=True)
            download.replace(archive)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != SHA256:
        raise ValueError(f"Sparkle 校验失败，请删除 {archive} 后重试")
    destination.mkdir()
    subprocess.run(["tar", "-xf", archive, "-C", destination], check=True)


def embed(contents, identity):
    with tempfile.TemporaryDirectory() as tmp:
        sdk = Path(tmp) / "sdk"
        unpack(sdk)
        shutil.copyfile(sdk / "LICENSE", contents / "Resources/Sparkle-LICENSE.txt")
        framework = contents / "Frameworks/Sparkle.framework"
        shutil.copytree(sdk / "Sparkle.framework", framework, symlinks=True)
    # Hardened Runtime requires the loaded framework to share Dog's team.
    signing.sign(framework, identity)
