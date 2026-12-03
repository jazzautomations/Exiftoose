"""ICC XYZ colorant tags compared with ExifTool 12.76."""
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

EXE = str(Path(sys.argv.pop(1)).resolve())
ORACLE = os.environ.get("EXIFTOOL", "exiftool")


def xyz_tag(values):
    return b"XYZ " + bytes(4) + b"".join(struct.pack(">i", round(value * 65536)) for value in values)


def profile(bad_offset=False):
    tags = [(b"wtpt", xyz_tag((0.9642, 1.0, 0.8249))),
            (b"bkpt", xyz_tag((0.0, 0.0, 0.0)))]
    header = bytearray(128)
    header[4:8] = b"test"
    header[8:12] = b"\x04\x30\0\0"
    header[12:24] = b"mntrRGB XYZ "
    struct.pack_into(">6H", header, 24, 2026, 12, 2, 12, 0, 0)
    header[36:44] = b"acspAPPL"
    header[48:56] = b"APPLtest"
    struct.pack_into(">Q", header, 56, 0x8000000000000001)
    struct.pack_into(">I", header, 64, 0)
    header[80:84] = b"APPL"
    header[84:100] = bytes(range(16))
    table = bytearray(struct.pack(">I", len(tags)))
    offset = 132 + len(tags) * 12
    payload = bytearray()
    for index, (signature, data) in enumerate(tags):
        current = offset + len(payload)
        if bad_offset and index == 0:
            current = 0xfffffff0
        table.extend(signature + struct.pack(">II", current, len(data)))
        payload.extend(data)
    data = header + table + payload
    struct.pack_into(">I", data, 0, len(data))
    return bytes(data)


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=20)


class IccXyzTags(unittest.TestCase):
    def test_icc_header_identity_fields_match_oracle(self):
        data = profile()
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "identity.icc"
            path.write_bytes(data)
            fields = ("-PrimaryPlatform", "-DeviceManufacturer", "-DeviceModel",
                      "-DeviceAttributes", "-ProfileCreator", "-ProfileID")
            for args in (("-G1", "-s", *fields), ("-j", "-G1", *fields),
                         ("-j", "-G1", "-n", *fields)):
                actual, expected = run(EXE, *args, path), run(ORACLE, *args, path)
                self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                                 (expected.returncode, expected.stdout, expected.stderr))

    def test_media_white_and_black_points_match_oracle(self):
        data = profile()
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "xyz.icc"
            path.write_bytes(data)
            args = ("-G1", "-s", "-MediaWhitePoint", "-MediaBlackPoint")
            actual, expected = run(EXE, *args, path), run(ORACLE, *args, path)
            self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                             (expected.returncode, expected.stdout, expected.stderr))
            self.assertEqual(actual.returncode, 0, actual.stderr)
            self.assertIn(b"[ICC_Profile]   MediaWhitePoint", actual.stdout)
            self.assertIn(b"[ICC_Profile]   MediaBlackPoint", actual.stdout)
            numeric = run(EXE, "-j", "-n", "-G1", "-MediaWhitePoint", "-MediaBlackPoint", path)
            reference = run(ORACLE, "-j", "-n", "-G1", "-MediaWhitePoint", "-MediaBlackPoint", path)
            self.assertEqual((numeric.returncode, numeric.stdout, numeric.stderr),
                             (reference.returncode, reference.stdout, reference.stderr))
            self.assertEqual(path.read_bytes(), data)

    def test_bad_xyz_offset_warns_and_omits_field_like_oracle(self):
        data = profile(bad_offset=True)
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "bad.icc"
            path.write_bytes(data)
            for args in (("-G1", "-s", "-MediaWhitePoint"),
                         ("-j", "-G1", "-MediaWhitePoint")):
                result, reference = run(EXE, *args, path), run(ORACLE, *args, path)
                self.assertEqual((result.returncode, result.stdout, result.stderr),
                                 (reference.returncode, reference.stdout, reference.stderr))
                self.assertEqual(result.returncode, 0, result.stderr)
                if args[0] != "-j":
                    self.assertEqual(result.stdout, b"")
            self.assertEqual(path.read_bytes(), data)

    def test_truncated_tag_table_reports_known_json_error_shape_gap(self):
        data = bytearray(profile())
        struct.pack_into(">I", data, 128, 20)  # Declares entries beyond the profile.
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "truncated.icc"
            path.write_bytes(data)
            result = run(EXE, "-j", path)
            reference = run(ORACLE, "-j", path)
            self.assertEqual(result.returncode, 1)
            self.assertEqual(reference.returncode, 1)
            # ExifTool serializes its partial file metadata and warning/error in JSON.
            self.assertIn(b'"Warning": "Bad ICC_Profile table (20 entries)"', reference.stdout)
            self.assertIn(b'"Error": "File format error"', reference.stdout)
            # Exiftoose currently returns its generic parser error on stderr instead.
            self.assertEqual(result.stdout, b"")
            self.assertIn(b"Error: Invalid or unreadable metadata", result.stderr)
            self.assertNotEqual((result.stdout, result.stderr), (reference.stdout, reference.stderr))
            self.assertEqual(path.read_bytes(), data)


if __name__ == "__main__":
    unittest.main()
