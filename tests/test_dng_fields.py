"""DNG-specific TIFF fields checked against ExifTool 12.76."""
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

EXE = str(Path(sys.argv.pop(1)).resolve())
ORACLE = os.environ.get("EXIFTOOL", "exiftool")


def dng(order="<", *, bad_cfa=False, layout=1):
    pack = lambda fmt, *values: struct.pack(order + fmt, *values)
    fields = [
        (0x0100, 4, 1, pack("I", 16)),
        (0x0101, 4, 1, pack("I", 12)),
        (0x0102, 3, 1, pack("H", 12)),
        (0x0103, 3, 1, pack("H", 1)),
        (0x0106, 3, 1, pack("H", 32803)),
        (0x010f, 2, 7, b"Tinker\0"),
        (0xc612, 1, 4, bytes((1, 4, 0, 0))),
        (0xc616, 1, 5 if bad_cfa else 3, b"\0\1\2\3\4" if bad_cfa else b"\0\1\2"),
        (0xc617, 3, 1, pack("H", layout)),
        (0xc61d, 4, 1, pack("I", 2047)),
    ]
    root = 8
    data_start = root + 2 + 12 * len(fields) + 4
    payload = bytearray()
    out = bytearray((b"II" if order == "<" else b"MM") + pack("HI", 42, root))
    out.extend(pack("H", len(fields)))
    for tag, kind, count, value in sorted(fields):
        out.extend(pack("HHI", tag, kind, count))
        if bad_cfa and tag == 0xc616:
            out.extend(pack("I", 0xffffff00))
        elif len(value) <= 4:
            out.extend(value.ljust(4, b"\0"))
        else:
            out.extend(pack("I", data_start + len(payload)))
            payload.extend(value)
    out.extend(pack("I", 0))
    return bytes(out + payload)


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=20)


class DNGFields(unittest.TestCase):
    def test_cfa_layout_and_white_level_match_both_endians(self):
        for order in ("<", ">"):
            with self.subTest(order=order), tempfile.TemporaryDirectory() as folder:
                path = Path(folder) / "sample.dng"
                data = dng(order)
                path.write_bytes(data)
                selectors = ("-G1", "-a", "-s", "-DNGVersion", "-CFAPlaneColor", "-CFALayout", "-WhiteLevel")
                actual, expected = run(EXE, *selectors, path), run(ORACLE, *selectors, path)
                self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                                 (expected.returncode, expected.stdout, expected.stderr))
                for flags in (("-G1", "-n"), ("-j", "-G1"), ("-j", "-G1", "-n")):
                    actual = run(EXE, *flags, "-CFAPlaneColor", "-CFALayout", "-WhiteLevel", path)
                    expected = run(ORACLE, *flags, "-CFAPlaneColor", "-CFALayout", "-WhiteLevel", path)
                    self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                                     (expected.returncode, expected.stdout, expected.stderr))
                self.assertEqual(path.read_bytes(), data)
                for layout in range(2, 6):
                    path.write_bytes(dng(order, layout=layout))
                    for flags in (("-G1", "-s"), ("-G1", "-n"), ("-j", "-G1")):
                        actual = run(EXE, *flags, "-CFALayout", path)
                        expected = run(ORACLE, *flags, "-CFALayout", path)
                        self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                                         (expected.returncode, expected.stdout, expected.stderr))

    def test_bad_cfa_offset_matches_oracle_and_preserves_source(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "bad.dng"
            data = dng(bad_cfa=True)
            path.write_bytes(data)
            args = ("-G1", "-s", "-CFAPlaneColor", "-CFALayout", "-WhiteLevel")
            actual, expected = run(EXE, *args, path), run(ORACLE, *args, path)
            self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                             (expected.returncode, expected.stdout, expected.stderr))
            self.assertEqual(path.read_bytes(), data)


if __name__ == "__main__":
    unittest.main()
