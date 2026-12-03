"""Synthetic camera MakerNote and RAF checks against ExifTool 12.76."""
import hashlib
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
FIXTURES = Path(__file__).with_name("fixtures")
JPEG = (FIXTURES / "gray-3x2.jpg").read_bytes()


def nikon_tiff(outer="<", maker="<", signature=True):
    pack = lambda fmt, *args: struct.pack(outer + fmt, *args)
    note_pack = lambda fmt, *args: struct.pack(maker + fmt, *args)
    fields = [
        (1, 7, b"\x02\x10\0\0"),
        (4, 2, b"FINE\0"),
        (5, 2, b"AUTO\0"),
        (7, 2, b"AF-S\0"),
        (0x001D, 2, b"1234567\0"),
    ]
    ifd_offset = 8
    data_offset = ifd_offset + 2 + len(fields) * 12 + 4
    header = (b"II" if maker == "<" else b"MM") + note_pack("HI", 42, ifd_offset)
    rows = bytearray(note_pack("H", len(fields)))
    payload = bytearray()
    cursor = data_offset
    for tag, kind, value in fields:
        rows.extend(note_pack("HHI", tag, kind, len(value)))
        if len(value) <= 4:
            rows.extend(value.ljust(4, b"\0"))
        else:
            rows.extend(note_pack("I", cursor))
            payload.extend(value)
            cursor += len(value)
    rows.extend(note_pack("I", 0))
    prefix = b"Nikon\0\x02\x10\0\0" if signature else b"Other\0\0\0\0\0"
    note = prefix + header + rows + payload

    exif_offset = 26
    note_offset = 44
    root = (b"II" + pack("HIH", 42, 8, 1) +
            pack("HHII", 0x8769, 4, 1, exif_offset) + pack("I", 0))
    exif = (pack("H", 1) + pack("HHII", 0x927C, 7, len(note), note_offset) +
            pack("I", 0))
    return root + exif + note


def run(command, *args):
    return subprocess.run([command, *map(str, args)], capture_output=True, timeout=5)


def fuji_jpeg(order="<", *, bad_directory=False, bad_value=False, serial=b"ABCD20261201\0"):
    pack = lambda fmt, *values: struct.pack(order + fmt, *values)
    short = lambda value: struct.pack("<H", value)
    rows = [
        (0x0, 7, b"0130"), (0x10, 2, serial), (0x1000, 2, b"FINE\0"),
        (0x1001, 3, short(3)), (0x1002, 3, short(0x100)), (0x1005, 3, short(5600)),
        (0x1010, 3, short(2)), (0x1020, 3, short(1)), (0x1021, 3, short(1)),
        (0x1030, 3, short(0)), (0x1032, 3, short(6)), (0x1101, 3, short(5)),
        (0x1210, 3, short(0x10)),
    ]
    records = bytearray()
    payload = bytearray()
    payload_start = 12 + 2 + 12 * len(rows) + 4
    for tag, kind, value in rows:
        records.extend(struct.pack("<HHI", tag, kind, 1 if kind == 3 else len(value)))
        if len(value) <= 4:
            records.extend(value.ljust(4, b"\0"))
        else:
            offset = 0xfffffff0 if bad_value and tag == 0x10 else payload_start + len(payload)
            records.extend(struct.pack("<I", offset))
            payload.extend(value)
    note = b"".join([b"FUJIFILM", struct.pack("<IH", 0xffffffff if bad_directory else 12, len(rows)),
                     records, b"\0" * 4, payload])
    make = b"FUJIFILM\0"
    exif_start = 38 + len(make)
    tiff = b"".join([b"II" if order == "<" else b"MM", pack("HIH", 42, 8, 2),
                     pack("HHII", 0x010f, 2, len(make), 38), pack("HHII", 0x8769, 4, 1, exif_start),
                     pack("I", 0), make, pack("HHHIII", 1, 0x927c, 7, len(note), exif_start + 18, 0),
                     note])
    return JPEG[:2] + b"\xff\xe1" + struct.pack(">H", 8 + len(tiff)) + b"Exif\0\0" + tiff + JPEG[2:]


def make_raf(preview=b"", *, second=True, bad_offset=False, bad_table=False):
    def directory(entries):
        return struct.pack(">I", len(entries)) + b"".join(
            struct.pack(">HH", tag, len(value)) + value for tag, value in entries)

    dimensions = lambda *values: struct.pack(">" + "H" * len(values), *values)
    first = directory([
        (0x100, dimensions(3080, 4120)), (0x110, dimensions(4, 8)),
        (0x111, dimensions(3072, 4096)), (0x115, dimensions(3, 4)),
        (0x131, bytes([0, 1, 2, 1, 2, 0] * 6)),
        (0x2000, dimensions(100, 200, 101, 300, 100, 200, 101, 300)),
    ])
    second_dir = directory([(0x100, dimensions(100, 200)), (0x130, b"\x80\x01")]) if second else b""
    header = bytearray(128)
    header[:16] = b"FUJIFILMCCD-RAW "
    header[60:64] = b"0201"
    if preview:
        struct.pack_into(">II", header, 84, 0xfffffff0 if bad_offset else len(header), len(preview))
    start = len(header) + len(preview)
    struct.pack_into(">II", header, 92, start, len(first))
    if second:
        struct.pack_into(">II", header, 120, start + len(first), len(second_dir))
    if bad_table:
        first = first[:4] + b"\x01\0\xff\xff" + first[8:]
    return bytes(header) + preview + first + second_dir


def classic_camera_tiff(vendor, order, *, modern=False, bad_note=False, raw=False, preview=b""):
    pack = lambda fmt, *values: struct.pack(order + fmt, *values)
    camera = b"Panasonic\0" if vendor == "Panasonic" else b"OLYMPUS\0"
    first = 24 if raw and vendor == "Panasonic" and modern else 8
    root = [(0x10f, 2, len(camera), camera)]
    if raw and vendor == "Panasonic":
        root = [(1, 7, 4, b"0300"), (2, 3, 1, pack("H", 4000)),
                (3, 3, 1, pack("H", 3000)), (4, 3, 1, pack("H", 8)),
                (5, 3, 1, pack("H", 10)), (6, 3, 1, pack("H", 2992)),
                (7, 3, 1, pack("H", 3990)), (9, 3, 1, pack("H", 4)),
                (0xb, 3, 1, pack("H", 34316)), (0x11, 3, 1, pack("H", 320)),
                (0x2d, 3, 1, pack("H", 4))] + root
    elif raw:
        root = [(0x100, 4, 1, pack("I", 4000)), (0x101, 4, 1, pack("I", 3000))] + root
    if preview:
        root.append((0x2e, 7, len(preview), preview))

    fields = ([(1, 3, 1, pack("H", 7)), (2, 7, 4, b"\x00\x01\x02\x00"),
               (3, 3, 1, pack("H", 2)), (7, 3, 1, pack("H", 6)),
               (0x26, 7, 4, b"0270"), (0x8000, 7, 4, b"0130")]
              if vendor == "Panasonic" else
              [(0x201, 3, 1, pack("H", 3)), (0x202, 3, 1, pack("H", 2)),
               (0x203, 3, 1, pack("H", 0)), (0x207, 2, 6, b"D4040\0"),
               (0x209, 7, 14, b"DEMO CAMERA 1\0"), (0x102e, 4, 1, pack("I", 2560))])
    note_prefix = (b"Panasonic\0\0\0" if vendor == "Panasonic" else
                   b"OLYMPUS\0" + (b"II" if order == "<" else b"MM") + pack("H", 3)
                   if modern else b"OLYMP\0" + pack("H", 1))
    root.append((0x8769, 4, 1, b""))
    root.sort()
    exif_offset = first + 6 + 12 * len(root) + sum(len(value) for _, _, _, value in root if len(value) > 4)
    note_offset = exif_offset + 18
    note_base = 0 if vendor == "Olympus" and modern else note_offset
    note_at = note_base + len(note_prefix) + 6 + 12 * len(fields)
    raw_data = bytearray()
    note_entries = bytearray()
    for tag, kind, count, value in fields:
        note_entries.extend(pack("HHI", tag, kind, count))
        if len(value) > 4:
            note_entries.extend(pack("I", 0xfffffff0 if bad_note else note_at + len(raw_data)))
            raw_data.extend(value)
        else:
            note_entries.extend(value.ljust(4, b"\0"))
    note = note_prefix + pack("H", len(fields)) + note_entries + b"\0" * 4 + raw_data
    magic = 0x55 if raw and vendor == "Panasonic" else 0x4f52 if raw and not modern else 0x5352 if raw else 42
    header = (b"II" if order == "<" else b"MM") + pack("HI", magic, first)
    if first == 24:
        header += bytes.fromhex("88e774d8f8251d4d947a6e77822b5d6a")
    body = bytearray()
    entries = bytearray()
    body_at = first + 6 + 12 * len(root)
    for tag, kind, count, value in root:
        entries.extend(pack("HHI", tag, kind, count))
        if tag == 0x8769:
            entries.extend(pack("I", exif_offset))
        elif len(value) > 4:
            entries.extend(pack("I", body_at + len(body)))
            body.extend(value)
        else:
            entries.extend(value.ljust(4, b"\0"))
    return (header + pack("H", len(root)) + entries + b"\0" * 4 + body +
            pack("HHHIII", 1, 0x927c, 7, len(note), note_offset, 0) + note)


class MakerNoteTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        result = run(ORACLE, "-ver")
        if result.returncode or result.stdout.strip() != b"12.76":
            raise AssertionError(f"Set EXIFTOOL to version 12.76, got {result.stdout!r}")

    def test_nikon_type3_relative_offsets_and_values(self):
        with tempfile.TemporaryDirectory() as temp:
            for order in ("<", ">"):
                path = Path(temp) / ("nikon-le.tif" if order == "<" else "nikon-be.tif")
                path.write_bytes(nikon_tiff(maker=order))
                before = hashlib.sha256(path.read_bytes()).digest()
                args = ["-j", "-G1",       "-Nikon:MakerNoteVersion", "-Nikon:Quality",
                        "-Nikon:WhiteBalance", "-Nikon:FocusMode", "-Nikon:SerialNumber", path]
                actual = run(EXE, *args)
                expected = run(ORACLE, *args)
                self.assertEqual(actual.returncode, 0, actual.stderr)
                self.assertEqual(expected.returncode, 0, expected.stderr)
                self.assertEqual(actual.stderr, b"")
                self.assertEqual(json.loads(actual.stdout), json.loads(expected.stdout))
                result = json.loads(actual.stdout)[0]
                self.assertEqual(result["Nikon:MakerNoteVersion"], 21.6)
                self.assertEqual(result["Nikon:Quality"], "Fine")
                self.assertEqual(result["Nikon:WhiteBalance"], "Auto")
                self.assertEqual(result["Nikon:FocusMode"], "AF-S")
                self.assertEqual(result["Nikon:SerialNumber"], 1234567)
                self.assertEqual(hashlib.sha256(path.read_bytes()).digest(), before)

    def test_unknown_maker_signature_is_safely_ignored(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "unknown.tif"
            path.write_bytes(nikon_tiff(signature=False))
            result = run(EXE, "-j", "-G1", "-Make", path)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertNotIn(b"Nikon:", result.stdout)

    def compare(self, path, *args):
        native = run(EXE, "-j", "-G1", *args, path)
        oracle = run(ORACLE, "-j", "-G1", *args, path)
        self.assertEqual((native.returncode, native.stderr), (0, b""))
        self.assertEqual((native.returncode, native.stderr), (oracle.returncode, oracle.stderr))
        values = json.loads(native.stdout)
        self.assertEqual(values, json.loads(oracle.stdout))
        return values[0]

    def test_fuji_makernote_previews_and_endian_independence(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "fuji.jpg"
            for order in ("<", ">"):
                with self.subTest(order=order):
                    data = fuji_jpeg(order)
                    path.write_bytes(data)
                    display = self.compare(path, "-FujiFilm:all")
                    numeric = self.compare(path, "-n", "-FujiFilm:all")
                    self.assertEqual(display["FujiFilm:Version"], "0130")
                    self.assertEqual(display["FujiFilm:InternalSerialNumber"], "ABCD20261201")
                    self.assertEqual(display["FujiFilm:WhiteBalance"], "Daylight")
                    self.assertEqual(display["FujiFilm:FocusMode"], "Manual")
                    self.assertEqual(numeric["FujiFilm:WhiteBalance"], 256)
                    self.assertEqual(numeric["FujiFilm:FocusMode"], 1)
                    args = ("-s", "-G1", "-FujiFilm:FocusMode", "-FujiFilm:Quality", path)
                    native = run(EXE, *args)
                    oracle = run(ORACLE, *args)
                    self.assertEqual((native.returncode, native.stdout, native.stderr),
                                     (oracle.returncode, oracle.stdout, oracle.stderr))
                    self.assertEqual(path.read_bytes(), data)

    def test_raf_with_and_without_embedded_preview(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "fixture.raf"
            selectors = ("-FileType", "-FileTypeExtension", "-MIMEType", "-RAFVersion",
                         "-ImageWidth", "-ImageHeight", "-RAF:all", "-RAF2:all", "-FujiFilm:all")
            for preview in (b"", fuji_jpeg(">")):
                data = make_raf(preview)
                path.write_bytes(data)
                display = self.compare(path, *selectors)
                numeric = self.compare(path, "-n", *selectors)
                self.assertEqual(display["File:FileType"], "RAF")
                self.assertEqual(display["File:RAFVersion"], "0201")
                self.assertEqual(display["RAF:RawImageFullSize"], "4120x3080")
                self.assertEqual(display["RAF2:RawImageFullSize"], "200x100")
                self.assertEqual(display["RAF:RawImageAspectRatio"], "4:3")
                self.assertEqual(numeric["RAF:RawImageAspectRatio"], "4 3")
                self.assertEqual(display.get("File:ImageWidth"), 3 if preview else None)
                self.assertEqual(display.get("FujiFilm:FocusMode"), "Manual" if preview else None)
                self.assertEqual(run(EXE, "--probe", path).stdout, b"RAF\n")
                self.assertEqual(path.read_bytes(), data)
            selected = self.compare(path, "-RAF:RawImageFullSize")
            self.assertEqual(set(selected), {"SourceFile", "RAF:RawImageFullSize", "RAF2:RawImageFullSize"})

    def test_binary_raw_previews_and_embedded_boundaries(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            preview = fuji_jpeg() + b"\x00\xff" * 33_000
            sources = ((root / "image.raf", make_raf(preview), "PreviewImage"),
                       (root / "image.rw2", classic_camera_tiff("Panasonic", "<", raw=True,
                                                               modern=True, preview=preview), "JpgFromRaw"))
            for path, data, tag in sources:
                with self.subTest(tag=tag):
                    path.write_bytes(data)
                    args = ("-b", f"-{tag}", path)
                    a = run(EXE, *args)
                    b = run(ORACLE, *args)
                    self.assertEqual((a.returncode, a.stdout, a.stderr), (0, preview, b""))
                    self.assertEqual((a.returncode, a.stdout, a.stderr), (b.returncode, b.stdout, b.stderr))
                    self.compare(path, "-b", f"-{tag}")
                    self.compare(path, f"-{tag}")
                    self.assertEqual(path.read_bytes(), data)

    def test_fuji_serial_display_decodes_model_and_date(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "serial.jpg"
            encoded = b"SYN123 5A2D31323334090801A1B2C3D4E5F6"
            data = fuji_jpeg(serial=encoded + b"\0")
            path.write_bytes(data)
            display = self.compare(path, "-FujiFilm:InternalSerialNumber")
            numeric = self.compare(path, "-n", "-FujiFilm:InternalSerialNumber")
            field = "FujiFilm:InternalSerialNumber"
            self.assertEqual(display[field], "SYN123 Z-1234 2009:08:01 A1B2C3D4E5F6")
            self.assertEqual(numeric[field], encoded.decode())
            self.assertEqual(path.read_bytes(), data)

    def test_malformed_fuji_offsets_are_bounded(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "broken.jpg"
            for variant in ({"bad_directory": True}, {"bad_value": True}):
                data = fuji_jpeg(**variant)
                path.write_bytes(data)
                result = run(EXE, "-j", "-G1", "-Make", "-FujiFilm:all", path)
                self.assertEqual(result.returncode, 0, result.stderr)
                tags = json.loads(result.stdout)[0]
                self.assertEqual(tags["IFD0:Make"], "FUJIFILM")
                self.assertNotIn("FujiFilm:InternalSerialNumber", tags)
                self.assertEqual(path.read_bytes(), data)
            path = Path(temp) / "broken.raf"
            for variant in ({"bad_offset": True}, {"bad_table": True}):
                data = make_raf(fuji_jpeg(), **variant)
                path.write_bytes(data)
                result = run(EXE, "-j", "-RAF:all", path)
                self.assertEqual(result.returncode, 1)
                self.assertEqual(result.stdout, b"")
                self.assertEqual(path.read_bytes(), data)

    def test_olympus_raw_signatures_and_makernote_offsets(self):
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "camera.orf"
            fields = ("-FileType", "-FileTypeExtension", "-MIMEType", "-Make", "-ImageWidth",
                      "-ImageHeight", "-Olympus:all")
            for order, modern in (("<", False), (">", True)):
                with self.subTest(order=order, modern=modern):
                    original = classic_camera_tiff("Olympus", order, modern=modern, raw=True)
                    path.write_bytes(original)
                    tags = self.compare(path, *fields)
                    numeric = self.compare(path, "-n", *fields)
                    self.assertEqual(tags["File:FileType"], "ORF")
                    self.assertEqual(tags["Olympus:CameraID"], "DEMO CAMERA 1")
                    self.assertEqual(tags["Olympus:CameraType"], "E-1")
                    self.assertEqual(numeric["Olympus:CameraType"], "D4040")
                    self.assertEqual(tags["Olympus:Macro"], "Super Macro")
                    self.assertEqual(numeric["Olympus:Macro"], 2)
                    self.assertEqual(path.read_bytes(), original)
            broken_note = classic_camera_tiff("Olympus", "<", raw=True, bad_note=True)
            path.write_bytes(broken_note)
            output = run(EXE, "-j", "-G1", "-Make", "-Olympus:CameraID", path)
            self.assertEqual(output.returncode, 0, output.stderr)
            self.assertNotIn(b"Olympus:CameraID", output.stdout)
            self.assertEqual(path.read_bytes(), broken_note)

    def test_panasonic_raw_sensor_composites_and_makernotes(self):
        with tempfile.TemporaryDirectory() as temporary:
            fields = ("-FileType", "-FileTypeExtension", "-MIMEType", "-Make", "-PanasonicRawVersion",
                      "-SensorWidth", "-SensorHeight", "-ImageWidth", "-ImageHeight", "-CFAPattern",
                      "-Compression", "-RedBalance", "-RawFormat", "-Panasonic:all")
            for extension in ("raw", "rw2", "rwl"):
                with self.subTest(extension=extension):
                    path = Path(temporary) / f"photo.{extension}"
                    data = classic_camera_tiff("Panasonic", "<", raw=True, modern=extension != "raw",
                                               preview=JPEG)
                    path.write_bytes(data)
                    display = self.compare(path, *fields)
                    numeric = self.compare(path, "-n", *fields)
                    self.assertEqual(display["File:FileType"], extension.upper())
                    self.assertEqual(numeric["IFD0:SensorWidth"], 4000)
                    self.assertEqual(numeric["Composite:ImageWidth"], 3980)
                    self.assertEqual(numeric["Composite:ImageHeight"], 2984)
                    self.assertEqual(display["Panasonic:FirmwareVersion"], "0.1.2.0")
                    self.assertEqual(numeric["Panasonic:FirmwareVersion"], "0 1 2 0")
                    self.assertEqual(path.read_bytes(), data)
            for flags in ((), ("-e",)):
                args = (*flags, "-s", "-ImageHeight", "-ImageWidth", path)
                native = run(EXE, *args)
                oracle = run(ORACLE, *args)
                self.assertEqual((native.returncode, native.stdout, native.stderr),
                                 (oracle.returncode, oracle.stdout, oracle.stderr))
            damaged = bytearray(data)
            ifd = struct.unpack_from("<I", damaged, 4)[0]
            count = struct.unpack_from("<H", damaged, ifd)[0]
            preview_entry = next(ifd + 2 + index * 12 for index in range(count)
                                 if struct.unpack_from("<H", damaged, ifd + 2 + index * 12)[0] == 0x2e)
            struct.pack_into("<I", damaged, preview_entry + 8, 0xfffffff0)
            malformed = bytes(damaged)
            path.write_bytes(malformed)
            result = run(EXE, "-j", "-SensorWidth", path)
            self.assertEqual(result.returncode, 1)
            self.assertEqual(result.stdout, b"")
            self.assertEqual(path.read_bytes(), malformed)


if __name__ == "__main__":
    unittest.main()
