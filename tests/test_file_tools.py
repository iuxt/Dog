#!/usr/bin/env python3
"""Exercise the real bundled tools with disposable inputs and OpenPGP keys."""
from io import BytesIO
from pathlib import Path
import platform
import plistlib
import struct
import subprocess
import sys
import tempfile
import tarfile
import zipfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import file_tools


def stored_media_fixtures(root):
    # Leave a hole in the zero-filled payload so the seek tests need only a
    # few filesystem blocks, even when an entry exceeds the inline text limit.
    size = 2_200_012
    for kind in ("stored64", "bad-size", "overlap"):
        buffer = BytesIO()
        good = kind == "stored64"
        limit = 2**20 if good else zipfile.ZIP64_LIMIT
        with patch.object(zipfile, "ZIP64_LIMIT", limit), zipfile.ZipFile(buffer, "w") as archive:
            with archive.open("first.wav", "w", force_zip64=good) as media:
                media.write(b"RIFF" + struct.pack("<I", size - 8) + b"WAVE")
                media.write(bytes(size - 15) + b"end" if good else bytes(512))
            archive.writestr("other.txt", b"next member" + (b"" if good else bytes(size)))
            if good:
                # The last directory header straddles a 128 KiB read boundary.
                archive.getinfo("first.wav").comment = b"x" * 65_455
                archive.getinfo("other.txt").comment = b"y" * 65_455
                archive.writestr("last.txt", b"end")
                archive.comment = b"preview fixture"
        data = buffer.getvalue()
        start = archive.start_dir
        header, tail = bytearray(data[:1024]), bytearray(data[start:])
        if not good:
            # A bad uncompressed length alone, or two matching lengths that
            # would cross the following local header and read another member.
            struct.pack_into("<I", header, 22, size)
            struct.pack_into("<I", tail, 24, size)
            if kind == "overlap":
                struct.pack_into("<I", header, 18, size)
                struct.pack_into("<I", tail, 20, size)
        with (root / (kind + ".zip")).open("wb") as output:
            output.write(header)
            output.seek(start - 128)
            output.write(data[start - 128:start])
            output.write(tail)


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
            # Large preview fixtures with small disk footprints. The log splits
            # a UTF-8 character at both the detection and display boundaries.
            stored_media_fixtures(root)
            slides = BytesIO()
            with zipfile.ZipFile(slides, "w") as document:
                document.writestr("ppt/slides/slide1.xml", '<a:p xmlns:a="urn:a"><a:t>Classroom</a:t></a:p>')
            with zipfile.ZipFile(root / "slides.zip", "w") as archive:
                archive.writestr("lesson.pptx", slides.getvalue())
                archive.writestr("lesson.pptx.pgp", bytes(1024))
                archive.comment = b"A"
            for version in ("A", "B"):
                with zipfile.ZipFile(root / (version + ".zip"), "w", compression=zipfile.ZIP_DEFLATED) as archive:
                    archive.writestr("version.txt", version.encode() * (2**21 + 1))
            with zipfile.ZipFile(root / "stream.zip", "w", compression=zipfile.ZIP_DEFLATED) as archive:
                block = b"a" * 511 + "中".encode() + b"b" * (2**21 - 515) + "文".encode()
                with archive.open("large.log", "w") as log:
                    for _ in range(64):
                        log.write(block)
                archive.writestr("bytes.bin", bytes(2**20))
                archive.writestr("notes.txt", block)
                archive.writestr("compressed.wav", bytes(1024))
                archive.writestr("stored.wav", bytes(1024), compress_type=zipfile.ZIP_STORED)
            with (root / "media.tar").open("wb") as archive:
                audio = tarfile.TarInfo("large.wav")
                audio.size = 70 * 2**20
                archive.write(audio.tobuf())
                archive.write(struct.pack("<4sI8sIHHIIHH4sI", b"RIFF", audio.size - 8, b"WAVEfmt ", 16,
                                          1, 1, 44100, 88200, 2, 16, b"data", audio.size - 44))
                archive.seek(512 + audio.size - 3)
                archive.write(b"end" + bytes(1024))
            subprocess.run([binary, root], check=True, timeout=90)


if __name__ == "__main__":
    unittest.main()
