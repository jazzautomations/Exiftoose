"""Canon FileNumber scalar behavior compared with ExifTool 12.76."""
import json
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

EXE = str(Path(sys.argv.pop(1)).resolve())


def fixture(little):
    order = "<" if little else ">"
    pack = lambda fmt, *values: struct.pack(order + fmt, *values)
    fields = [(6, 2, b"IMG:EOS TEST\0"), (7, 2, b"1.0\0"),
              (8, 4, 12345678)]
    ifd0 = 8
    exif_ifd = ifd0 + 2 + 2 * 12 + 4
    note_offset = exif_ifd + 2 + 12 + 4
    note_size = (2 + len(fields) * 12 + 4 +
                 sum(len(value) for _, kind, value in fields if kind == 2 and len(value) > 4))
    make_offset = note_offset + note_size
    root = (pack("H", 2) + pack("HHII", 0x010f, 2, 6, make_offset) +
            pack("HHII", 0x8769, 4, 1, exif_ifd) + pack("I", 0))
    exif = pack("H", 1) + pack("HHII", 0x927c, 7, note_size, note_offset) + pack("I", 0)
    data = bytearray()
    rows = bytearray(pack("H", len(fields)))
    for tag, kind, value in fields:
        rows.extend(pack("HHI", tag, kind, len(value) if kind == 2 else 1))
        if kind == 4:
            rows.extend(pack("I", value))
        elif len(value) <= 4:
            rows.extend(value.ljust(4, b"\0"))
        else:
            rows.extend(pack("I", note_offset + 2 + len(fields) * 12 + 4 + len(data)))
            data.extend(value)
    rows.extend(pack("I", 0))
    header = (b"II" if little else b"MM") + pack("HI", 42, ifd0)
    return header + root + exif + rows + data + b"Canon\0"


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=10)


class CanonFileNumber(unittest.TestCase):
    def test_display_numeric_groups_endian_and_read_only(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "canon.tif"
            for little in (True, False):
                original = fixture(little)
                path.write_bytes(original)
                for extra in ((), ("-n",)):
                    args = ("-j", "-G1", "-Canon:FileNumber", *extra, path)
                    native, oracle = run(EXE, *args), run("exiftool", *args)
                    self.assertEqual((native.returncode, native.stderr), (0, b""))
                    self.assertEqual((oracle.returncode, oracle.stderr), (0, b""))
                    self.assertEqual(json.loads(native.stdout), json.loads(oracle.stdout))
                    self.assertEqual(path.read_bytes(), original)

                damaged = bytearray(original)
                # FileNumber must be a single LONG, not a different TIFF type.
                struct.pack_into("<H" if little else ">H", damaged, 84, 7)
                malformed = bytes(damaged)
                path.write_bytes(malformed)
                args = ("-j", "-G1", "-Canon:FileNumber", path)
                native, oracle = run(EXE, *args), run("exiftool", *args)
                self.assertEqual(native.returncode, oracle.returncode)
                self.assertEqual(json.loads(native.stdout), json.loads(oracle.stdout))
                self.assertEqual(path.read_bytes(), malformed)


if __name__ == "__main__":
    unittest.main()
