"""Additional IPTC/IIM datasets compared with ExifTool 12.76."""
import os
import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

EXE = str(Path(sys.argv.pop(1)).resolve())
ORACLE = os.environ.get("EXIFTOOL", "exiftool")
JPEG = (Path(__file__).parent / "fixtures" / "gray-3x2.jpg").read_bytes()


def dataset(record, tag, value):
    return bytes((0x1c, record, tag)) + struct.pack(">H", len(value)) + value


def photoshop(data):
    return (b"Photoshop 3.0\0" + b"8BIM\x04\x04\0\0" + struct.pack(">I", len(data))
            + data + (b"\0" if len(data) & 1 else b""))


def jpeg_iptc(iim):
    payload = photoshop(iim)
    return JPEG[:2] + b"\xff\xed" + struct.pack(">H", len(payload) + 2) + payload + JPEG[2:]


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=20)


class IptcExtended(unittest.TestCase):
    def test_additional_datasets_match_oracle(self):
        iim = b"".join((
            dataset(1, 90, b"\x1b%G"),
            dataset(2, 3, b"Photo"),
            dataset(2, 7, b"Final edit"),
            dataset(2, 8, b"01"),
            dataset(2, 10, b"2"),
            dataset(2, 12, b"01000000:Topic:places"),
            dataset(2, 12, b"01000000:Topic:people"),
            dataset(2, 22, b"ID-77"),
            dataset(2, 42, b"01"),
            dataset(2, 45, b"Wire Service"),
            dataset(2, 47, b"20261202"),
            dataset(2, 50, b"000123"),
            dataset(2, 26, b"US"),
            dataset(2, 27, "São Paulo".encode()),
            dataset(2, 30, b"20261202"),
            dataset(2, 35, b"121314-0500"),
            dataset(2, 37, b"20271202"),
            dataset(2, 38, b"101112+0200"),
            dataset(2, 65, b"Camera App"),
            dataset(2, 75, b"a"),
            dataset(2, 118, b"Photo Desk"),
            dataset(2, 135, b"por"),
        ))
        data = jpeg_iptc(iim)
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "iptc.jpg"
            path.write_bytes(data)
            for flags in (("-G1", "-s", "-a", "-IPTC:all"), ("-G1", "-n", "-j", "-IPTC:all")):
                actual, expected = run(EXE, *flags, path), run(ORACLE, *flags, path)
                self.assertEqual((actual.returncode, actual.stderr),
                                 (expected.returncode, expected.stderr))
                if "-j" in flags:
                    self.assertEqual(json.loads(actual.stdout), json.loads(expected.stdout))
                else:
                    self.assertEqual(actual.stdout, expected.stdout)
            self.assertEqual(path.read_bytes(), data)

    def test_truncated_new_dataset_rejected_without_mutation(self):
        malformed = jpeg_iptc(dataset(2, 27, b"Short")[:-2])
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "bad.jpg"
            path.write_bytes(malformed)
            result = run(EXE, "-j", path)
            self.assertEqual(result.returncode, 1)
            self.assertEqual(result.stdout, b"")
            self.assertEqual(path.read_bytes(), malformed)


if __name__ == "__main__":
    unittest.main()
