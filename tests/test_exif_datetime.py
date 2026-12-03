"""EXIF original/digitized timestamps and related fields against ExifTool 12.76."""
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
FIELDS = ("-DateTimeOriginal", "-CreateDate", "-OffsetTime", "-OffsetTimeOriginal",
          "-OffsetTimeDigitized", "-SubSecTime", "-SubSecTimeOriginal", "-SubSecTimeDigitized")


def fixture(order="<", corrupt=None, terminate=True):
    pack = lambda fmt, *values: struct.pack(order + fmt, *values)
    entries = [
        (0x9003, b"2026:12:02 12:34:56" + (b"\0" if terminate else b"")),
        (0x9004, b"2026:12:02 12:34:57\0"),
        (0x9010, b"+01:00\0"),
        (0x9011, b"-03:30\0"),
        (0x9012, b"Z\0"),
        (0x9290, b"1\0"),
        (0x9291, b"123\0"),
        (0x9292, b"456\0"),
    ]
    exif_offset = 8 + 2 + 12 + 4
    data_offset = exif_offset + 2 + len(entries) * 12 + 4
    table = bytearray()
    data = bytearray()
    current = data_offset
    for tag, value in entries:
        table.extend(pack("HHI", tag, 2, len(value)))
        if tag == corrupt:
            table.extend(pack("I", 0xFFFFFF00))
        elif len(value) <= 4:
            table.extend(value + b"\0" * (4 - len(value)))
        else:
            table.extend(pack("I", current))
            data.extend(value)
            current += len(value)
    header = (b"II" if order == "<" else b"MM") + pack("HIH", 42, 8, 1)
    ifd0 = pack("HHII", 0x8769, 4, 1, exif_offset) + pack("I", 0)
    exif = pack("H", len(entries)) + table + pack("I", 0)
    return header + ifd0 + exif + data


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=20)


class ExifDateTime(unittest.TestCase):
    def test_fields_and_composite_match_oracle_in_both_byte_orders(self):
        for order in ("<", ">"):
            with self.subTest(order=order), tempfile.TemporaryDirectory() as folder:
                path = Path(folder) / "datetime.tif"
                data = fixture(order)
                path.write_bytes(data)
                flags = ("-G1", "-s", "-a", *FIELDS)
                actual, expected = run(EXE, *flags, path), run(ORACLE, *flags, path)
                self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                                 (expected.returncode, expected.stdout, expected.stderr))
                actual_json = run(EXE, "-j", "-G1", "-n", *FIELDS, path)
                expected_json = run(ORACLE, "-j", "-G1", "-n", *FIELDS, path)
                self.assertEqual(actual_json.returncode, expected_json.returncode)
                self.assertEqual(json.loads(actual_json.stdout), json.loads(expected_json.stdout))
                self.assertEqual(path.read_bytes(), data)

    def test_unterminated_ascii_and_invalid_offset_match_oracle(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "malformed.tif"
            for data in (fixture("<", terminate=False), fixture(">", corrupt=0x9011)):
                path.write_bytes(data)
                actual, expected = run(EXE, "-G1", "-s", "-a", *FIELDS, path), run(ORACLE, "-G1", "-s", "-a", *FIELDS, path)
                self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                                 (expected.returncode, expected.stdout, expected.stderr))
                self.assertEqual(path.read_bytes(), data)


if __name__ == "__main__":
    unittest.main()
