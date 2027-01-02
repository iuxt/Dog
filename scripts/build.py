#!/usr/bin/env python3
"""Build a universal Dog DMG, or stage a local app for build.sh."""
import argparse
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys
import tempfile

import file_tools
import signing
import sparkle

ROOT = Path(__file__).resolve().parents[1]
DIST = ROOT / "dist"
VERSION = ROOT / "scripts/version.py"


def run(*args):
    subprocess.run(args, check=True, cwd=ROOT)


def compile_swift(binary, architectures, minimum, args):
    with tempfile.TemporaryDirectory() as tmp:
        slices = []
        for arch in architectures:
            target = f"{arch}-apple-macosx{minimum}"
            output = Path(tmp) / f"{binary.name}-{arch}"
            run("swiftc", "-O", "-whole-module-optimization", "-target", target,
                "-module-name", binary.name, *args, "-o", output)
            slices.append(output)
        if len(slices) == 1:
            shutil.copy(slices[0], binary)
        else:
            run("lipo", "-create", *slices, "-output", binary)
            actual = subprocess.check_output(["lipo", "-archs", binary], text=True).split()
            if set(actual) != set(architectures):
                raise ValueError("Dog 缺少所需架构")


def copy_finder_icons(resources):
    # The sandboxed Finder extension needs its own copy of the menu artwork.
    resources.mkdir()
    shutil.copy(ROOT / "Resources/DogMenuTemplate.svg", resources)
    shutil.copytree(ROOT / "Resources/FinderIcons", resources / "FinderIcons",
                    ignore=shutil.ignore_patterns(".*"))


def build_finder(contents, metadata, architectures, identity):
    source = ROOT / "src/FinderExtension"
    plugin = contents / "PlugIns/DogFinder.appex"
    binary = plugin / "Contents/MacOS/DogFinder"
    binary.parent.mkdir(parents=True)
    copy_finder_icons(plugin / "Contents/Resources")
    info = {key: metadata[key] for key in (
        "CFBundleVersion", "CFBundleShortVersionString", "LSMinimumSystemVersion")}
    info.update({
        "CFBundleIdentifier": "iuxt.dog.finder",
        # The sandbox cannot read the containing app to derive its signing requirement.
        "DogHostRequirement": signing.requirement(identity, metadata["CFBundleIdentifier"]),
        "CFBundleExecutable": binary.name,
        "CFBundleName": "DogFinder",
        "CFBundleDisplayName": "Dog",
        "CFBundlePackageType": "XPC!",
        "LSUIElement": True,
        "NSExtension": {
            "NSExtensionPointIdentifier": "com.apple.FinderSync",
            "NSExtensionPrincipalClass": "DogFinder.DogFinder",
            "NSExtensionAttributes": {},
        },
    })
    (plugin / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    compile_swift(binary, architectures, info["LSMinimumSystemVersion"], [
        "-application-extension", "-DFINDER_EXTENSION", "-Xlinker", "-e", "-Xlinker", "_NSExtensionMain",
        ROOT / "src/FinderMenu.swift", ROOT / "src/FinderIcons.swift",
        ROOT / "src/FinderIPC.swift", source / "FinderSync.swift",
    ])
    signing.sign(plugin, identity, info["CFBundleIdentifier"], source / "Finder.entitlements")


def build_app(app, info, architectures, identity):
    contents = app / "Contents"
    resources = contents / "Resources"
    binary = contents / "MacOS/Dog"
    app.mkdir()
    binary.parent.mkdir(parents=True)
    copy_finder_icons(resources)
    shutil.copyfile(info, contents / "Info.plist")
    for source in ("Resources/Lake.svg", "Karabiner-Elements.json", "sync_rules.py", "THIRD_PARTY_NOTICES.md"):
        shutil.copy(ROOT / source, resources)
    metadata = plistlib.loads(info.read_bytes())
    minimum = metadata["LSMinimumSystemVersion"]
    if "CFBundleIconName" in metadata:
        run("xcrun", "actool", ROOT / "Resources/AppIcon.icon", "--compile", resources,
            "--platform", "macosx", "--target-device", "mac", "--minimum-deployment-target",
            minimum, "--app-icon", "AppIcon", "--output-partial-info-plist",
            app.parent / "icon.plist", "--output-format", "human-readable-text",
            "--warnings", "--errors")
    else:
        shutil.copy(ROOT / "Resources/AppIcon.icns", resources)
    sparkle.embed(contents, identity)
    file_tools.embed(contents, architectures, minimum, identity)
    build_finder(contents, metadata, architectures, identity)
    compile_swift(binary, architectures, minimum, [
        *sorted((ROOT / "src").glob("*.swift")),
        *sorted((ROOT / "src/Archive").rglob("*.swift")),
        *sorted((ROOT / "src/PGP").glob("*.swift")),
        "-F", contents / "Frameworks", "-framework", "Sparkle",
        "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
        "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__notices",
        "-Xlinker", ROOT / "THIRD_PARTY_NOTICES.md",
    ])
    signing.sign(app, identity, "iuxt.dog")


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--no-check", action="store_true", help="跳过版本一致性校验")
    parser.add_argument("--stage-app", type=Path, help="仅供 build.sh 构建本机应用")
    args = parser.parse_args()
    version = subprocess.check_output([VERSION, "get"], text=True).strip()
    if not args.no_check:
        run(VERSION, "check")
    if sys.platform != "darwin":
        sys.exit("Dog 仅支持在 macOS 构建")
    identity = signing.select_identity()
    if args.stage_app:
        app = args.stage_app.resolve()
        build_app(app, app.parent / "Info.plist", [platform.machine()], identity)
        return

    DIST.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=DIST) as tmp:
        stage = Path(tmp) / "image"
        stage.mkdir()
        app = stage / "Dog.app"
        build_app(app, ROOT / "Info.plist", ["arm64", "x86_64"], identity)
        actual = subprocess.check_output([app / "Contents/MacOS/Dog", "--version"], text=True)
        if not args.no_check and actual.strip() != version:
            raise ValueError("打包后的版本与 VERSION 不一致")
        (stage / "Applications").symlink_to("/Applications")
        dmg = Path(tmp) / f"Dog-{version}-macOS-universal.dmg"
        run("hdiutil", "create", "-volname", f"Dog {version}", "-srcfolder", stage,
            "-fs", "APFS", "-format", "ULFO", dmg)
        signing.sign(dmg, identity, "iuxt.dog.dmg")
        run("hdiutil", "verify", dmg)
        print(dmg.replace(DIST / dmg.name))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"构建失败：{error}")
