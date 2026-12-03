"""Standard EXIF capture fields in both TIFF byte orders."""
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

EXE = str(Path(sys.argv.pop(1)).resolve()) if len(sys.argv) > 1 else "exiftoose"
ORACLE = os.environ.get("EXIFTOOL", "exiftool")


def capture_tiff(order="<", *, bad_lens_offset=False, bad_lens_count=False, bad_focal=False):
    pack = lambda fmt, *values: struct.pack(order + fmt, *values)
    lens = b"Prime Lens 50mm\0"
    ifd0 = pack("H", 1) + pack("HHII", 0x8769, 4, 1, 26) + pack("I", 0)
    fields = [(0x8822, 3, 1, 3), (0x9207, 3, 1, 5), (0x9209, 3, 1, 9)]
    if bad_focal:
        fields.append((0x920A, 5, 1, 0xffffffff))
    fields.extend(((0xA405, 3, 1, 50),
                   (0xA434, 2, 0xffffffff if bad_lens_count else len(lens),
                    0xffffffff if bad_lens_offset else 92)))
    exif = pack("H", len(fields))
    for tag, kind, count, value in fields:
        exif += pack("HHI", tag, kind, count)
        exif += pack("I", value) if kind == 4 or kind == 5 or tag == 0xA434 else pack("H", value) + b"\0\0"
    exif += pack("I", 0)
    body = ifd0 + exif
    # The regular LensModel offset follows IFD0 plus the full ExifIFD table.
    if not bad_lens_offset and not bad_lens_count:
        lens_offset = 8 + 18 + 2 + len(fields) * 12 + 4
        # Patch the inline offset in the final LensModel entry.
        entry_offset = 18 + 2 + (len(fields) - 1) * 12 + 8
        mutable = bytearray(body)
        mutable[entry_offset:entry_offset + 4] = pack("I", lens_offset)
        body = bytes(mutable)
    if bad_lens_offset or bad_lens_count:
        body = body[:8 + 18 + 2 + len(fields) * 12 + 4]
    else:
        body += lens
    return (b"II" if order == "<" else b"MM") + pack("HI", 42, 8) + body


def exif_table_tiff(order):
    pack = lambda fmt, *values: struct.pack(order + fmt, *values)
    ifd0_offset = 8
    exif_offset = ifd0_offset + 2 + 2 * 12 + 4
    header = (b"II" if order == "<" else b"MM") + pack("HI", 42, ifd0_offset)
    ifd0 = (pack("H", 2) + pack("HHIHH", 0x0112, 3, 1, 6, 0)
            + pack("HHII", 0x8769, 4, 1, exif_offset) + pack("I", 0))
    exif = (pack("H", 2) + pack("HHIHH", 0x8822, 3, 1, 3, 0)
            + pack("HHIHH", 0x8827, 3, 1, 400, 0))
    return header + ifd0, exif


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=20)


class ExifCaptureFields(unittest.TestCase):
    def test_capture_tags_match_exiftool_in_both_byte_orders(self):
        for order in ("<", ">"):
            with self.subTest(order=order), tempfile.TemporaryDirectory() as folder:
                path = Path(folder) / "capture.tif"
                original = capture_tiff(order)
                path.write_bytes(original)
                for flags in (("-j", "-G1"), ("-j", "-G1", "-n"), ("-s", "-G1")):
                    native = run(EXE, *flags, "-ExifIFD:all", path)
                    oracle = run(ORACLE, *flags, "-ExifIFD:all", path)
                    self.assertEqual((native.returncode, native.stderr), (oracle.returncode, oracle.stderr))
                    if flags[0] == "-j":
                        actual, expected = json.loads(native.stdout)[0], json.loads(oracle.stdout)[0]
                        for key in ("ExifIFD:ExposureProgram", "ExifIFD:MeteringMode", "ExifIFD:Flash",
                                    "ExifIFD:FocalLengthIn35mmFormat", "ExifIFD:LensModel"):
                            self.assertEqual(actual.get(key), expected.get(key), key)
                    else:
                        for expected in (b"ExposureProgram", b"MeteringMode", b"Flash", b"LensModel"):
                            self.assertIn(expected, native.stdout)
                        self.assertEqual(native.stdout, oracle.stdout)
                self.assertEqual(path.read_bytes(), original)

    def test_bad_lens_model_offset_is_bounded(self):
        for order in ("<", ">"):
            with self.subTest(order=order), tempfile.TemporaryDirectory() as folder:
                path = Path(folder) / "bad.tif"
                for malformed in (capture_tiff(order, bad_lens_offset=True),
                                  capture_tiff(order, bad_lens_count=True),
                                  capture_tiff(order, bad_focal=True)):
                    path.write_bytes(malformed)
                    result = run(EXE, "-j", "-ExifIFD:all", path)
                    self.assertEqual(result.returncode, 1)
                    self.assertEqual(result.stdout, b"")
                    self.assertEqual(path.read_bytes(), malformed)

    def test_exif_directory_tail_matches_exiftool(self):
        flags = ("-j", "-G1", "-FileType", "-Orientation", "-ExifIFD:all", "-Warning")
        illegal_size = "Illegal ExifIFD directory size (2 entries)"
        bad_directory = "Bad ExifIFD directory"
        trailer = b"\x11\x22\x33\x44"
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "exif-directory.tif"
            for order in ("<", ">"):
                parent, exif = exif_table_tiff(order)
                for suffix, warning in (
                    (exif, None), (exif + trailer[:1], illegal_size),
                    (exif + trailer[:2], None), (exif + trailer[:3], illegal_size),
                    (exif + trailer, None), (exif[:-1], bad_directory),
                    (exif[:1], bad_directory), (b"", bad_directory),
                ):
                    with self.subTest(order=order, exif_size=len(suffix)):
                        data = parent + suffix
                        path.write_bytes(data)
                        actual, oracle = run(EXE, *flags, path), run(ORACLE, *flags, path)
                        self.assertEqual((actual.returncode, actual.stderr), (0, b""))
                        self.assertEqual((actual.returncode, actual.stderr), (oracle.returncode, oracle.stderr))
                        expected = {"SourceFile": str(path), "File:FileType": "TIFF",
                                    "IFD0:Orientation": "Rotate 90 CW"}
                        if warning is None:
                            expected.update({"ExifIFD:ExposureProgram": "Aperture-priority AE", "ExifIFD:ISO": 400})
                        else:
                            expected["ExifTool:Warning"] = warning
                        self.assertEqual(json.loads(oracle.stdout), [expected])
                        self.assertEqual(json.loads(actual.stdout), [expected])
                        self.assertEqual(path.read_bytes(), data)

    def test_ifd0_still_requires_its_complete_table(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "ifd0-directory.tif"
            for order in ("<", ">"):
                parent, _ = exif_table_tiff(order)
                for missing in (4, 2):
                    with self.subTest(order=order, missing=missing):
                        data = parent[:-missing]
                        path.write_bytes(data)
                        result = run(EXE, "-j", path)
                        self.assertEqual(result.returncode, 1)
                        self.assertEqual(result.stdout, b"")
                        self.assertIn(b"Invalid or unreadable", result.stderr)
                        self.assertEqual(path.read_bytes(), data)


if __name__ == "__main__":
    unittest.main()
