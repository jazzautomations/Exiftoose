"""Additional Photoshop XMP fields compared with ExifTool 12.76."""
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
JPEG = (Path(__file__).parent / "fixtures" / "gray-3x2.jpg").read_bytes()
NS = b"http://ns.adobe.com/photoshop/1.0/"


def jpeg_with_xmp(packet):
    segment = b"http://ns.adobe.com/xap/1.0/\0" + packet
    return JPEG[:2] + b"\xff\xe1" + struct.pack(">H", len(segment) + 2) + segment + JPEG[2:]


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=20)


class PhotoshopXmpExtra(unittest.TestCase):
    def test_scalar_fields_and_date_match_oracle(self):
        packet = (b'<x:xmpmeta xmlns:x="adobe:ns:meta/">'
                  b'<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
                  b'<r:Description r:about="" xmlns:p="' + NS + b'">'
                  b'<p:Instructions>Handle carefully</p:Instructions>'
                  b'<p:Source>Agency</p:Source>'
                  b'<p:TransmissionReference>TR-42</p:TransmissionReference>'
                  b'<p:AuthorsPosition>Photographer</p:AuthorsPosition>'
                  b'<p:CaptionWriter>Desk</p:CaptionWriter>'
                  b'<p:DateCreated>2026-12-02T13:14:15-03:00</p:DateCreated>'
                  b'</r:Description></r:RDF></x:xmpmeta>')
        data = jpeg_with_xmp(packet)
        fields = ("Instructions", "Source", "TransmissionReference", "AuthorsPosition",
                  "CaptionWriter", "DateCreated")
        selectors = tuple(f"-XMP-photoshop:{field}" for field in fields)
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "photoshop.jpg"
            path.write_bytes(data)
            for args in (("-G1", "-s"), ("-j", "-G1", "-n")):
                actual = run(EXE, *args, *selectors, path)
                expected = run(ORACLE, *args, *selectors, path)
                self.assertEqual((actual.returncode, actual.stderr),
                                 (expected.returncode, expected.stderr))
                if "-j" in args:
                    self.assertEqual(json.loads(actual.stdout), json.loads(expected.stdout))
                else:
                    self.assertEqual(actual.stdout, expected.stdout)
            self.assertEqual(path.read_bytes(), data)

    def test_malformed_xmp_is_bounded_and_does_not_mutate_source(self):
        malformed = b'<x:xmpmeta xmlns:x="adobe:ns:meta/"><broken>'
        data = jpeg_with_xmp(malformed)
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "malformed.jpg"
            path.write_bytes(data)
            result = run(EXE, "-j", "-G1", "-XMP:all", path)
            reference = run(ORACLE, "-j", "-G1", "-XMP:all", path)
            self.assertEqual(result.returncode, 1)
            self.assertEqual(result.stdout, b"")
            self.assertIn(b"Invalid or unreadable metadata", result.stderr)
            # ExifTool 12.76 warns and continues with file metadata for this malformed APP1.
            self.assertEqual(reference.returncode, 0)
            self.assertIn(b"XMP format error", reference.stderr)
            self.assertEqual(path.read_bytes(), data)


if __name__ == "__main__":
    unittest.main()
