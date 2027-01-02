#!/usr/bin/env python3
"""Run isolated macOS benchmarks against optimized Dog sources. No installed app needed."""
import argparse
from collections import defaultdict
from functools import partial
import hashlib
import json
import math
from pathlib import Path
import platform
import plistlib
import random
import shutil
from statistics import median
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def build(root):
    contents = root / "Benchmark.app/Contents"
    binary = contents / "MacOS/Benchmark"
    binary.parent.mkdir(parents=True)
    (contents / "Helpers").mkdir()
    (contents / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "iuxt.dog.benchmark", "CFBundleExecutable": binary.name,
        "CFBundlePackageType": "APPL",
    }))
    shutil.copy(ROOT / "Vendor/7zip/7zz", contents / "Helpers/7zz")
    src = ROOT / "src"
    archive = src / "Archive"
    subprocess.run(["swiftc", "-O", "-whole-module-optimization", "-warnings-as-errors", "-parse-as-library",
                    "-target", platform.machine() + "-apple-macosx13.0",
                    src / "CommandSocket.swift", src / "FinderMenu.swift", src / "FinderFiles.swift",
                    src / "FinderIPC.swift", archive / "Browser/ArchiveBrowserIndex.swift",
                    *sorted(p for p in archive.glob("*.swift") if "View" not in p.stem
                            and p.stem not in ("ArchiveFormState", "ArchiveEditor")),
                    *sorted((ROOT / "tests/performance").glob("*.swift")), "-o", binary], check=True)
    return binary


def measure(root, binary, runs, label, *args, mib=None):
    samples = defaultdict(list)
    for _ in range(runs):
        result = subprocess.run([binary, *map(str, args)], cwd=root, text=True,
                                stdout=subprocess.PIPE, check=True, timeout=120)
        for line in result.stdout.splitlines():
            name, value = line.split()
            samples[name].append(float(value))
    rss = max(samples.pop("peak_rss_mib"))
    if "attempted" in samples:
        sent = int(sum(samples.pop("attempted")))
        received = int(sum(samples.pop("received")))
        rejected = int(sum(samples.pop("rejected")))
        rate = median(samples.pop("received_per_s"))
        print(f"{label:22} {received:,}/{sent:,} received, {rejected:,} rejected "
              f"({rejected/sent:.2%}), median {rate:,.0f}/s, process RSS peak {rss:.1f} MiB", flush=True)
    for name, values in samples.items():
        values.sort()
        n, ms = len(values), median(values)
        tail = "".join(f"  p{q} {values[math.ceil(q*n/100)-1]:.4f}" for q in (95, 99)
                       if n >= (20 if q == 95 else 100))
        speed = f"  {1000*mib/ms:.1f} MiB/s" if mib else ""
        print(f"{label:22} {name:15} n={n:<6} median {ms:.4f}{tail} ms{speed}"
              f"  process RSS peak {rss:.1f} MiB", flush=True)


def benchmark(root, runs):
    run = partial(measure, root, build(root), runs)
    rules = json.loads((ROOT / "Karabiner-Elements.json").read_text())["rules"]
    payloads = [item["send_user_command"]["payload"] for rule in rules for m in rule["manipulators"]
                for item in m.get("to", []) if "send_user_command" in item]
    (root / "payloads").write_text("\n".join(json.dumps(p, separators=(",", ":")) for p in payloads))
    run("status round trip", "socket", 0, 0)
    for burst in (1, 64):
        run(f"{burst} per ms (target)", "socket", burst, 1)
    for clients in (1, 4):
        run(f"flood x{clients}", "socket", 0, clients)
    for count in (1, 1000, 10000):
        run(f"{count} selected", "finder", count)
    for count in (10000, 100000):
        run(f"{count} entries", "archive", count)

    # Compare memory for a single file and for the same files in one Finder selection.
    rng = random.Random(42)
    sizes = (16, 64, 256)
    paths, digests = [], []
    for size in sizes:
        path = root / f"{size}.bin"
        block = rng.randbytes(1024 * 1024)
        digest = hashlib.sha256()
        with path.open("wb") as output:
            for _ in range(size):
                output.write(block)
                digest.update(block)
        paths.append(path)
        digests.append(digest.hexdigest())
        run(f"{size} MiB file", "sha256", digest.hexdigest(), path, mib=size)
    run(f"3 files / {sum(sizes)} MiB", "sha256", ",".join(digests), *paths, mib=sum(sizes))
    # 1,024 files of 64 KiB, half random bytes and half repeating text.
    folder = root / "batch"
    folder.mkdir()
    for i in range(1024):
        (folder / f"item-{i}.bin").write_bytes(rng.randbytes(32768) + b"Dog log\n" * 4096)
    run("1024 files / 64 MiB", "zip", folder, mib=64)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runs", type=int, default=3, help="processes per scenario, run sequentially")
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    with tempfile.TemporaryDirectory(prefix="dog-bench-", dir="/tmp") as tmp:
        benchmark(Path(tmp).resolve(), args.runs)
