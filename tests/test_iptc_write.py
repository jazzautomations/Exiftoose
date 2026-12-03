"""JPEG IPTC/IIM writes compared with ExifTool 12.76 and IRB preservation."""
import json
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest

from test_exif_write import EXE

ORACLE = os.environ.get("EXIFTOOL", "exiftool")
JPEG = (Path(__file__).parent / "fixtures" / "gray-3x2.jpg").read_bytes()


def iim(record, dataset, value):
    return b"\x1c" + bytes((record, dataset)) + struct.pack(">H", len(value)) + value


def resource(resource_id, value, name=b""):
    name_field = bytes((len(name),)) + name
    if len(name_field) & 1:
        name_field += b"\0"
    result = b"8BIM" + struct.pack(">H", resource_id) + name_field + struct.pack(">I", len(value)) + value
    if len(value) & 1:
        result += b"\0"
    return result


def app13(resources):
    payload = b"Photoshop 3.0\0" + b"".join(resources)
    return b"\xff\xed" + struct.pack(">H", len(payload) + 2) + payload


def fixture():
    packet = b"".join((iim(2, 90, b"Old Town"), iim(2, 25, b"old"), iim(2, 120, b"Old caption")))
    # A named, unrelated Photoshop resource must survive edits byte-for-byte.
    return JPEG[:2] + app13((resource(0x0404, packet), resource(0x0422, b"vendor\x00data", b"keep"))) + JPEG[2:]


def fixture_with_utf8_charset():
    packet = iim(1, 90, b"\x1b%G") + iim(2, 90, b"Old")
    return JPEG[:2] + app13((resource(0x0404, packet),)) + JPEG[2:]


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=30)


def irb_resources(data):
    pos = 2
    found = []
    while pos < len(data) and data[pos:pos + 2] != b"\xff\xda":
        if data[pos] != 0xff:
            raise AssertionError("bad marker alignment")
        marker = data[pos + 1]
        size = struct.unpack_from(">H", data, pos + 2)[0]
        end = pos + size + 2
        if marker == 0xed and data[pos + 4:pos + 18] == b"Photoshop 3.0\0":
            cursor = pos + 18
            while cursor < end:
                start = cursor
                if data[cursor:cursor + 4] != b"8BIM":
                    raise AssertionError("bad Photoshop resource signature")
                rid = struct.unpack_from(">H", data, cursor + 4)[0]
                name_size = data[cursor + 6]
                cursor += 6 + 1 + name_size
                if (1 + name_size) & 1:
                    cursor += 1
                length = struct.unpack_from(">I", data, cursor)[0]
                cursor += 4 + length + (length & 1)
                found.append((rid, data[start:cursor]))
        pos = end
    return found


def without_app13(data):
    out = bytearray(data[:2])
    pos = 2
    while pos < len(data) and data[pos:pos + 2] != b"\xff\xda":
        size = struct.unpack_from(">H", data, pos + 2)[0]
        end = pos + size + 2
        if data[pos + 1] != 0xed:
            out.extend(data[pos:end])
        pos = end
    out.extend(data[pos:])
    return bytes(out)


def iptc_packets(data):
    result = []
    for rid, raw in irb_resources(data):
        if rid != 0x0404:
            continue
        name_size = raw[6]
        value_start = 6 + 1 + name_size
        if (1 + name_size) & 1:
            value_start += 1
        size = struct.unpack_from(">I", raw, value_start)[0]
        value_start += 4
        result.append(raw[value_start:value_start + size])
    return result


class IptcWriter(unittest.TestCase):
    def compare_tags(self, native_path, reference_path):
        tags = ("-IPTC:City", "-IPTC:Keywords", "-IPTC:Caption-Abstract",
                "-IPTC:DateCreated", "-IPTC:TimeCreated")
        for flags in (("-s", "-a", "-G1"), ("-j", "-G1", "-n")):
            native = run(EXE, *flags, *tags, native_path)
            reference = run(ORACLE, *flags, *tags, reference_path)
            self.assertEqual(native.returncode, reference.returncode, native.stderr + reference.stderr)
            if flags[0] == "-j":
                actual, expected = json.loads(native.stdout), json.loads(reference.stdout)
                for record in actual + expected:
                    record.pop("SourceFile", None)
                self.assertEqual(actual, expected)
            else:
                self.assertEqual(native.stdout, reference.stdout)

    def test_set_fields_match_oracle_and_keep_other_photoshop_resources(self):
        with tempfile.TemporaryDirectory() as folder:
            native_path, oracle_path = Path(folder) / "native.jpg", Path(folder) / "oracle.jpg"
            original = fixture()
            native_path.write_bytes(original)
            oracle_path.write_bytes(original)
            args = ("-IPTC:City=São Paulo", "-IPTC:Keywords=first", "-IPTC:Keywords=second",
                    "-IPTC:Caption-Abstract=Uma manhã clara", "-IPTC:DateCreated=2026:12:03",
                    "-IPTC:TimeCreated=09:08:07-03:00")
            native = run(EXE, *args, native_path)
            oracle = run(ORACLE, *args, oracle_path)
            self.assertEqual((native.returncode, native.stdout, native.stderr),
                             (oracle.returncode, oracle.stdout, oracle.stderr))
            self.compare_tags(native_path, oracle_path)
            self.assertEqual(iptc_packets(native_path.read_bytes()), iptc_packets(oracle_path.read_bytes()))
            charset = run(EXE, "-s", "-IPTC:CodedCharacterSet", native_path)
            self.assertEqual(charset.stdout, b"")
            original_unknown = [raw for rid, raw in irb_resources(original) if rid == 0x0422]
            updated_unknown = [raw for rid, raw in irb_resources(native_path.read_bytes()) if rid == 0x0422]
            self.assertEqual(updated_unknown, original_unknown)
            self.assertEqual(without_app13(native_path.read_bytes()), without_app13(original))

    def test_delete_selected_field_and_then_all_supported_fields(self):
        with tempfile.TemporaryDirectory() as folder:
            native_path, oracle_path = Path(folder) / "native.jpg", Path(folder) / "oracle.jpg"
            original = fixture()
            for path in (native_path, oracle_path):
                path.write_bytes(original)
            for args in (("-IPTC:Keywords=",), ("-IPTC:City=", "-IPTC:Caption-Abstract=")):
                native = run(EXE, *args, native_path)
                oracle = run(ORACLE, *args, oracle_path)
                self.assertEqual((native.returncode, native.stdout, native.stderr),
                                 (oracle.returncode, oracle.stdout, oracle.stderr))
                self.compare_tags(native_path, oracle_path)
                self.assertEqual(iptc_packets(native_path.read_bytes()), iptc_packets(oracle_path.read_bytes()))
            self.assertEqual([rid for rid, _ in irb_resources(native_path.read_bytes())], [0x0422])

    def test_delete_all_iptc_resources_but_keep_other_irb_resources(self):
        with tempfile.TemporaryDirectory() as folder:
            native_path, oracle_path = Path(folder) / "native.jpg", Path(folder) / "oracle.jpg"
            original = fixture()
            native_path.write_bytes(original)
            oracle_path.write_bytes(original)
            native = run(EXE, "-IPTC:all=", native_path)
            oracle = run(ORACLE, "-IPTC:all=", oracle_path)
            self.assertEqual((native.returncode, native.stdout, native.stderr),
                             (oracle.returncode, oracle.stdout, oracle.stderr))
            self.assertEqual([rid for rid, _ in irb_resources(native_path.read_bytes())], [0x0422])
            self.assertEqual(without_app13(native_path.read_bytes()), without_app13(original))
            self.assertEqual(without_app13(oracle_path.read_bytes()), without_app13(original))

    def test_create_packet_when_jpeg_has_no_iptc(self):
        with tempfile.TemporaryDirectory() as folder:
            native_path, oracle_path = Path(folder) / "native.jpg", Path(folder) / "oracle.jpg"
            original = JPEG[:2] + app13((resource(0x0422, b"vendor data", b"keep"),)) + JPEG[2:]
            native_path.write_bytes(original)
            oracle_path.write_bytes(original)
            args = ("-IPTC:City=Recife", "-IPTC:Keywords=coast", "-IPTC:Keywords=evening")
            native = run(EXE, *args, native_path)
            oracle = run(ORACLE, *args, oracle_path)
            self.assertEqual((native.returncode, native.stdout, native.stderr),
                             (oracle.returncode, oracle.stdout, oracle.stderr))
            self.compare_tags(native_path, oracle_path)
            self.assertEqual(iptc_packets(native_path.read_bytes()), iptc_packets(oracle_path.read_bytes()))
            self.assertEqual([raw for rid, raw in irb_resources(native_path.read_bytes()) if rid == 0x0422],
                             [resource(0x0422, b"vendor data", b"keep")])
            self.assertEqual(without_app13(native_path.read_bytes()), without_app13(original))

    def test_explicit_utf8_charset_and_preexisting_marker(self):
        for original, args in (
            (JPEG, ("-IPTC:CodedCharacterSet=UTF8", "-IPTC:City=São Paulo")),
            (fixture_with_utf8_charset(), ("-IPTC:City=São Paulo",)),
        ):
            with self.subTest(args=args), tempfile.TemporaryDirectory() as folder:
                native_path, oracle_path = Path(folder) / "native.jpg", Path(folder) / "oracle.jpg"
                native_path.write_bytes(original)
                oracle_path.write_bytes(original)
                native = run(EXE, *args, native_path)
                oracle = run(ORACLE, *args, oracle_path)
                self.assertEqual((native.returncode, native.stdout, native.stderr),
                                 (oracle.returncode, oracle.stdout, oracle.stderr))
                self.compare_tags(native_path, oracle_path)
                self.assertEqual(iptc_packets(native_path.read_bytes()), iptc_packets(oracle_path.read_bytes()))

    def test_windows_1252_and_unrepresentable_character(self):
        for value, expect_warning in (("€uro", False), ("🙂", True)):
            with self.subTest(value=value), tempfile.TemporaryDirectory() as folder:
                native_path, oracle_path = Path(folder) / "native.jpg", Path(folder) / "oracle.jpg"
                native_path.write_bytes(JPEG)
                oracle_path.write_bytes(JPEG)
                args = (f"-IPTC:City={value}",)
                native = run(EXE, *args, native_path)
                oracle = run(ORACLE, *args, oracle_path)
                self.assertEqual(native.returncode, oracle.returncode)
                self.assertEqual(native.stdout, oracle.stdout)
                self.assertEqual(iptc_packets(native_path.read_bytes()), iptc_packets(oracle_path.read_bytes()))
                self.compare_tags(native_path, oracle_path)
                if expect_warning:
                    warning = b"Some character(s) could not be encoded in Latin"
                    self.assertIn(warning, native.stderr)
                    self.assertIn(warning, oracle.stderr)


if __name__ == "__main__":
    unittest.main()
