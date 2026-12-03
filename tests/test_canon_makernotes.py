"""Bounded Canon MakerNote checks against ExifTool 12.76."""
import json
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

EXE = str(Path(sys.argv.pop(1)).resolve())
ORACLE = "exiftool"


def tiff_with_canon_note(note):
    pack = lambda fmt, *values: struct.pack("<" + fmt, *values)
    root_count = 2
    ifd0 = 8
    exif_ifd = ifd0 + 2 + root_count * 12 + 4
    note_offset = exif_ifd + 2 + 12 + 4
    make_offset = note_offset + len(note)
    root = (pack("H", root_count) + pack("HHII", 0x010f, 2, 6, make_offset) +
            pack("HHII", 0x8769, 4, 1, exif_ifd) + pack("I", 0))
    exif = pack("H", 1) + pack("HHII", 0x927c, 7, len(note), note_offset) + pack("I", 0)
    return b"II" + pack("HI", 42, ifd0) + root + exif + note + b"Canon\0"


def canon_note(fields, note_offset=56):
    pack = lambda fmt, *values: struct.pack("<" + fmt, *values)
    table_end = 2 + len(fields) * 12 + 4
    rows = bytearray(pack("H", len(fields)))
    data = bytearray()
    for tag, value in fields:
        value += b"\0"
        rows.extend(pack("HHI", tag, 2, len(value)))
        if len(value) <= 4:
            rows.extend(value.ljust(4, b"\0"))
        else:
            rows.extend(pack("I", note_offset + table_end + len(data)))
            data.extend(value)
    rows.extend(pack("I", 0))
    return bytes(rows + data)


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=10)


class CanonMakerNotes(unittest.TestCase):
    def test_string_fields_and_malformed_offset(self):
        note = canon_note([(6, b"IMG:EOS DEMO"), (7, b"1.0.3"),
                           (9, b"Camera Owner"), (12, b"123456789")])
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "canon.tif"
            original = tiff_with_canon_note(note)
            path.write_bytes(original)
            args = ("-j", "-G1", "-Canon:CanonImageType", "-Canon:CanonFirmwareVersion",
                    "-Canon:OwnerName", "-Canon:SerialNumber", path)
            native, oracle = run(EXE, *args), run(ORACLE, *args)
            self.assertEqual((native.returncode, native.stderr), (0, b""))
            self.assertEqual((oracle.returncode, oracle.stderr), (0, b""))
            self.assertEqual(json.loads(native.stdout), json.loads(oracle.stdout))
            self.assertEqual(path.read_bytes(), original)

            damaged = bytearray(original)
            note_at = len(original) - len(note) - 6
            count = struct.unpack_from("<H", damaged, note_at)[0]
            serial_entry = next(note_at + 2 + index * 12 for index in range(count)
                                if struct.unpack_from("<H", damaged, note_at + 2 + index * 12)[0] == 12)
            struct.pack_into("<I", damaged, serial_entry + 8, 0xfffffff0)
            malformed = bytes(damaged)
            path.write_bytes(malformed)
            actual = run(EXE, "-j", "-G1", "-Canon:all", path)
            expected = run(ORACLE, "-j", "-G1", "-Canon:all", path)
            self.assertEqual(actual.returncode, expected.returncode)
            self.assertEqual(json.loads(actual.stdout), json.loads(expected.stdout))
            self.assertEqual(path.read_bytes(), malformed)


if __name__ == "__main__":
    unittest.main()
