"""Dynamic Ogg Vorbis comments are compared with the pinned ExifTool oracle."""
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

EXE = str(Path(sys.argv.pop(1)).resolve())
ORACLE = os.environ.get("EXIFTOOL", "exiftool")


def comments(vendor, entries):
    values = [vendor.encode(), *[item.encode() for item in entries]]
    return struct.pack("<I", len(values[0])) + values[0] + struct.pack("<I", len(entries)) + b"".join(
        struct.pack("<I", len(value)) + value for value in values[1:])


def page(flags, serial, sequence, payload):
    lace = []
    left = len(payload)
    while left >= 255:
        lace.append(255)
        left -= 255
    lace.append(left)
    data = bytearray(struct.pack("<4sBBQIIIB", b"OggS", 0, flags, 0, serial,
                                 sequence, 0, len(lace)) + bytes(lace) + payload)
    crc = 0
    for byte in data:
        crc ^= byte << 24
        for _ in range(8):
            crc = ((crc << 1) ^ (0x04C11DB7 if crc & 0x80000000 else 0)) & 0xffffffff
    struct.pack_into("<I", data, 22, crc)
    return bytes(data)


def opus(comments_packet):
    head = b"OpusHead" + bytes((1, 1)) + struct.pack("<HIhB", 0, 48000, 0, 0)
    return (page(2, 0x1234, 0, head) +
            page(4, 0x1234, 1, b"OpusTags" + comments_packet))


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=20)


class OggCustomComments(unittest.TestCase):
    def test_unlisted_and_repeated_keys_match_oracle(self):
        data = opus(comments("Fixture", ["CUSTOM_FIELD=one", "CUSTOM_FIELD=two",
                                          "BPM=123", "X-TAXONOMY=ambient"] ))
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "custom.opus"
            path.write_bytes(data)
            args = ("-G1", "-a", "-s", "-Vorbis:all")
            actual, expected = run(EXE, *args, path), run(ORACLE, *args, path)
            self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                             (expected.returncode, expected.stdout, expected.stderr))
            self.assertIn(b"CustomField", actual.stdout)
            self.assertIn(b"Bpm", actual.stdout)
            self.assertEqual(path.read_bytes(), data)

    def test_bad_comment_lengths_rejected_without_mutation(self):
        broken_comments = struct.pack("<II", 4, 0) + b"x"  # count says zero, trailing bytes remain
        data = opus(broken_comments)
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "bad.opus"
            path.write_bytes(data)
            result = run(EXE, "-j", path)
            self.assertEqual(result.returncode, 1)
            self.assertEqual(result.stdout, b"")
            self.assertEqual(path.read_bytes(), data)


if __name__ == "__main__":
    unittest.main()
