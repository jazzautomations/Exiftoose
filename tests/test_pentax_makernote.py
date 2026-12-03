"""Synthetic Pentax and Ricoh MakerNotes compared with ExifTool 12.76."""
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


def make_tiff(order="<", ricoh=False, bad_count=False):
    pack = lambda fmt, *values: struct.pack(order + fmt, *values)
    marker = b"RICOH\0" + (b"II" if order == "<" else b"MM") if ricoh else b"PENTAX \0\0\0"
    fields = [(0x0008, 3, 1, 2), (0x000d, 3, 1, 16),
              (0x0019, 3, 1, 1), (0x001f, 3, 1, 3)]
    note = bytearray(marker + pack("H", 0xffff if bad_count else len(fields)))
    for tag, kind, count, value in fields:
        note.extend(pack("HHI", tag, kind, count))
        note.extend(pack("H", value) + b"\0\0")
    note.extend(pack("I", 0))

    make, model = b"RICOH\0", b"GR III\0" if ricoh else b"K-5\0"
    ifd0, root_count = 8, 3
    exif_ifd = ifd0 + 2 + root_count * 12 + 4
    note_offset = exif_ifd + 2 + 12 + 4
    make_offset = note_offset + len(note)
    model_offset = make_offset + len(make)
    root = bytearray((b"II" if order == "<" else b"MM") + pack("HIH", 42, ifd0, root_count))
    root.extend(pack("HHII", 0x010f, 2, len(make), make_offset))
    root.extend(pack("HHII", 0x0110, 2, len(model), model_offset))
    root.extend(pack("HHII", 0x8769, 4, 1, exif_ifd))
    root.extend(pack("I", 0))
    root.extend(pack("H", 1))
    root.extend(pack("HHII", 0x927c, 7, len(note), note_offset))
    root.extend(pack("I", 0))
    return bytes(root + note + make + model)


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=20)


class PentaxMakerNote(unittest.TestCase):
    def compare(self, original, folder, filename):
        path = Path(folder) / filename
        path.write_bytes(original)
        fields = ("-j", "-G1", "-Quality", "-FocusMode", "-WhiteBalance", "-Saturation", path)
        actual, expected = run(EXE, *fields), run(ORACLE, *fields)
        self.assertEqual((actual.returncode, actual.stderr), (expected.returncode, expected.stderr))
        self.assertEqual(json.loads(actual.stdout), json.loads(expected.stdout))
        numeric = ("-j", "-G1", "-n", "-Quality", "-FocusMode", "-WhiteBalance", "-Saturation", path)
        actual, expected = run(EXE, *numeric), run(ORACLE, *numeric)
        self.assertEqual((actual.returncode, actual.stderr), (expected.returncode, expected.stderr))
        self.assertEqual(json.loads(actual.stdout), json.loads(expected.stdout))
        self.assertEqual(path.read_bytes(), original)

    def test_pentax_and_ricoh_headers_in_both_byte_orders(self):
        for order in ("<", ">"):
            for ricoh in (False, True):
                with self.subTest(order=order, ricoh=ricoh), tempfile.TemporaryDirectory() as folder:
                    self.compare(make_tiff(order, ricoh), folder, "note.tif")

    def test_impossible_directory_count_is_ignored(self):
        for ricoh in (False, True):
            with self.subTest(ricoh=ricoh), tempfile.TemporaryDirectory() as folder:
                self.compare(make_tiff(ricoh=ricoh, bad_count=True), folder, "bad-note.tif")


if __name__ == "__main__":
    unittest.main()
