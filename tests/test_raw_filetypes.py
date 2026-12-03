"""TIFF-based RAW extension and signature detection against ExifTool 12.76."""
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

EXE = str(Path(sys.argv.pop(1)).resolve())
ORACLE = os.environ.get("EXIFTOOL", "exiftool")


def tiff(*, dng=False, cr2=False):
    # A valid, intentionally vendor-neutral IFD. FileType detection for these
    # TIFF-based RAW suffixes is independent of camera Make in ExifTool.
    entries = [(0x0100, 4, 1, struct.pack("<I", 3)),
               (0x0101, 4, 1, struct.pack("<I", 2)),
               (0x010f, 2, 2, b"X\0")]
    if dng:
        entries.append((0xc612, 1, 4, bytes((1, 4, 0, 0))))
    root = 16 if cr2 else 8
    data = bytearray(b"II" + struct.pack("<HI", 42, root))
    if cr2:
        data.extend(b"CR\x02\0" + bytes(4))
    payload = bytearray()
    data.extend(struct.pack("<H", len(entries)))
    data_start = root + 2 + 12 * len(entries) + 4
    for tag, kind, count, value in sorted(entries):
        data.extend(struct.pack("<HHI", tag, kind, count))
        if len(value) <= 4:
            data.extend(value.ljust(4, b"\0"))
        else:
            data.extend(struct.pack("<I", data_start + len(payload)))
            payload.extend(value)
    data.extend(struct.pack("<I", 0))
    data.extend(payload)
    return bytes(data)


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=20)


class RawFileTypes(unittest.TestCase):
    def compare(self, path):
        args = ("-j", "-G1", "-FileType", "-FileTypeExtension", "-MIMEType", path)
        actual, expected = run(EXE, *args), run(ORACLE, *args)
        self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                         (expected.returncode, expected.stdout, expected.stderr))
        return json.loads(actual.stdout)[0]

    def test_raw_extensions_do_not_require_camera_make(self):
        suffixes = ("ARW", "DCR", "ERF", "FFF", "3FR", "IIQ", "KDC", "MEF", "MOS",
                    "NEF", "NRW", "PEF", "SR2", "SRF", "SRW")
        with tempfile.TemporaryDirectory() as folder:
            for suffix in suffixes:
                with self.subTest(suffix=suffix):
                    path = Path(folder) / f"neutral.{suffix.lower()}"
                    path.write_bytes(tiff())
                    values = self.compare(path)
                    self.assertEqual(values["File:FileType"], suffix)

    def test_raw_signatures_override_misleading_suffixes(self):
        with tempfile.TemporaryDirectory() as folder:
            for suffix, data, expected in (("pef", tiff(dng=True), "DNG"),
                                           ("pef", tiff(cr2=True), "CR2"),
                                           ("gpr", tiff(dng=True), "GPR"),
                                           ("gpr", tiff(cr2=True), "CR2")):
                path = Path(folder) / f"misleading.{suffix}"
                path.write_bytes(data)
                self.assertEqual(self.compare(path)["File:FileType"], expected)

    def test_recursive_scan_includes_supported_raw_suffixes(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            nested = root / "nested"
            nested.mkdir()
            (root / "one.pef").write_bytes(tiff())
            (nested / "two.srw").write_bytes(tiff())
            (nested / "ignored.bin").write_bytes(tiff())
            args = ("-r", "-j", "-G1", "-FileType", root)
            actual, expected = run(EXE, *args), run(ORACLE, *args)
            self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                             (expected.returncode, expected.stdout, expected.stderr))
            rows = json.loads(actual.stdout)
            self.assertEqual({row["File:FileType"] for row in rows}, {"PEF", "SRW"})
            self.assertEqual(len(rows), 2)


if __name__ == "__main__":
    unittest.main()
