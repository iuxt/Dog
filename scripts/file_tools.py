"""Build the bundled file tools for the same architectures as Dog."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

import signing

VENDOR = Path(__file__).resolve().parents[1] / "Vendor"


def build_pgp(output, licenses, architectures):
    source = VENDOR / "OpenPGP"
    env = dict(os.environ, GOWORK="off", CGO_ENABLED="0", GOOS="darwin")
    env["PATH"] += ":/opt/homebrew/bin:/usr/local/go/bin:/usr/local/bin"
    if not shutil.which("go", path=env["PATH"]):
        raise ValueError("构建 OpenPGP 需要 Go 1.26.12 或更新版本")

    def go(*args, **overrides):
        return subprocess.check_output(["go", *args], cwd=source, text=True,
                                       env=dict(env, **overrides)).strip()

    with tempfile.TemporaryDirectory() as tmp:
        slices = []
        for arch in architectures:
            binary = Path(tmp) / arch
            go("build", "-mod=readonly", "-trimpath", "-buildvcs=false", "-ldflags=-s -w",
               "-o", binary, ".", GOARCH={"x86_64": "amd64", "arm64": "arm64"}[arch])
            slices.append(binary)
        if len(slices) == 1:
            shutil.copy(slices[0], output)
        else:
            subprocess.run(["lipo", "-create", *slices, "-output", output], check=True)

    licenses.mkdir()
    root = Path(go("env", "GOROOT"))
    modules = {"Go": root if (root / "LICENSE").is_file() else root.parent}
    deps = go("list", "-mod=readonly", "-deps", "-f",
              "{{with .Module}}{{if not .Main}}{{.Path}} {{.Dir}}{{end}}{{end}}", ".")
    for line in set(deps.splitlines()) - {""}:
        name, directory = line.split(" ", 1)
        modules[name.replace("/", "-")] = Path(directory)
    for label, folder in modules.items():
        shutil.copyfile(folder / "LICENSE", licenses / (label + "-LICENSE"))
        if (folder / "PATENTS").exists():
            shutil.copyfile(folder / "PATENTS", licenses / (label + "-PATENTS"))


def embed(contents, architectures, minimum, identity):
    helpers = contents / "Helpers"
    helpers.mkdir()
    resources = contents / "Resources"
    shutil.copy(VENDOR / "Cat-LICENSE", resources)
    for name, files in {
        "7zip": ("License.txt", "COPYING.LESSER", "README.md", "7zip-26.06-src.tar.xz", "7z.sfx"),
        "pigz": ("LICENSE.txt", "README.md")
    }.items():
        (resources / name).mkdir()
        for filename in files:
            shutil.copy(VENDOR / name / filename, resources / name)

    seven = VENDOR / "7zip/7zz"
    if hashlib.sha256(seven.read_bytes()).hexdigest() != "b190ccc5220ac0f77fd739bde72639ef6dcd0a4644e56729d70b850a017aa74d":
        raise ValueError("7-Zip 校验失败")
    shutil.copy(seven, helpers / "7zz")
    subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-O3", "-DNOZOPFLI",
                    *(flag for arch in architectures for flag in ("-arch", arch)),
                    "-mmacosx-version-min=" + minimum, "pigz.c", "yarn.c", "try.c",
                    "-lz", "-lpthread", "-o", helpers / "pigz"], cwd=VENDOR / "pigz", check=True)
    build_pgp(helpers / "dog-pgp", resources / "OpenPGP", architectures)
    for name in ("7zz", "pigz", "dog-pgp"):
        signing.sign(helpers / name, identity, "iuxt.dog." + name,
                     VENDOR / "7zip/7zz.entitlements" if name == "7zz" else None)
