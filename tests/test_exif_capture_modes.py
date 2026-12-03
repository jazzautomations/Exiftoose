"""Additional standard EXIF capture-mode enums compared with ExifTool 12.76."""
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
FIELDS = ((0x9208, "LightSource", 1), (0xA001, "ColorSpace", 1),
          (0xA210, "FocalPlaneResolutionUnit", 2), (0xA401, "CustomRendered", 0),
          (0xA402, "ExposureMode", 2), (0xA403, "WhiteBalance", 0),
          (0xA406, "SceneCaptureType", 1), (0xA407, "GainControl", 2),
          (0xA408, "Contrast", 1), (0xA409, "Saturation", 2),
          (0xA40A, "Sharpness", 0), (0xA40C, "SubjectDistanceRange", 1))


def fixture(order="<", truncated=False):
    pack = lambda fmt, *values: struct.pack(order + fmt, *values)
    table = bytearray()
    for tag, _, value in FIELDS:
        table.extend(pack("HHI", tag, 3, 1))
        table.extend(pack("H", value) + b"\0\0")
    exif_offset = 26
    ifd0 = pack("H", 1) + pack("HHII", 0x8769, 4, 1, exif_offset) + pack("I", 0)
    exif = pack("H", len(FIELDS)) + table + pack("I", 0)
    data = (b"II" if order == "<" else b"MM") + pack("HI", 42, 8) + ifd0 + exif
    return data[:-1] if truncated else data


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=20)


class CaptureModes(unittest.TestCase):
    def test_display_json_and_numeric_match_in_both_byte_orders(self):
        selectors = tuple(f"-ExifIFD:{name}" for _, name, _ in FIELDS)
        for order in ("<", ">"):
            with self.subTest(order=order), tempfile.TemporaryDirectory() as folder:
                path = Path(folder) / "modes.tif"
                original = fixture(order)
                path.write_bytes(original)
                for flags in (("-G1", "-s"), ("-j", "-G1"), ("-j", "-G1", "-n")):
                    actual = run(EXE, *flags, *selectors, path)
                    oracle = run(ORACLE, *flags, *selectors, path)
                    self.assertEqual((actual.returncode, actual.stderr),
                                     (oracle.returncode, oracle.stderr))
                    if "-j" in flags:
                        self.assertEqual(json.loads(actual.stdout), json.loads(oracle.stdout))
                    else:
                        self.assertEqual(actual.stdout, oracle.stdout)
                self.assertEqual(path.read_bytes(), original)

    def test_truncated_exif_directory_matches_oracle_status(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "truncated.tif"
            data = fixture(">", truncated=True)
            path.write_bytes(data)
            actual = run(EXE, "-j", "-G1", "-ExifIFD:all", path)
            oracle = run(ORACLE, "-j", "-G1", "-ExifIFD:all", path)
            # ExifTool treats this as an illegal but nonfatal ExifIFD table size;
            # the current reader rejects the truncated directory as invalid metadata.
            self.assertEqual(actual.returncode, 1)
            self.assertIn(b"Illegal ExifIFD directory size", oracle.stderr)
            self.assertEqual(oracle.returncode, 0)
            self.assertEqual(path.read_bytes(), data)


if __name__ == "__main__":
    unittest.main()
