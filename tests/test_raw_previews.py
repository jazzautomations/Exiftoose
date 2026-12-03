"""TIFF-based RAW JPEG previews from ExifTool's directory layouts."""
import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest


EXE = str(Path(sys.argv.pop(1)).resolve())
JPEG = (Path(__file__).with_name("fixtures") / "gray-3x2.jpg").read_bytes()


def tiff(directories, payload=JPEG):
    """Each directory is (entries, next-index); entries use symbolic pointers."""
    offsets = []
    at = 8
    for entries, _next in directories:
        offsets.append(at)
        at += 2 + 12 * len(entries) + 4
    image_offset = at
    data = bytearray(b"II" + struct.pack("<HI", 42, offsets[0]))
    for entries, next_index in directories:
        data.extend(struct.pack("<H", len(entries)))
        for tag, value in entries:
            if tag == "subifd":
                tag, value = 0x014A, offsets[value]
            elif tag == "image_offset":
                tag, value = 0x0201, image_offset
            elif tag == "image_length":
                tag, value = 0x0202, len(payload)
            data.extend(struct.pack("<HHII", tag, 4, 1, value))
        data.extend(struct.pack("<I", offsets[next_index] if next_index is not None else 0))
    return bytes(data) + payload


def fixtures():
    return (
        ("arw", "PreviewImage", tiff([([( "image_offset", 0), ("image_length", 0)], None)])),
        ("nef", "JpgFromRaw", tiff([
            ([("subifd", 1)], None),
            ([("image_offset", 0), ("image_length", 0)], None),
        ])),
        ("pef", "JpgFromRaw", tiff([
            ([], 1), ([], 2),
            ([("image_offset", 0), ("image_length", 0)], None),
        ])),
        ("srw", "ThumbnailImage", tiff([
            ([], 1), ([("subifd", 2)], None),
            ([("image_offset", 0), ("image_length", 0)], None),
        ])),
    )


class RawPreviewTests(unittest.TestCase):
    def test_binary_preview_by_format(self):
        with tempfile.TemporaryDirectory() as directory:
            for extension, tag, data in fixtures():
                path = Path(directory) / f"preview.{extension}"
                path.write_bytes(data)
                result = subprocess.run([EXE, "-b", f"-{tag}", str(path)], capture_output=True)
                with self.subTest(extension=extension):
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stdout, JPEG)
                    self.assertEqual(result.stderr, b"")

    def test_preview_packet_description_and_json_base64(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "preview.nef"
            path.write_bytes(fixtures()[1][2])
            result = subprocess.run([EXE, "-j", "-G1", "-JpgFromRaw", str(path)], capture_output=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            packet = json.loads(result.stdout)[0]["SubIFD:JpgFromRaw"]
            self.assertEqual(packet, f"(Binary data {len(JPEG)} bytes, use -b option to extract)")
            result = subprocess.run([EXE, "-j", "-G1", "-b", "-JpgFromRaw", str(path)], capture_output=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(result.stdout)[0]["SubIFD:JpgFromRaw"], "base64:" + __import__("base64").b64encode(JPEG).decode())

    def test_directory_specific_offsets_and_lengths(self):
        with tempfile.TemporaryDirectory() as directory:
            expected = {
                "arw": ("IFD0:PreviewImageStart", "IFD0:PreviewImageLength"),
                "nef": ("SubIFD:JpgFromRawStart", "SubIFD:JpgFromRawLength"),
                "pef": ("IFD2:JpgFromRawStart", "IFD2:JpgFromRawLength"),
                "srw": ("SubIFD:ThumbnailOffset", "SubIFD:ThumbnailLength"),
            }
            for extension, _tag, data in fixtures():
                path = Path(directory) / f"preview.{extension}"
                path.write_bytes(data)
                result = subprocess.run([EXE, "-j", "-G1", "-n", "-PreviewImageStart",
                                         "-PreviewImageLength", "-JpgFromRawStart",
                                         "-JpgFromRawLength", "-ThumbnailOffset",
                                         "-ThumbnailLength", str(path)], capture_output=True)
                with self.subTest(extension=extension):
                    self.assertEqual(result.returncode, 0, result.stderr)
                    tags = json.loads(result.stdout)[0]
                    start, length = expected[extension]
                    self.assertEqual(tags[start], data.index(JPEG))
                    self.assertEqual(tags[length], len(JPEG))

    def test_bad_offsets_and_non_jpeg_payload_match_oracle_warnings(self):
        with tempfile.TemporaryDirectory() as directory:
            valid = bytearray(fixtures()[0][2])
            struct.pack_into("<I", valid, 8 + 2 + 8, 0xfffffff0)
            bad_offset = Path(directory) / "bad.arw"
            bad_offset.write_bytes(valid)
            valid_jpeg = bytearray(fixtures()[0][2])
            image_offset = 8 + 2 + 2 * 12 + 4
            valid_jpeg[image_offset:image_offset + 3] = b"BAD"
            bad_jpeg = Path(directory) / "bad-signature.arw"
            bad_jpeg.write_bytes(valid_jpeg)
            for path in (bad_offset, bad_jpeg):
                args = ("-G1", "-s", "-PreviewImage", path)
                actual = subprocess.run([EXE, *map(str, args)], capture_output=True)
                expected = subprocess.run(["exiftool", *map(str, args)], capture_output=True)
                with self.subTest(path=path.name):
                    self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                                     (expected.returncode, expected.stdout, expected.stderr))


if __name__ == "__main__":
    unittest.main()
