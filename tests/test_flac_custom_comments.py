"""Dynamic FLAC Vorbis-comment fields compared with ExifTool 12.76."""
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
SOURCE = (Path(__file__).parent / "fixtures" / "audio-silent.flac").read_bytes()


def flac_fixture(entries):
    pos = 4
    streaminfo = None
    audio = b""
    while True:
        header = SOURCE[pos]
        length = int.from_bytes(SOURCE[pos + 1:pos + 4], "big")
        payload = SOURCE[pos + 4:pos + 4 + length]
        if header & 0x7f == 0:
            streaminfo = payload
        pos += 4 + length
        if header & 0x80:
            audio = SOURCE[pos:]
            break
    vendor = b"Exiftoose fixture"
    fields = [vendor, *entries]
    comments = (struct.pack("<I", len(vendor)) + vendor + struct.pack("<I", len(entries)) +
                b"".join(struct.pack("<I", len(value)) + value for value in entries))
    blocks = b"\x00\x00\x00\x22" + streaminfo
    blocks += b"\x84" + len(comments).to_bytes(3, "big") + comments
    return b"fLaC" + blocks + audio


def malformed_flac():
    pos = 4
    while True:
        header = SOURCE[pos]
        length = int.from_bytes(SOURCE[pos + 1:pos + 4], "big")
        payload = SOURCE[pos + 4:pos + 4 + length]
        if header & 0x7f == 0:
            streaminfo = payload
        pos += 4 + length
        if header & 0x80:
            break
    vendor = b"Fixture"
    valid_fields = [b"ARTIST=Ana", b"CUSTOM_FIELD=valid"]
    comments = (struct.pack("<I", len(vendor)) + vendor + struct.pack("<I", len(valid_fields) + 1) +
                b"".join(struct.pack("<I", len(field)) + field for field in valid_fields) +
                struct.pack("<I", 99) + b"X=1")
    return b"fLaC\x00\x00\x00\x22" + streaminfo + b"\x84" + len(comments).to_bytes(3, "big") + comments


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=20)


class FlacCustomComments(unittest.TestCase):
    def test_unlisted_and_repeated_fields_match_oracle(self):
        data = flac_fixture([b"CUSTOM_FIELD=one", b"CUSTOM_FIELD=two",
                             b"BPM=123", b"X-TAXONOMY=ambient"])
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "custom.flac"
            path.write_bytes(data)
            for flags in (("-G1", "-s"), ("-G1", "-a", "-s"), ("-G1", "-n", "-a", "-s")):
                args = (*flags, "-Vorbis:all", path)
                actual, expected = run(EXE, *args), run(ORACLE, *args)
                self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                                 (expected.returncode, expected.stdout, expected.stderr))
            actual = run(EXE, "-j", "-G1", "-Vorbis:all", path)
            expected = run(ORACLE, "-j", "-G1", "-Vorbis:all", path)
            self.assertEqual(actual.returncode, expected.returncode)
            self.assertEqual(json.loads(actual.stdout), json.loads(expected.stdout))
            self.assertEqual(json.loads(actual.stdout)[0]["Vorbis:CustomField"], "two")
            self.assertEqual(json.loads(actual.stdout)[0]["Vorbis:Bpm"], 123)
            self.assertEqual(json.loads(actual.stdout)[0]["Vorbis:X-taxonomy"], "ambient")
            self.assertEqual(path.read_bytes(), data)

    def test_bad_vorbis_comment_length_warns_and_keeps_prior_fields(self):
        data = malformed_flac()
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "bad.flac"
            path.write_bytes(data)
            actual = run(EXE, "-j", "-Vorbis:all", "-Warning", path)
            expected = run(ORACLE, "-j", "-Vorbis:all", "-Warning", path)
            self.assertEqual((actual.returncode, actual.stderr), (expected.returncode, expected.stderr))
            self.assertEqual(actual.returncode, 0, actual.stderr)
            self.assertEqual(json.loads(actual.stdout), json.loads(expected.stdout))
            values = json.loads(actual.stdout)[0]
            self.assertEqual(values["Artist"], "Ana")
            self.assertEqual(values["CustomField"], "valid")
            self.assertEqual(values["Warning"], "Format error in Vorbis comments")
            self.assertEqual(path.read_bytes(), data)


if __name__ == "__main__":
    unittest.main()
