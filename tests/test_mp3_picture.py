"""ID3 APIC/PIC album art behavior compared with ExifTool 12.76."""
import os
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

EXE = str(Path(sys.argv.pop(1)).resolve())
ORACLE = os.environ.get("EXIFTOOL", "exiftool")
REFERENCE = (Path(__file__).parent / "fixtures" / "audio-id3v23.mp3").read_bytes()
IMAGE = b"\xff\xd8\xff\xe0synthetic\x00cover\xff\xd9"


def synchsafe(size):
    return bytes(((size >> 21) & 127, (size >> 14) & 127,
                  (size >> 7) & 127, size & 127))


def make_mp3(version, body):
    frame_id = b"PIC" if version == 2 else b"APIC"
    frame_header = frame_id + (len(body).to_bytes(3, "big") if version == 2 else
                               (synchsafe(len(body)) if version == 4 else len(body).to_bytes(4, "big")))
    if version != 2:
        frame_header += b"\x00\x00"
    frame = frame_header + body
    header = b"ID3" + bytes((version, 0, 0)) + synchsafe(len(frame))
    offset = 10 + (((REFERENCE[6] & 127) << 21) | ((REFERENCE[7] & 127) << 14) |
                   ((REFERENCE[8] & 127) << 7) | (REFERENCE[9] & 127))
    return header + frame + REFERENCE[offset:]


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=20)


def picture_body(version, image=IMAGE):
    if version == 2:
        return b"\x00JPG\x03front\x00" + image
    return b"\x03image/jpeg\x00\x03front\x00" + image


class ID3Picture(unittest.TestCase):
    def compare(self, data, suffix):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / (suffix + ".mp3")
            path.write_bytes(data)
            selectors = ("-G1", "-s", "-a", "-Picture", "-PictureType",
                         "-PictureMIMEType", "-PictureDescription")
            actual, expected = run(EXE, *selectors, path), run(ORACLE, *selectors, path)
            self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                             (expected.returncode, expected.stdout, expected.stderr))
            for flags in (("-b", "-Picture"), ("-j", "-b", "-G1", "-Picture"),
                          ("-j", "-G1", "-Picture"),
                          ("-j", "-n", "-G1", "-PictureType", "-PictureMIMEType")):
                actual, expected = run(EXE, *flags, path), run(ORACLE, *flags, path)
                self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                                 (expected.returncode, expected.stdout, expected.stderr))
            self.assertEqual(path.read_bytes(), data)

    def test_apic_pic_versions(self):
        for version in (2, 3, 4):
            with self.subTest(version=version):
                self.compare(make_mp3(version, picture_body(version)), f"id3v{version}")

    def test_rejects_missing_picture_text_terminator(self):
        for version in (2, 3, 4):
            if version == 2:
                body = b"\x00JPG\x03desc" + IMAGE
            else:
                body = b"\x03image/jpeg\x03desc\x00" + IMAGE
            data = make_mp3(version, body)
            with tempfile.TemporaryDirectory() as folder:
                path = Path(folder) / "bad.mp3"
                path.write_bytes(data)
                selectors = ("-j", "-G1", "-Picture", "-PictureType",
                             "-PictureMIMEType", "-PictureDescription")
                result = run(EXE, *selectors, path)
                reference = run(ORACLE, *selectors, path)
                self.assertEqual((result.returncode, result.stderr),
                                 (reference.returncode, reference.stderr))
                self.assertEqual(json.loads(result.stdout), json.loads(reference.stdout))
                self.assertEqual(path.read_bytes(), data)


if __name__ == "__main__":
    unittest.main()
