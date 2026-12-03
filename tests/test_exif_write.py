"""IFD0 write checks against independent JPEG/TIFF bytes and ExifTool."""
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib


EXE = str(Path(sys.argv.pop(1)).resolve())
ORACLE = os.environ.get("EXIFTOOL", "exiftool")
JPEG = (Path(__file__).parent / "fixtures" / "gray-3x2.jpg").read_bytes()


def ascii_tiff(order="<", *, shared=False, duplicate=False, overlap=False, media_overlap=False):
    pack = lambda fmt, *values: struct.pack(order + fmt, *values)
    entries = [
        (0x010F, 2, 12, 0),             # Make at external offset
        (0x0110, 2, 4, b"A22\0"),       # Model inline
        (0x0112, 3, 1, 6),               # unrelated Orientation
    ]
    if shared:
        entries.append((0x0131, 2, 12, 0))
    if duplicate:
        entries.append((0x010F, 2, 12, 0))
    if overlap:
        entries[0] = (0x010F, 2, 12, 8)
    if media_overlap:
        entries.extend([(0x0111, 4, 1, 0), (0x0117, 4, 1, 12)])
    table_end = 8 + 2 + len(entries) * 12 + 4
    payload_offset = table_end
    body = bytearray(b"II" if order == "<" else b"MM")
    body.extend(pack("HIH", 42, 8, len(entries)))
    for tag, kind, count, value in entries:
        body.extend(pack("HHI", tag, kind, count))
        if tag == 0x010F:
            body.extend(pack("I", value if overlap else payload_offset))
        elif tag == 0x0131:
            body.extend(pack("I", payload_offset if shared else payload_offset + 12))
        elif tag == 0x0110:
            body.extend(b"A22\0")
        elif tag == 0x0112:
            body.extend(pack("HH", value, 0))
        elif tag == 0x0111:
            body.extend(pack("I", payload_offset))
        elif tag == 0x0117:
            body.extend(pack("I", value))
        else:
            body.extend(pack("I", payload_offset))
    body.extend(pack("I", 0))
    body.extend(b"Old camera\0\0")
    if shared:
        body.extend(b"Other text\0\0")
    elif duplicate:
        body.extend(b"Second text\0\0")
    return bytes(body)


def grayscale_tiff(order):
    pack = lambda fmt, *values: struct.pack(order + fmt, *values)
    pixels = b"\x11\x23\x42\x87\xac\xfe"
    make = b"Original Camera\0"
    entries = [
        (0x0100, 3, 1, 3), (0x0101, 3, 1, 2), (0x0102, 3, 1, 8),
        (0x0103, 3, 1, 1), (0x0106, 3, 1, 1), (0x010F, 2, len(make), None),
        (0x0111, 4, 1, None), (0x0112, 3, 1, 6), (0x0115, 3, 1, 1),
        (0x0116, 4, 1, 2), (0x0117, 4, 1, len(pixels)),
    ]
    root_end = 8 + 6 + 12 * len(entries)
    next_ifd = root_end + len(make) + len(pixels)
    data = bytearray(b"II" if order == "<" else b"MM")
    data += pack("HIH", 42, 8, len(entries))
    for tag, kind, count, value in entries:
        data += pack("HHI", tag, kind, count)
        if kind == 3:
            data += pack("HH", value, 0)
        else:
            offsets = {0x010F: root_end, 0x0111: root_end + len(make)}
            data += pack("I", offsets.get(tag, value))
    data += pack("I", next_ifd) + make + pixels
    data += pack("HHHI", 1, 0x010e, 2, 4) + b"IF1\0" + pack("I", 0)
    return bytes(data), root_end + len(make), pixels, next_ifd


def jpeg_with_exif(tiff):
    return JPEG[:2] + b"\xff\xe1" + struct.pack(">H", len(tiff) + 8) + b"Exif\0\0" + tiff + JPEG[2:]


def exif_segment(data):
    at = data.index(b"Exif\0\0") - 4
    size = struct.unpack_from(">H", data, at + 2)[0]
    return at, at + size + 2


def run(*args):
    return subprocess.run(args, text=True, capture_output=True, timeout=20)


class ExifAsciiWriterTests(unittest.TestCase):
    def test_update_external_and_inline_ascii_values_and_keep_other_tags(self):
        for order in ("<", ">"):
            with self.subTest(order=order), tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / "sample.tif"
                original = ascii_tiff(order)
                path.write_bytes(original)
                result = run(EXE, "-Make=New camera", "-overwrite_original", str(path))
                self.assertEqual(result.returncode, 0, result.stderr)
                oracle = run(ORACLE, "-j", "-G1", "-n", "-Make", "-Model", "-Orientation", str(path))
                self.assertEqual(oracle.returncode, 0, oracle.stderr)
                tags = json.loads(oracle.stdout)[0]
                self.assertEqual(tags["IFD0:Make"], "New camera")
                self.assertEqual(tags["IFD0:Model"], "A22")
                self.assertEqual(tags["IFD0:Orientation"], 6)
                after = path.read_bytes()
                self.assertEqual(len(after), len(original))
                # The IFD and unrelated values, including Orientation, remain byte-identical.
                self.assertEqual(after[:8 + 2 + 3 * 12 + 4], original[:8 + 2 + 3 * 12 + 4])
                self.assertEqual(after[8 + 2 + 3 * 12 + 4:], b"New camera\0\0")

                result = run(EXE, "-Model=XYZ", "-overwrite_original", str(path))
                self.assertEqual(result.returncode, 0, result.stderr)
                tags = json.loads(run(ORACLE, "-j", "-G1", "-Model", str(path)).stdout)[0]
                self.assertEqual(tags["IFD0:Model"], "XYZ")

    def test_rejects_shared_duplicate_and_overlapping_target_storage(self):
        for options in ({"shared": True}, {"duplicate": True}, {"overlap": True},
                        {"media_overlap": True}):
            with self.subTest(options=options), tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / "unsafe.tif"
                path.write_bytes(ascii_tiff(**options))
                before = path.read_bytes()
                result = run(EXE, "-Make=New", "-overwrite_original", str(path))
                self.assertEqual(result.returncode, 1)
                self.assertEqual(path.read_bytes(), before)

    def test_mixed_tiff_update_preserves_strip_and_next_ifd(self):
        for order in ("<", ">"):
            with self.subTest(order=order), tempfile.TemporaryDirectory() as directory:
                original, strip_offset, pixels, next_ifd = grayscale_tiff(order)
                native = Path(directory) / "native.tif"
                reference = Path(directory) / "reference.tif"
                for path in (native, reference):
                    path.write_bytes(original)
                    os.utime(path, (1600000000, 1600000000))
                args = ("-P", "-Make=Câmera estendida em TIFF", "-Artist=Érica", "-Orientation=")
                actual = run(EXE, *args, native)
                expected = run(ORACLE, *args, reference)
                self.assertEqual(actual.returncode, 0, actual.stderr)
                self.assertEqual(expected.returncode, 0, expected.stderr)
                self.assertEqual((actual.stdout, actual.stderr), (expected.stdout, expected.stderr))
                fields = ("-s", "-G1", "-n", "-IFD0:Make", "-Artist", "-Orientation",
                          "-IFD1:ImageDescription")
                reread = run(ORACLE, *fields, native)
                self.assertEqual(reread.stdout, run(ORACLE, *fields, reference).stdout)
                changed = native.read_bytes()
                self.assertEqual(changed[strip_offset:strip_offset + len(pixels)], pixels)
                self.assertEqual(changed[next_ifd:len(original)], original[next_ifd:])
                self.assertNotIn(b"Original Camera", changed)
                self.assertEqual(native.with_name("native.tif_original").read_bytes(), original)
                self.assertEqual(native.stat().st_mtime, 1600000000)

    def test_invalid_later_tiff_edit_leaves_whole_batch_unapplied(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "unsafe.tif"
            original = ascii_tiff(media_overlap=True)
            path.write_bytes(original)
            result = run(EXE, "-Model=Longer", "-Make=Unsafe", path)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertEqual(path.read_bytes(), original)
            self.assertFalse(path.with_name("unsafe.tif_original").exists())


class JpegIfd0WriterTests(unittest.TestCase):
    def assert_oracle_write(self, native, reference, assignment):
        actual = run(EXE, "-overwrite_original", assignment, native)
        expected = run(ORACLE, "-overwrite_original", assignment, reference)
        self.assertEqual(actual.returncode, 0, actual.stderr)
        self.assertEqual((actual.stdout, actual.stderr), (expected.stdout, expected.stderr))

    def assert_selected_tags(self, native, reference, *tags):
        wanted = ("-s", "-G1", "-n", *tags)
        actual = run(ORACLE, *wanted, native)
        expected = run(ORACLE, *wanted, reference)
        self.assertEqual(actual.returncode, 0, actual.stderr)
        self.assertEqual(actual.stdout, expected.stdout)
        return actual.stdout

    def test_create_exif_with_jfif_density_or_defaults(self):
        app0_end = 4 + struct.unpack_from(">H", JPEG, 4)[0]
        no_jfif = JPEG[:2] + JPEG[app0_end:]
        centimeters = JPEG[:13] + struct.pack(">BHH", 2, 72, 300) + JPEG[18:]
        for data, assignment in ((JPEG, "-Make=New Camera"), (no_jfif, "-Orientation#=6"),
                                 (centimeters, "-Artist=Tester")):
            with self.subTest(assignment=assignment), tempfile.TemporaryDirectory() as directory:
                native = Path(directory) / "native.jpg"
                reference = Path(directory) / "reference.jpg"
                native.write_bytes(data)
                reference.write_bytes(data)
                self.assert_oracle_write(native, reference, assignment)
                self.assert_selected_tags(native, reference, "-EXIF:all", "-ExifByteOrder")
                updated = native.read_bytes()
                start, end = exif_segment(updated)
                self.assertEqual(updated[:start] + updated[end:], data)
                self.assert_oracle_write(native, reference, assignment)
                deletion = assignment.partition("=")[0].removesuffix("#") + "="
                self.assert_oracle_write(native, reference, deletion)
                self.assertEqual(native.read_bytes(), data)
                self.assertEqual(reference.read_bytes(), data)

    def test_extend_and_remove_tags_in_both_byte_orders(self):
        for order in ("<", ">"):
            with self.subTest(order=order), tempfile.TemporaryDirectory() as directory:
                native = Path(directory) / "native.jpg"
                reference = Path(directory) / "reference.jpg"
                data = jpeg_with_exif(ascii_tiff(order))
                native.write_bytes(data)
                reference.write_bytes(data)
                selected = ("-Make", "-Model", "-Artist", "-Orientation")
                for assignment in ("-Model=A longer camera model", "-Make=A brand new camera",
                                   "-Artist=Ana", "-Make=", "-Orientation=", "-Artist="):
                    self.assert_oracle_write(native, reference, assignment)
                    self.assert_selected_tags(native, reference, *selected)
                updated = native.read_bytes()
                self.assertNotIn(b"Old camera", updated)
                self.assertNotIn(b"A brand new camera", updated)
                self.assertNotIn(b"A22", updated)
                self.assertNotIn(b"Ana\0", updated)
                start, end = exif_segment(updated)
                self.assertEqual(updated[:start] + updated[end:], JPEG)

    def test_mixed_assignments_use_last_value_and_keep_first_backup(self):
        for order in ("<", ">"):
            with self.subTest(order=order), tempfile.TemporaryDirectory() as directory:
                native = Path(directory) / "native.jpg"
                reference = Path(directory) / "reference.jpg"
                original = jpeg_with_exif(ascii_tiff(order))
                for path in (native, reference):
                    path.write_bytes(original)
                    os.utime(path, (1600000000, 1600000000))
                args = ("-P", "-Artist=Érica", "-IFD0:Model=", "-Make=ignored",
                        "-eXiF:MaKe=Câmera nova", "-Orientation=Rotate 90 CW", "-IFD0:Software=Tool")
                actual = run(EXE, *args, native)
                expected = run(ORACLE, *args, reference)
                self.assertEqual(actual.returncode, 0, actual.stderr)
                self.assertEqual((actual.stdout, actual.stderr), (expected.stdout, expected.stderr))
                fields = ("-IFD0:Artist", "-IFD0:Model", "-IFD0:Make", "-IFD0:Orientation",
                          "-IFD0:Software")
                self.assert_selected_tags(native, reference, *fields)
                result = run(EXE, "-s", "-G1", "-n", *fields, native)
                self.assertEqual(result.stdout, run(ORACLE, "-s", "-G1", "-n", *fields, native).stdout)
                changed = native.read_bytes()
                start, end = exif_segment(changed)
                self.assertEqual(changed[:start] + changed[end:], JPEG)
                self.assertNotIn(b"A22", changed)
                self.assertNotIn(b"ignored", changed)
                self.assertEqual(native.stat().st_mtime, 1600000000)

                args = ("-IFD0:Make=", "-Artist=", "-EXIF:Software=", "-Orientation#=")
                self.assertEqual(run(EXE, *args, native).returncode, 0)
                self.assertEqual(run(ORACLE, *args, reference).returncode, 0)
                self.assertEqual(native.read_bytes(), reference.read_bytes())
                self.assertEqual(native.read_bytes(), JPEG)
                self.assertEqual(native.with_name("native.jpg_original").read_bytes(), original)

    def test_invalid_field_in_batch_leaves_valid_edits_unapplied(self):
        with tempfile.TemporaryDirectory() as directory:
            native = Path(directory) / "native.jpg"
            original = jpeg_with_exif(ascii_tiff(shared=True))
            native.write_bytes(original)
            result = run(EXE, "-Artist=New", "-Make=Unsafe", "-Orientation#=3", native)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertEqual(native.read_bytes(), original)
            self.assertFalse(native.with_name("native.jpg_original").exists())

    def test_removal_preserves_custom_resolution_and_secondary_ifd(self):
        with tempfile.TemporaryDirectory() as directory:
            native = Path(directory) / "native.jpg"
            reference = Path(directory) / "reference.jpg"
            reference.write_bytes(JPEG)
            setup = run(ORACLE, "-overwrite_original", "-Make=Camera", "-EXIF:XResolution=72",
                        "-IFD1:ImageDescription=Preview", reference)
            self.assertEqual(setup.returncode, 0, setup.stderr)
            native.write_bytes(reference.read_bytes())
            self.assert_oracle_write(native, reference, "-Make=")
            tags = self.assert_selected_tags(native, reference, "-EXIF:all")
            self.assertIn("Preview", tags)
            self.assertRegex(tags, r"XResolution +: 72")
            self.assertNotIn("Camera", tags)

    def test_removal_of_absent_tag_does_not_create_exif(self):
        with tempfile.TemporaryDirectory() as directory:
            native = Path(directory) / "native.jpg"
            native.write_bytes(JPEG)
            result = run(EXE, "-Make=", native)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(native.read_bytes(), JPEG)
            self.assertFalse(native.with_name(native.name + "_original").exists())

    def test_rejects_malformed_exif_and_jpeg_before_creating_backup(self):
        exif = jpeg_with_exif(ascii_tiff())
        start, end = exif_segment(exif)
        malformed = (JPEG[:-2], exif[:end] + exif[start:],
                     jpeg_with_exif(ascii_tiff(shared=True)),
                     jpeg_with_exif(ascii_tiff(media_overlap=True)))
        with tempfile.TemporaryDirectory() as directory:
            native = Path(directory) / "unsafe.jpg"
            for data in malformed:
                native.write_bytes(data)
                result = run(EXE, "-Make=A longer camera model", native)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertEqual(native.read_bytes(), data)
                self.assertFalse(native.with_name(native.name + "_original").exists())


def png_chunk(kind, payload):
    return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload))


def png_fixture(*metadata, late=()):
    ihdr = struct.pack(">IIBBBBB", 2, 1, 8, 3, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", ihdr) +
            png_chunk(b"PLTE", b"\xff\x00\x00\x00\x00\xff") +
            png_chunk(b"tRNS", b"\xff\x90") + b"".join(metadata) +
            png_chunk(b"IDAT", zlib.compress(b"\0\0\1")) + b"".join(late) +
            png_chunk(b"IEND", b""))


def png_chunks(data):
    pos = 8
    while pos < len(data):
        size, kind = struct.unpack_from(">I4s", data, pos)
        end = pos + size + 12
        yield kind, data[pos:end]
        pos = end


class PngExifWriterTests(unittest.TestCase):
    def test_fresh_exif_uses_png_defaults_and_leaves_png_text(self):
        with tempfile.TemporaryDirectory() as directory:
            native = Path(directory) / "native.png"
            reference = Path(directory) / "reference.png"
            original = png_fixture(png_chunk(b"pHYs", struct.pack(">IIB", 11811, 5906, 1)),
                                   png_chunk(b"tEXt", b"Make\0Existing PNG"))
            for path in (native, reference):
                path.write_bytes(original)
            args = ("-overwrite_original", "-EXIF:Make=Câmera", "-IFD0:Artist=Érica",
                    "-Orientation#=6", "-ImageDescription=Test")
            actual = run(EXE, *args, native)
            expected = run(ORACLE, *args, reference)
            self.assertEqual(actual.returncode, 0, actual.stderr)
            self.assertEqual((actual.stdout, actual.stderr), (expected.stdout, expected.stderr))
            fields = ("-s", "-G1", "-n", "-EXIF:all", "-PNG:Make", "-ExifByteOrder")
            self.assertEqual(run(ORACLE, *fields, native).stdout, run(ORACLE, *fields, reference).stdout)
            after = list(png_chunks(native.read_bytes()))
            self.assertEqual([chunk for kind, chunk in after if kind != b"eXIf"],
                             [chunk for _, chunk in png_chunks(original)])
            self.assertIn(b"eXIf", [kind for kind, _ in after])
            exif = next(chunk for kind, chunk in after if kind == b"eXIf")
            self.assertEqual(struct.unpack(">I", exif[-4:])[0], zlib.crc32(exif[4:-4]))
            args = ("-overwrite_original", "-EXIF:Make=", "-IFD0:Artist=",
                    "-Orientation=", "-ImageDescription=")
            self.assertEqual(run(EXE, *args, native).returncode, 0)
            self.assertEqual(run(ORACLE, *args, reference).returncode, 0)
            self.assertEqual(native.read_bytes(), original)
            self.assertEqual(run(ORACLE, *fields, native).stdout, run(ORACLE, *fields, reference).stdout)

    def test_late_exif_edit_preserves_palette_compressed_pixels_and_backup(self):
        for order in ("<", ">"):
            with self.subTest(order=order), tempfile.TemporaryDirectory() as directory:
                native = Path(directory) / "native.png"
                reference = Path(directory) / "reference.png"
                original = png_fixture(late=(png_chunk(b"eXIf", ascii_tiff(order)),))
                for path in (native, reference):
                    path.write_bytes(original)
                    os.utime(path, (1600000000, 1600000000))
                args = ("-P", "-IFD0:Model=Camera model extended", "-EXIF:Make=", "-EXIF:Artist=Ana")
                actual = run(EXE, *args, native)
                expected = run(ORACLE, *args, reference)
                self.assertEqual(actual.returncode, 0, actual.stderr)
                self.assertEqual(actual.stdout, expected.stdout)
                self.assertEqual(actual.stderr, expected.stderr.replace(str(reference), str(native)))
                fields = ("-s", "-G1", "-n", "-Make", "-Model", "-Orientation", "-Artist")
                self.assertEqual(run(ORACLE, *fields, native).stdout, run(ORACLE, *fields, reference).stdout)
                chunks = list(png_chunks(native.read_bytes()))
                self.assertEqual([c for c in chunks if c[0] != b"eXIf"],
                                 [c for c in png_chunks(original) if c[0] != b"eXIf"])
                kinds = [kind for kind, _ in chunks]
                self.assertLess(kinds.index(b"eXIf"), kinds.index(b"IDAT"))
                self.assertEqual(native.with_name("native.png_original").read_bytes(), original)
                self.assertEqual(native.stat().st_mtime, 1600000000)

    def test_late_noop_matches_reference_warning_and_preserves_bytes(self):
        with tempfile.TemporaryDirectory() as directory:
            native = Path(directory) / "native.png"
            reference = Path(directory) / "reference.png"
            original = png_fixture(late=(png_chunk(b"eXIf", ascii_tiff()),))
            for path in (native, reference):
                path.write_bytes(original)
            actual = run(EXE, "-EXIF:Artist=", native)
            expected = run(ORACLE, "-EXIF:Artist=", reference)
            self.assertEqual(actual.returncode, 0, actual.stderr)
            self.assertEqual(actual.stdout, expected.stdout)
            self.assertEqual(actual.stderr, expected.stderr.replace(str(reference), str(native)))
            self.assertEqual(native.read_bytes(), original)
            self.assertFalse(native.with_name("native.png_original").exists())

    def test_refuses_corrupt_crc_and_duplicate_exif(self):
        with tempfile.TemporaryDirectory() as directory:
            native = Path(directory) / "unsafe.png"
            reference = Path(directory) / "reference.png"
            exif = png_chunk(b"eXIf", ascii_tiff())
            corrupt = exif[:-1] + bytes([exif[-1] ^ 1])
            for data in (png_fixture(corrupt), png_fixture(exif, exif)):
                for path in (native, reference):
                    path.write_bytes(data)
                actual = run(EXE, "-EXIF:Make=Replacement", native)
                expected = run(ORACLE, "-EXIF:Make=Replacement", reference)
                self.assertEqual(actual.returncode, 1, actual.stderr)
                self.assertEqual(actual.stdout, expected.stdout)
                self.assertEqual(actual.stderr, expected.stderr.replace(str(reference), str(native)))
                self.assertEqual(native.read_bytes(), data)
                self.assertFalse(native.with_name("unsafe.png_original").exists())



    def test_native_png_text_and_exif_use_distinct_namespaces(self):
        with tempfile.TemporaryDirectory() as directory:
            native = Path(directory) / "native.png"
            reference = Path(directory) / "reference.png"
            localized = png_chunk(b"iTXt", b"Software\0\0\0pt-BR\0Programa\0Local")
            custom = png_chunk(b"tEXt", b"Unknown\0Keep bytes")
            original = png_fixture(png_chunk(b"tEXt", b"make\0Before"), custom,
                                   png_chunk(b"zTXt", b"Software\0\0" + zlib.compress(b"Before")),
                                   localized)
            for path in (native, reference):
                path.write_bytes(original)
            args = ("-Make=Câmera", "-EXIF:Make=EXIF Camera", "-Software=Tool",
                    "-PNG:Comment=Mañana", "-Title=Discarded", "-PNG:Title=Example",
                    "-Author=Bob", "-Artist=Érica", "-CreationTime=2026-02-03T04:05:06+04:00",
                    "-PNG:ModifyDate=2026-02-03T08:09:10Z")
            actual = run(EXE, *args, native)
            expected = run(ORACLE, *args, reference)
            self.assertEqual(actual.returncode, 0, actual.stderr)
            self.assertEqual(expected.returncode, 0, expected.stderr)
            self.assertEqual((actual.stdout, actual.stderr), (expected.stdout, expected.stderr))
            native_chunks = [(k, c) for k, c in png_chunks(native.read_bytes()) if k != b"eXIf"]
            oracle_chunks = [(k, c) for k, c in png_chunks(reference.read_bytes()) if k != b"eXIf"]
            self.assertEqual(native_chunks, oracle_chunks)
            self.assertIn((b"iTXt", localized), native_chunks)
            self.assertIn((b"tEXt", custom), native_chunks)
            fields = ("-s", "-a", "-G1", "-PNG:Make", "-IFD0:Make", "-PNG:Artist", "-IFD0:Artist",
                      "-CreationTime", "-ModifyDate")
            self.assertEqual(run(EXE, *fields, native).stdout, run(ORACLE, *fields, reference).stdout)
            self.assertEqual(native.with_name("native.png_original").read_bytes(), original)
            for path, tool in ((native, EXE), (reference, ORACLE)):
                result = run(tool, "-overwrite_original", "-PNG:Make=", "-PNG:ModifyDate=", "-PNG:Title=", path)
                self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(run(ORACLE, *fields, native).stdout, run(ORACLE, *fields, reference).stdout)
            self.assertIn(b"EXIF Camera", native.read_bytes())
            self.assertNotIn("Câmera".encode(), native.read_bytes())

    def test_unqualified_png_write_updates_an_existing_ifd0_tag(self):
        with tempfile.TemporaryDirectory() as directory:
            native = Path(directory) / "native.png"
            reference = Path(directory) / "reference.png"
            for path in (native, reference):
                path.write_bytes(png_fixture(png_chunk(b"eXIf", ascii_tiff())))
            fields = ("-s", "-G1", "-PNG:Make", "-IFD0:Make")
            for assignment in ("-Make=Both", "-Make="):
                for path, tool in ((native, EXE), (reference, ORACLE)):
                    result = run(tool, "-overwrite_original", assignment, path)
                    self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(run(ORACLE, *fields, native).stdout, run(ORACLE, *fields, reference).stdout)

    def test_invalid_native_assignment_preserves_original(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "unsafe.png"
            original = png_fixture()
            path.write_bytes(original)
            result = run(EXE, "-PNG:Title=Valid", "-PNG:ModifyDate=fake", path)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertEqual(path.read_bytes(), original)
            self.assertFalse(path.with_name("unsafe.png_original").exists())


class ExifTagCopyTests(unittest.TestCase):
    def test_selected_copy_between_jpeg_and_tiff_keeps_destination_metadata_and_media(self):
        for source_suffix in ("jpg", "tif"):
            with self.subTest(source=source_suffix), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                source = root / f"source.{source_suffix}"
                source.write_bytes(jpeg_with_exif(ascii_tiff("<")) if source_suffix == "jpg"
                                   else grayscale_tiff(">")[0])
                assignments = ("-IFD0:Make=Câmera de teste", "-IFD0:Artist=Érica", "-IFD0:Model=Source Model",
                               "-IFD0:Copyright=Copyright Source", "-IFD0:Orientation#=8",
                               "-IFD0:ModifyDate=2025:04:03 05:06:07")
                setup = run(ORACLE, "-overwrite_original", *assignments, source)
                self.assertEqual(setup.returncode, 0, setup.stderr)
                original_source = source.read_bytes()

                jpeg = jpeg_with_exif(ascii_tiff(">"))
                _, end = exif_segment(jpeg)
                jpeg = jpeg[:end] + b"\xff\xfe\x00\x06Keep" + jpeg[end:]
                tiff, strip_offset, pixels, next_ifd = grayscale_tiff("<")
                target_jpeg = root / "target.jpg"
                target_tiff = root / "target.tif"
                reference_jpeg = root / "reference.jpg"
                reference_tiff = root / "reference.tif"
                for path, data in ((target_jpeg, jpeg), (reference_jpeg, jpeg),
                                   (target_tiff, tiff), (reference_tiff, tiff)):
                    path.write_bytes(data)
                    os.utime(path, (1600000000, 1600000000))

                args = ("-P", "-tagsfromfile", source, "-make", "-eXiF:Artist", "-All:Copyright",
                        "-IFD0:Orientation#", "-EXIF:ModifyDate")
                actual = run(EXE, *args, target_jpeg, target_tiff)
                expected = run(ORACLE, *args, reference_jpeg, reference_tiff)
                self.assertEqual(actual.returncode, 0, actual.stderr)
                self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                                 (expected.returncode, expected.stdout, expected.stderr))
                fields = ("-s", "-G1", "-n", "-Make", "-Model", "-Artist", "-Copyright", "-Orientation",
                          "-ModifyDate", "-Comment", "-IFD1:ImageDescription")
                for native, reference, before in ((target_jpeg, reference_jpeg, jpeg),
                                                   (target_tiff, reference_tiff, tiff)):
                    reread = run(ORACLE, *fields, native)
                    self.assertEqual(reread.returncode, 0, reread.stderr)
                    self.assertEqual(reread.stdout, run(ORACLE, *fields, reference).stdout)
                    self.assertIn("Câmera de teste", reread.stdout)
                    self.assertIn("Érica", reread.stdout)
                    self.assertNotIn("Source Model", reread.stdout)
                    self.assertEqual(native.with_name(native.name + "_original").read_bytes(), before)
                    self.assertEqual(native.stat().st_mtime, 1600000000)
                updated_jpeg = target_jpeg.read_bytes()
                before_start, before_end = exif_segment(jpeg)
                after_start, after_end = exif_segment(updated_jpeg)
                self.assertEqual(updated_jpeg[:after_start] + updated_jpeg[after_end:],
                                 jpeg[:before_start] + jpeg[before_end:])
                updated_tiff = target_tiff.read_bytes()
                self.assertEqual(updated_tiff[strip_offset:strip_offset + len(pixels)], pixels)
                self.assertEqual(updated_tiff[next_ifd:len(tiff)], tiff[next_ifd:])
                self.assertEqual(source.read_bytes(), original_source)

    def test_redirect_into_new_exif_and_keep_first_backup(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "source.jpg"
            native = root / "target.jpg"
            reference = root / "reference.jpg"
            source.write_bytes(jpeg_with_exif(ascii_tiff()))
            native.write_bytes(JPEG)
            reference.write_bytes(JPEG)
            fields = ("-s", "-G1", "-n", "-Artist", "-Software", "-Copyright", "-ImageDescription")
            for selectors in (("-EXIF:Artist < IFD0:Make", "-Model>Software", "-Copyright<Orientation#"),
                              ("-n", "-Artist<Make", "-Artist<Model", "-ImageDescription<Orientation")):
                args = ("-TagsFromFile", source, *selectors)
                actual = run(EXE, *args, native)
                expected = run(ORACLE, *args, reference)
                self.assertEqual(actual.returncode, 0, actual.stderr)
                self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                                 (expected.returncode, expected.stdout, expected.stderr))
                self.assertEqual(run(ORACLE, *fields, native).stdout, run(ORACLE, *fields, reference).stdout)
                self.assertEqual(native.with_name(native.name + "_original").read_bytes(), JPEG)

    def test_empty_value_and_zero_orientation_are_copied_with_overwrite(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "empty.jpg"
            native = root / "target.jpg"
            reference = root / "reference.jpg"
            tiff = (b"II" + struct.pack("<HIH", 42, 8, 2) + struct.pack("<HHII", 0x010F, 2, 1, 0) +
                    struct.pack("<HHIHHI", 0x0112, 3, 1, 0, 0, 0))
            source.write_bytes(jpeg_with_exif(tiff))
            for path in (native, reference):
                path.write_bytes(jpeg_with_exif(ascii_tiff()))
            args = ("-overwrite_original", "-TagsFromFile", source, "-Make", "-Orientation#")
            actual = run(EXE, *args, native)
            expected = run(ORACLE, *args, reference)
            self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                             (expected.returncode, expected.stdout, expected.stderr))
            fields = ("-j", "-G1", "-n", "-Make", "-Orientation", "-Model")
            reread = json.loads(run(ORACLE, *fields, native).stdout)[0]
            reference_tags = json.loads(run(ORACLE, *fields, reference).stdout)[0]
            self.assertEqual(reread, dict(reference_tags, SourceFile=str(native)))
            self.assertEqual(reread["IFD0:Make"], "")
            self.assertEqual(reread["IFD0:Orientation"], 0)
            self.assertFalse(native.with_name(native.name + "_original").exists())

    def test_missing_or_malformed_source_leaves_target_unchanged(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            target = root / "target.jpg"
            target.write_bytes(JPEG)
            fixtures = (("missing.jpg", None), ("no-exif.jpg", JPEG),
                        ("truncated.jpg", b"\xff\xd8\xff\xe1\x00\x42Exif\0\0x"),
                        ("truncated.tif", b"II\x2a\0\x08\0\0\0\x01\0"),
                        ("invalid-exif.jpg", jpeg_with_exif(b"invalid EXIF header")))
            for name, content in fixtures:
                with self.subTest(source=name):
                    source = root / name
                    if content is not None:
                        source.write_bytes(content)
                    args = ("-TagsFromFile", source, "-Make", target)
                    actual = run(EXE, *args)
                    expected = run(ORACLE, *args)
                    self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                                     (expected.returncode, expected.stdout, expected.stderr))
                    self.assertEqual(target.read_bytes(), JPEG)
                    self.assertFalse(target.with_name(target.name + "_original").exists())
                    if content is not None:
                        self.assertEqual(source.read_bytes(), content)


if __name__ == "__main__":
    unittest.main()
