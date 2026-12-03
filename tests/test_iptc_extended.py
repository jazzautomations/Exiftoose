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


def dataset(record, tag, value, *, length_bytes=0):
    header = bytes((0x1c, record, tag))
    if length_bytes:
        return header + struct.pack(">H", 0x8000 | length_bytes) + len(value).to_bytes(length_bytes, "big") + value
    return header + struct.pack(">H", len(value)) + value


def photoshop(data):
    return (b"Photoshop 3.0\0" + b"8BIM\x04\x04\0\0" + struct.pack(">I", len(data))
            + data + (b"\0" if len(data) & 1 else b""))


def jpeg_iptc(iim):
    payload = photoshop(iim)
    return JPEG[:2] + b"\xff\xed" + struct.pack(">H", len(payload) + 2) + payload + JPEG[2:]


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=20)


class IptcExtended(unittest.TestCase):
    def compare_iptc(self, iim, *flags):
        data = jpeg_iptc(iim)
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "iptc.jpg"
            path.write_bytes(data)
            actual, expected = run(EXE, *flags, path), run(ORACLE, *flags, path)
            self.assertEqual((actual.returncode, actual.stderr), (expected.returncode, expected.stderr))
            self.assertEqual(actual.returncode, 0)
            self.assertEqual(path.read_bytes(), data)
            if "-j" in flags:
                self.assertEqual(json.loads(actual.stdout), json.loads(expected.stdout))
                return json.loads(actual.stdout)[0]
            self.assertEqual(actual.stdout, expected.stdout)
            return actual.stdout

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

    def test_envelope_and_application_records(self):
        iim = b"".join((
            dataset(1, 0, b"\0\x04"),
            dataset(1, 5, b"Sports Desk\0"),
            dataset(1, 20, b"\0\x0b"),
            dataset(1, 5, b"Photo Desk"),
            dataset(1, 22, b"\0\x01"),
            dataset(1, 30, b"NEWS"),
            dataset(1, 40, b"00000421"),
            dataset(1, 50, b"Sheet"),
            dataset(1, 50, b"Digital"),
            dataset(1, 60, b"5"),
            dataset(1, 70, b"2026-12-03\0"),
            dataset(1, 80, b"012345+0530\0"),
            dataset(1, 100, b"a-unique-object-name"),
            dataset(1, 120, b"\x12\x34"),
            dataset(1, 122, b"\0\x02"),
            dataset(2, 0, b"\0\x04"),
            dataset(2, 4, b"001:illustration"),
            dataset(2, 4, b"002:detail"),
            dataset(2, 5, b"Preview title"),
            dataset(2, 26, b"BRA"),
            dataset(2, 26, b"USA"),
            dataset(2, 27, b"S\xe3o Paulo\0"),
            dataset(2, 27, b"Boston"),
            dataset(2, 45, b"NEWS"),
            dataset(2, 45, b"WIRE"),
            dataset(2, 47, b"20261201"),
            dataset(2, 47, b"20261202"),
            dataset(2, 50, b"00000012"),
            dataset(2, 50, b"00000013"),
            dataset(1, 90, b"\x1b%G"),
            dataset(2, 5, "Títuło".encode()),
            dataset(2, 70, b"4.2"),
            dataset(2, 118, b"Photo Desk"),
            dataset(2, 118, b"City Desk"),
            dataset(2, 121, "Fotó".encode(), length_bytes=5),
            dataset(2, 130, b"04"),
            dataset(2, 131, b"L"),
            dataset(2, 150, b"2C"),
            dataset(2, 151, b"048000"),
            dataset(2, 152, b"16"),
            dataset(2, 153, b"000014"),
            dataset(2, 154, b"Thanks for listening"),
            dataset(2, 184, b"edition-28"),
            dataset(2, 185, b"master-0"),
            dataset(2, 186, b"short-1"),
            dataset(2, 187, b"unique-2"),
            dataset(2, 188, b"owner-3"),
            dataset(2, 225, b"assigned"),
            dataset(2, 228, b"12.34"),
            dataset(2, 230, b"Notes\ncontinue"),
            dataset(2, 231, b"Scanned\0\0Exported\0"),
            dataset(2, 232, b"Camera name"),
            dataset(2, 255, b"Architecture"),
            dataset(2, 255, b"Editorial"),
        ))
        for flags in (("-G1", "-s", "-a"), ("-G1", "-s"), ("-G1", "-j")):
            with self.subTest(flags=flags):
                self.compare_iptc(iim, *flags, "-IPTC:all")
        numeric = self.compare_iptc(iim, "-G1", "-n", "-j", "-IPTC:all")
        self.assertEqual(numeric["IPTC:FileFormat"], 11)
        self.assertEqual(numeric["IPTC:ImageOrientation"], "L")
        self.assertEqual(numeric["IPTC:ObjectName"], "Títuło")
        self.assertEqual(numeric["IPTC:ContentLocationName"], ["São Paulo", "Boston"])
        self.assertEqual(numeric["IPTC:ReferenceNumber"], ["00000012", "00000013"])
        self.assertEqual(numeric["IPTC:ReferenceDate"], ["2026:12:01", "2026:12:02"])
        self.assertEqual(numeric["IPTC:DocumentHistory"], "Scanned\nExported")

    def test_newsphoto_and_object_data(self):
        preview = b"\xff\xd8\xff\xd9"
        iim = b"".join((
            dataset(2, 125, b"caption bitmap"),
            dataset(2, 200, b"\0\x0b"),
            dataset(2, 201, b"\0\x01"),
            dataset(2, 202, preview),
            dataset(3, 0, b"\0\x04"),
            dataset(3, 10, struct.pack(">HI8sH", 5, 7, b"20261203", 42)),
            dataset(3, 20, b"\x07\x80"),
            dataset(3, 30, b"\x04\x38"),
            dataset(3, 40, b"\0\x01"),
            dataset(3, 50, b"\0\x01"),
            dataset(3, 55, b"\x02"),
            dataset(3, 60, b"\x03\x04"),
            dataset(3, 64, b"\x08"),
            dataset(3, 65, b"\x01"),
            dataset(3, 66, b"profile bytes"),
            dataset(3, 70, b"matrix bytes"),
            dataset(3, 80, b"lookup table bytes"),
            dataset(3, 84, b"\x01\0"),
            dataset(3, 85, b"color palette bytes"),
            dataset(3, 86, b"\x08"),
            dataset(3, 90, b"\x01"),
            dataset(3, 100, b"\x07"),
            dataset(3, 102, b"\x02"),
            dataset(3, 110, b"\xe0\0\0\x01"),
            dataset(3, 120, b"\x05"),
            dataset(3, 125, b"end-point bytes"),
            dataset(3, 130, b"\x01"),
            dataset(3, 135, b"\x08"),
            dataset(3, 140, b"\0\xff"),
            dataset(3, 145, b"\x02\x20"),
            dataset(7, 10, b"\x01"),
            dataset(7, 20, b"\0\0\x08\0"),
            dataset(7, 90, b"\0\0\x10\0"),
            dataset(7, 95, b"\0\0\x20\0"),
            dataset(8, 10, b"part one"),
            dataset(8, 10, b"\0\xff\0\xff\0"),
            dataset(9, 10, b"\0\0\x10\0"),
        ))
        self.compare_iptc(iim, "-G1", "-s", "-a", "-IPTC:all")
        self.compare_iptc(iim, "-G1", "-n", "-j", "-IPTC:all")
        values = self.compare_iptc(iim, "-G1", "-j", "-b", "-IPTC:all")
        self.assertEqual(values["IPTC:IPTCImageRotation"], 180)
        self.assertEqual(values["IPTC:IPTCImageWidth"], 1920)
        self.assertEqual(values["IPTC:DataCompressionMethod"], 3758096385)
        self.assertEqual(values["IPTC:SubFile"], ["part one", "base64:AP8A/wA="])
        self.assertEqual(self.compare_iptc(iim, "-b", "-IPTC:ObjectPreviewData"), preview)

    def test_unknown_enum_values_and_character_set_designators(self):
        iim = b"".join((
            dataset(1, 20, b"\x01\x2c"),
            dataset(1, 90, b"\x1b-A\x1b$B"),
            dataset(2, 8, b"02"),
            dataset(2, 10, b"1"),
            dataset(2, 75, b"A"),
            dataset(2, 90, b"Caf\xe9"),
            dataset(2, 131, b"x"),
            dataset(3, 60, b"\x03\x06"),
        )) + b"\0" * 8
        self.compare_iptc(iim, "-G1", "-s", "-IPTC:all")
        numbers = self.compare_iptc(iim, "-G1", "-j", "-n", "-IPTC:all")
        self.assertEqual(numbers["IPTC:CodedCharacterSet"], "\x1b-A\x1b$B")
        self.assertEqual(numbers["IPTC:ColorRepresentation"], 774)
        self.assertEqual(numbers["IPTC:Urgency"], 1)

    def test_truncated_new_dataset_rejected_without_mutation(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "bad.jpg"
            for data in (dataset(2, 27, b"Short")[:-2],
                         dataset(3, 20, b"\0\x01", length_bytes=8)[:-2],
                         b"\x1c\x02\xca\x80\x08" + b"\xff" * 8):
                malformed = jpeg_iptc(data)
                path.write_bytes(malformed)
                result = run(EXE, "-j", path)
                self.assertEqual(result.returncode, 1)
                self.assertEqual(result.stdout, b"")
                self.assertEqual(path.read_bytes(), malformed)


if __name__ == "__main__":
    unittest.main()
