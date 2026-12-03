"""Synthetic Sony MakerNotes compared with ExifTool 12.76."""
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

EXE = str(Path(sys.argv.pop(1)).resolve())
ORACLE = os.environ.get("EXIFTOOL", "exiftool")


def make_tiff(order="<", *, bad_count=False):
    pack = lambda fmt, *values: struct.pack(order + fmt, *values)
    make, model = b"SONY\0", b"ILCE-7M3\0"
    make_offset, model_offset, exif_offset, note_offset = 50, 55, 64, 82
    rows = ((0x0102, 4, 1, 2), (0x0112, 9, 1, 0xFFFFFFFD))
    note = bytearray(b"SONY DSC \0\0\0" + pack("H", 0xFFFF if bad_count else len(rows)))
    for tag, kind, count, value in rows:
        note.extend(pack("HHII", tag, kind, count, value))
    note.extend(pack("I", 0))
    root = bytearray((b"II" if order == "<" else b"MM") + pack("HIH", 42, 8, 3))
    root.extend(pack("HHII", 0x010F, 2, len(make), make_offset))
    root.extend(pack("HHII", 0x0110, 2, len(model), model_offset))
    root.extend(pack("HHII", 0x8769, 4, 1, exif_offset))
    root.extend(pack("I", 0))
    root.extend(make + model)
    root.extend(pack("H", 1))
    root.extend(pack("HHII", 0x927C, 7, len(note), note_offset))
    root.extend(pack("I", 0))
    root.extend(note)
    return bytes(root)


def run(command, *args):
    return subprocess.run([command, *map(str, args)], capture_output=True, timeout=20)


class SonyMakerNote(unittest.TestCase):
    def test_quality_and_signed_fine_tune_both_byte_orders(self):
        for order in ("<", ">"):
            with self.subTest(order=order), tempfile.TemporaryDirectory() as folder:
                path = Path(folder) / "sony.tif"
                original = make_tiff(order)
                path.write_bytes(original)
                fields = ("-G1", "-s", "-a", "-Make", "-Model", "-Quality", "-WhiteBalanceFineTune")
                actual, expected = run(EXE, *fields, path), run(ORACLE, *fields, path)
                self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                                 (expected.returncode, expected.stdout, expected.stderr))
                numeric = ("-j", "-G1", "-n", "-Quality", "-WhiteBalanceFineTune")
                actual, expected = run(EXE, *numeric, path), run(ORACLE, *numeric, path)
                self.assertEqual(actual.returncode, expected.returncode)
                self.assertEqual(actual.stdout, expected.stdout)
                self.assertEqual(path.read_bytes(), original)

    def test_impossible_entry_count_is_ignored_without_mutating_source(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "bad-note.tif"
            original = make_tiff(bad_count=True)
            path.write_bytes(original)
            actual = run(EXE, "-s", "-G1", "-Quality", "-WhiteBalanceFineTune", path)
            expected = run(ORACLE, "-s", "-G1", "-Quality", "-WhiteBalanceFineTune", path)
            self.assertEqual(actual.returncode, 0)
            self.assertEqual(expected.returncode, 0)
            self.assertEqual(actual.stdout, expected.stdout)
            self.assertEqual(path.read_bytes(), original)


if __name__ == "__main__":
    unittest.main()
