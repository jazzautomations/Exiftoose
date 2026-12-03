"""Core JPEG/TIFF tag checks against independent values and ExifTool 12.76."""
from datetime import datetime, timedelta
import fcntl
import hashlib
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
FIXTURES = Path(__file__).with_name("fixtures")
JPEG = (FIXTURES / "gray-3x2.jpg").read_bytes()
GIF = (FIXTURES / "rgba-3x2.gif").read_bytes()
FIELDS = [
    "-Orientation", "-Make", "-Model", "-DateTimeOriginal", "-ExifImageWidth",
    "-ExifImageHeight", "-ImageWidth", "-ImageHeight",
]


CAMERA_FIELDS = ["-ExposureTime", "-FNumber", "-ISO", "-ExposureCompensation", "-FocalLength"]
GPS_FIELDS = ["-GPSVersionID", "-GPSLatitudeRef", "-GPSLatitude", "-GPSLongitudeRef",
              "-GPSLongitude", "-GPSAltitudeRef", "-GPSAltitude", "-GPSPosition",
              "-GPSDateStamp", "-GPSTimeStamp", "-GPSDateTime"]


XMP_PACKET = """<?xpacket begin="" id="sample"?>
<x:xmpmeta xmlns:x="adobe:ns:meta/">
<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
<r:Description r:about="" xmlns:d="http://purl.org/dc/elements/1.1/" xmlns:b="http://ns.adobe.com/xap/1.0/" xmlns:p="http://ns.adobe.com/photoshop/1.0/" b:CreatorTool="Exiftoose &amp; Co" b:Rating="4" p:City="São Paulo">
<d:title><r:Alt><r:li xml:lang="pt-BR">Título</r:li><r:li xml:lang="x-default">Sample title</r:li></r:Alt></d:title>
<d:description><r:Alt><r:li xml:lang="x-default">Descriptor &lt;one&gt;</r:li></r:Alt></d:description>
<d:rights><r:Alt><r:li xml:lang="en-US">For testing</r:li></r:Alt></d:rights>
<d:creator><r:Seq><r:li>Ana</r:li><r:li>Beto</r:li></r:Seq></d:creator>
<d:subject><r:Bag><r:li>design</r:li><r:li>sample</r:li></r:Bag></d:subject>
<b:CreateDate>2026-12-01T13:14:15.123-03:00</b:CreateDate>
</r:Description></r:RDF></x:xmpmeta>
<?xpacket end="w"?>
""".encode("utf-8")


def unique_object(items):
    result = {}
    for key, value in items:
        if key in result:
            raise ValueError(f"duplicate JSON key: {key}")
        result[key] = value
    return result


def exif_tiff(order):
    def pack(fmt, *items):
        return struct.pack(order + fmt, *items)

    make = b"Jazz Camera\0"
    date = b"2026:12:01 13:14:15\0"
    exif_offset = 8 + 2 + 6 * 12 + 4
    text_offset = exif_offset + 2 + 3 * 12 + 4
    return b"".join([
        b"II" if order == "<" else b"MM",
        pack("HIH", 42, 8, 6),
        pack("HHII", 0x0100, 4, 1, 1024),
        pack("HHII", 0x0101, 4, 1, 768),
        pack("HHII", 0x010f, 2, len(make), text_offset),
        pack("HHI", 0x0110, 2, 4) + b"A22\0",
        pack("HHIHH", 0x0112, 3, 1, 6, 0),
        pack("HHII", 0x8769, 4, 1, exif_offset),
        pack("IH", 0, 3),
        pack("HHII", 0x9003, 2, len(date), text_offset + len(make)),
        pack("HHII", 0xa002, 4, 1, 640),
        pack("HHII", 0xa003, 4, 1, 480),
        pack("I", 0), make, date,
    ])


def camera_tiff(order, *, lat_ref=b"S", lon_ref=b"E", altitude_ref=1,
                zero_denominator=False, seconds=(25125, 1000)):
    def pack(fmt, *args):
        return struct.pack(order + fmt, *args)

    exif = [
        (0x829a, 5, 1, pack("II", 1, 125)),
        (0x829d, 5, 1, pack("II", 28, 10)),
        (0x8827, 3, 1, pack("H", 400)),
        (0x9204, 10, 1, pack("ii", -1, 3)),
        (0x920a, 5, 1, pack("II", 35, 1)),
    ]
    gps = [
        (0, 1, 4, bytes((2, 3, 0, 0))),
        (1, 2, 2, lat_ref + b"\0"),
        (2, 5, 3, pack("IIIIII", 12, 1, 30, 1, 30, 1)),
        (3, 2, 2, lon_ref + b"\0"),
        (4, 5, 3, pack("IIIIII", 80, 1, 15, 1, 45, 1)),
        (5, 1, 1, bytes((altitude_ref,))),
        (6, 5, 1, pack("II", 205, 0 if zero_denominator else 2)),
        (7, 5, 3, pack("IIIIII", 8, 1, 3, 1, *seconds)),
        (0x1d, 2, 11, b"2026:12:01\0"),
    ]
    exif_offset = 8 + 6 + 2 * 12
    gps_offset = exif_offset + 6 + 12 * len(exif)
    payload_offset = gps_offset + 6 + 12 * len(gps)
    payload = bytearray()

    def directory(entries):
        blob = bytearray(pack("H", len(entries)))
        for tag, kind, count, value in entries:
            blob.extend(pack("HHI", tag, kind, count))
            if len(value) <= 4:
                blob.extend(value.ljust(4, b"\0"))
            else:
                blob.extend(pack("I", payload_offset + len(payload)))
                payload.extend(value)
        return blob + pack("I", 0)

    header = (b"II" if order == "<" else b"MM") + pack("HI", 42, 8)
    root = directory([(0x8769, 4, 1, pack("I", exif_offset)), (0x8825, 4, 1, pack("I", gps_offset))])
    return header + root + directory(exif) + directory(gps) + payload


def jpeg_with_exif(data):
    payload = b"Exif\x00\x00" + data
    return JPEG[:2] + b"\xff\xe1" + struct.pack(">H", len(payload) + 2) + payload + JPEG[2:]


def png_chunk(kind, payload):
    crc = zlib.crc32(kind + payload)
    return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", crc)


def png_with_exif(data):
    return b"\x89PNG\r\n\x1a\n" + b"".join([
        png_chunk(b"IHDR", struct.pack(">IIBBBBB", 3, 2, 8, 6, 0, 0, 0)),
        png_chunk(b"eXIf", data),
        png_chunk(b"IDAT", zlib.compress(b"\0" * 26)),
        png_chunk(b"IEND", b""),
    ])


def jpeg_segment(marker, payload):
    return b"\xff" + bytes((marker,)) + struct.pack(">H", len(payload) + 2) + payload


def photoshop_iptc(payload):
    return (b"Photoshop 3.0\0" + b"8BIM\x04\x04\0\0"
            + struct.pack(">I", len(payload)) + payload + bytes(len(payload) % 2))


def iptc_dataset(record, dataset, value, *, extended=False):
    length = (b"\x80\x02" if extended else b"") + struct.pack(">H", len(value))
    return bytes((0x1C, record, dataset)) + length + value


def jpeg_with_xmp(packet):
    payload = b"http://ns.adobe.com/xap/1.0/\0" + packet
    return JPEG[:2] + b"\xff\xe1" + struct.pack(">H", len(payload) + 2) + payload + JPEG[2:]


def icc_profile():
    def multilingual(text):
        value = text.encode("utf-16-be")
        return b"mluc" + struct.pack(">III", 0, 1, 12) + b"enUS" + struct.pack(">II", len(value), 28) + value

    tags = [(b"desc", multilingual("Test Profile")),
            (b"cprt", multilingual("Synthetic Fixture"))]
    header = bytearray(128)
    header[4:8] = b"test"
    header[8:12] = b"\x04\x30\0\0"
    header[12:24] = b"mntrRGB XYZ "
    struct.pack_into(">6H", header, 24, 2026, 12, 1, 13, 14, 15)
    header[36:44] = b"acspAPPL"
    struct.pack_into(">4i", header, 64, 1, 63190, 65536, 54061)
    table = bytearray(struct.pack(">I", len(tags)))
    data_start = 128 + 4 + 12 * len(tags)
    payload = bytearray()
    for signature, data in tags:
        table.extend(signature + struct.pack(">II", data_start + len(payload), len(data)))
        payload.extend(data + bytes((-len(data)) % 4))
    length = len(header) + len(table) + len(payload)
    struct.pack_into(">I", header, 0, length)
    return header + table + payload


def tiff_metadata(tag, kind, packet):
    return b"II" + struct.pack("<HIHHHIII", 42, 8, 1, tag, kind, len(packet), 26, 0) + packet


def tiff_with_xmp(packet):
    return tiff_metadata(700, 1, packet)


def png_with_chunks(*chunks):
    return b"\x89PNG\r\n\x1a\n" + b"".join([
        png_chunk(b"IHDR", struct.pack(">IIBBBBB", 3, 2, 8, 6, 0, 0, 0)),
        *chunks,
        png_chunk(b"IDAT", zlib.compress(b"\0" * 26)),
        png_chunk(b"IEND", b""),
    ])


def gif_with_extensions():
    loop = b"\x21\xff\x0bNETSCAPE2.0\x03\x01\x00\x00\x00"
    comment = b"\x21\xfe\x03one\x03two\x00"
    control = b"\x21\xf9\x04\x00\x0c\x00\x00\x00"
    return b"GIF89a" + GIF[6:25] + loop + comment + control + GIF[25:]


def riff_chunk(kind, payload):
    return kind + struct.pack("<I", len(payload)) + payload + bytes(len(payload) % 2)


def riff(form, *chunks):
    payload = form + b"".join(chunks)
    return b"RIFF" + struct.pack("<I", len(payload)) + payload


def atom(code, payload, *, large=False):
    return (struct.pack(">I4sQ", 1, code, len(payload) + 16) if large
            else struct.pack(">I4s", len(payload) + 8, code)) + payload


def heif_file(tiff, xmp, *, bad_offset=False, inline=False):
    def infe(id, kind, description):
        return atom(b"infe", b"\x02\0\0\0" + struct.pack(">HH", id, 0) + kind + description)

    info = atom(b"iinf", bytes(4) + struct.pack(">H", 3) + (
        infe(1, b"hvc1", b"Primary\0") + infe(2, b"Exif", b"Exif\0")
        + infe(3, b"mime", b"XMP\0application/rdf+xml\0\0")))
    prefix = bytes(4) + tiff
    dimensions = atom(b"ispe", struct.pack(">III", 0, 64, 48))
    properties = atom(b"iprp", atom(b"ipco", dimensions)
                      + atom(b"ipma", struct.pack(">IIHBB", 0, 1, 1, 1, 0x81)))
    primary = atom(b"pitm", bytes(4) + struct.pack(">H", 1))
    handler = atom(b"hdlr", bytes(8) + b"pict" + bytes(13))
    brand = atom(b"ftyp", b"heic" + bytes(4) + b"mif1heic")

    def metadata(offset):
        exif_at = 0xffffffff if bad_offset else offset
        items = [(2, exif_at, len(prefix)), (3, offset + len(prefix), len(xmp))]
        locations = atom(b"iloc", b"\x01\0\0\0\x44\0" + struct.pack(">H", len(items))
                         + b"".join(struct.pack(">HHHHII", item, int(inline), 0, 1, start, size)
                                    for item, start, size in items))
        idat = atom(b"idat", prefix + xmp) if inline else b""
        return atom(b"meta", bytes(4) + handler + primary + info + locations + properties + idat)

    if inline:
        return brand + metadata(0)
    offset = len(brand) + len(metadata(0)) + 8
    return brand + metadata(offset) + atom(b"mdat", prefix + xmp)


def vorbis_comments(vendor, values):
    return (struct.pack("<I", len(vendor)) + vendor + struct.pack("<I", len(values))
            + b"".join(struct.pack("<I", len(value)) + value for value in values))


def flac_block(kind, payload):
    return bytes((kind,)) + len(payload).to_bytes(3, "big") + payload


def ogg_page(flags, serial, sequence, lace, payload):
    page = bytearray(struct.pack("<4sBBQIIIB", b"OggS", 0, flags, 0, serial, sequence,
                                 0, len(lace)) + bytes(lace) + payload)
    crc = 0
    for byte in page:
        crc ^= byte << 24
        for _ in range(8):
            crc = ((crc << 1) ^ (0x04c11db7 if crc & 0x80000000 else 0)) & 0xffffffff
    struct.pack_into("<I", page, 22, crc)
    return page


PDF_INFO = (b"<< /Title (A \\(Draft\\)) /Author <feff004a006f00e3006f> /Subject (Test) "
            b"/Keywords (one, two) /Creator (Fixture) /Producer (TestWriter) "
            b"/CreationDate (D:20261201131415-03'00') /ModDate (D:20261201010101Z) /Trapped /False >>")
PDF_PAGE = b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] >>"
PDF_PAGES = b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>"


def pdf_object(number, payload):
    return f"{number} 0 obj\n".encode() + payload + b"\nendobj\n"


def pdf_stream(dict_fields, payload):
    return (b"<< " + dict_fields + f" /Length {len(payload)} >>\nstream\n".encode()
            + payload + b"\nendstream")


def classic_pdf(info=PDF_INFO, xmp=XMP_PACKET):
    catalog = b"<< /Type /Catalog /Pages 2 0 R /Metadata 5 0 R >>"
    packet = pdf_stream(b"/Type /Metadata /Subtype /XML /Filter /FlateDecode", zlib.compress(xmp))
    data = bytearray(b"%PDF-1.7\n")
    offsets = []
    for number, content in enumerate([catalog, PDF_PAGES, PDF_PAGE, info, packet], 1):
        offsets.append(len(data))
        data.extend(pdf_object(number, content))
    start = len(data)
    data.extend(b"xref\n0 6\n0000000000 65535 f \n")
    for offset in offsets:
        data.extend(f"{offset:010d} 00000 n \n".encode())
    data.extend(f"trailer\n<< /Size 6 /Root 1 0 R /Info 4 0 R >>\nstartxref\n{start}\n%%EOF\n".encode())
    return bytes(data), start


def object_stream_pdf():
    catalog = b"<< /Type /Catalog /Pages 2 0 R /Metadata 6 0 R >>"
    nested = [catalog, PDF_PAGES, PDF_INFO]
    index = f"1 0 2 {len(nested[0]) + 1} 4 {len(nested[0]) + len(nested[1]) + 2} ".encode()
    combined = index + b" ".join(nested)
    data = bytearray(b"%PDF-1.7\n")
    page = len(data)
    data.extend(pdf_object(3, PDF_PAGE))
    objects = len(data)
    data.extend(pdf_object(5, pdf_stream(f"/Type /ObjStm /N 3 /First {len(index)} /Filter /FlateDecode".encode(),
                                         zlib.compress(combined))))
    xmp = len(data)
    data.extend(pdf_object(6, pdf_stream(b"/Type /Metadata /Subtype /XML", XMP_PACKET)))
    xref = len(data)
    rows = [(0, 0, 65535), (2, 5, 0), (2, 5, 1), (1, page, 0), (2, 5, 2),
            (1, objects, 0), (1, xmp, 0), (1, xref, 0)]
    previous = bytes(7)
    predicted = bytearray()
    for row in rows:
        current = struct.pack(">BIH", *row)
        predicted.append(2)
        predicted.extend((c - p) % 256 for c, p in zip(current, previous))
        previous = current
    values = (b"/Type /XRef /Size 8 /W [1 4 2] /Index [0 8] /Root 1 0 R /Info 4 0 R "
              b"/Filter /FlateDecode /DecodeParms << /Predictor 12 /Columns 7 >>")
    data.extend(pdf_object(7, pdf_stream(values, zlib.compress(predicted))))
    data.extend(f"startxref\n{xref}\n%%EOF\n".encode())
    return data


def raw_tiff(vendor, kind, order="<", *, with_subifd=False):
    def pack(fmt, *items):
        return struct.pack(order + fmt, *items)

    root = 16 if kind == "CR2" else 8
    data = bytearray((b"II" if order == "<" else b"MM") + pack("HI", 42, root))
    if root == 16:
        data.extend(b"CR\x02\0" + bytes(4))
    make = vendor.encode() + b"\0"
    entries = [(0x100, 4, 1, pack("I", 32)), (0x101, 4, 1, pack("I", 24)),
               (0x102, 3, 1, pack("H", 12)), (0x103, 3, 1, pack("H", 1)),
               (0x106, 3, 1, pack("H", 32803)), (0x10f, 2, len(make), make),
               (0x110, 2, 5, b"Demo\0")]
    if kind == "DNG":
        entries.extend([(0xc612, 1, 4, bytes((1, 4, 0, 0))), (0xc613, 1, 4, bytes((1, 1, 0, 0))),
                        (0xc614, 2, 10, b"Camera X1\0")])
    subifd = root + 6 + 12 * (len(entries) + int(with_subifd))
    child = (pack("H", 3) + pack("HHII", 0x100, 4, 1, 64) + pack("HHII", 0x101, 4, 1, 48)
             + pack("HHIHH", 0x102, 3, 1, 16, 0) + pack("I", 0))
    if with_subifd:
        entries.append((0x014a, 4, 1, pack("I", subifd)))
    payload_at = subifd + (len(child) if with_subifd else 0)
    payload = bytearray()
    data.extend(pack("H", len(entries)))
    for tag, form, count, value in sorted(entries):
        data.extend(pack("HHI", tag, form, count))
        if len(value) <= 4:
            data.extend(value.ljust(4, b"\0"))
        else:
            data.extend(pack("I", payload_at + len(payload)))
            payload.extend(value)
    data.extend(pack("I", 0))
    if with_subifd:
        data.extend(child)
    return data + payload


def run(command, *args):
    # ExifTool is launched repeatedly against crafted fixtures. On slower or
    # space-constrained CI hosts Perl startup plus filesystem pressure can exceed
    # five seconds even when the operation completes normally.
    return subprocess.run([command, *map(str, args)], capture_output=True, timeout=30)


class MetadataTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        result = run(ORACLE, "-ver")
        if result.returncode or result.stdout.strip() != b"12.76":
            raise AssertionError(f"Set EXIFTOOL to version 12.76, got {result.stdout!r}")

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def fixture(self, name, data):
        path = self.root / name
        path.write_bytes(data)
        return path

    def compare(self, path, *flags, fields=FIELDS):
        before = hashlib.sha256(path.read_bytes()).digest()
        args = ["-j", *flags, *fields, path]
        native = run(EXE, *args)
        reference = run(ORACLE, *args)
        self.assertEqual(native.returncode, 0, native.stderr)
        self.assertEqual(reference.returncode, 0, reference.stderr)
        self.assertEqual(native.stderr, b"")
        actual = json.loads(native.stdout, object_pairs_hook=unique_object)
        expected = json.loads(reference.stdout, object_pairs_hook=unique_object)
        self.assertEqual(actual, expected)
        self.assertEqual(hashlib.sha256(path.read_bytes()).digest(), before)
        return actual[0]

    def compare_output(self, *args):
        actual = run(EXE, *args)
        oracle = run(ORACLE, *args)
        self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                         (oracle.returncode, oracle.stdout, oracle.stderr))
        return actual

    def test_binary_exif_xmp_and_icc_packets(self):
        tiff = exif_tiff("<")
        profile = icc_profile()
        jpg = (JPEG[:2] + jpeg_segment(0xe1, b"Exif\0\0" + tiff)
               + jpeg_segment(0xe1, b"http://ns.adobe.com/xap/1.0/\0" + XMP_PACKET)
               + jpeg_segment(0xe2, b"ICC_PROFILE\0\x02\x02" + profile[123:])
               + jpeg_segment(0xe2, b"ICC_PROFILE\0\x01\x02" + profile[:123]) + JPEG[2:])
        png = png_with_chunks(
            png_chunk(b"eXIf", tiff),
            png_chunk(b"iTXt", b"XML:com.adobe.xmp\0\x01\0\0\0" + zlib.compress(XMP_PACKET)),
            png_chunk(b"iCCP", b"Test\0\0" + zlib.compress(profile)),
        )
        simple = (FIXTURES / "solid-lossless.webp").read_bytes()
        webp = riff(b"WEBP", riff_chunk(b"VP8X", b"\x2c\0\0\0\x02\0\0\x01\0\0"),
                    riff_chunk(b"ICCP", profile), simple[12:], riff_chunk(b"EXIF", tiff),
                    riff_chunk(b"XMP ", XMP_PACKET))
        for suffix, original in (("jpg", jpg), ("png", png), ("webp", webp)):
            with self.subTest(suffix=suffix):
                path = self.fixture(f"packets.{suffix}", original)
                selectors = ("-XMP:XMP", "-EXIF:EXIF", "-ICC_Profile:ICC_Profile")
                raw = self.compare_output("-b", *selectors, path)
                self.assertEqual(raw.stdout, XMP_PACKET + tiff + profile)
                for flags in ((), ("-b",)):
                    self.compare(path, "-G1", *flags, fields=selectors)
                self.assertEqual(path.read_bytes(), original)
        for suffix, name, packet in (("xmp", "XMP", XMP_PACKET), ("icc", "ICC_Profile", profile)):
            path = self.fixture(f"sidecar.{suffix}", packet)
            result = self.compare_output("-b", f"-{name}", path)
            self.assertEqual(result.stdout, packet)
            self.compare(path, "-G1", "-b", fields=[f"-{name}"])

    def test_binary_scalar_and_list_values_and_multiple_paths(self):
        jpg = self.fixture("binary.jpg", jpeg_with_exif(exif_tiff(">")))
        xmp = self.fixture("packet.xmp", XMP_PACKET)
        result = self.compare_output("-b", "-Orientation", "-Subject", "-FileType", jpg, xmp)
        self.assertEqual(result.stdout, b"6JPEGdesign\nsampleXMP")
        self.compare_output("-b", "-FileType", jpg, self.root / "absent.jpg")
        self.compare(jpg, "-b", fields=["-Orientation", "-FileTypeExtension"])
        self.assertEqual(self.compare_output("-b", "-ThumbnailImage", jpg).stdout, b"")

    def test_binary_heif_and_pdf_metadata(self):
        exif = exif_tiff(">")
        source = heif_file(exif, XMP_PACKET)
        path = self.fixture("metadata.heic", source)
        selectors = ("-EXIF", "-XMP")
        self.assertEqual(self.compare_output("-b", *selectors, path).stdout, exif + XMP_PACKET)
        self.compare(path, "-G1", "-b", fields=selectors)
        self.assertEqual(path.read_bytes(), source)

        source = classic_pdf()[0]
        path = self.fixture("metadata.pdf", source)
        self.assertEqual(self.compare_output("-b", "-XMP", path).stdout, XMP_PACKET)
        self.compare(path, "-G1", "-b", fields=["-XMP"])
        self.assertEqual(path.read_bytes(), source)

    def test_binary_thumbnail_from_ifd1(self):
        starts = 8 + 6 + 12
        thumbnail_start = starts + 6 + 3 * 12
        tiff = (b"II" + struct.pack("<HIH", 42, 8, 1)
                + struct.pack("<HHIHHI", 0x112, 3, 1, 1, 0, starts) + struct.pack("<H", 3)
                + struct.pack("<HHIHH", 0x103, 3, 1, 6, 0)
                + struct.pack("<HHII", 0x201, 4, 1, thumbnail_start)
                + struct.pack("<HHII", 0x202, 4, 1, len(JPEG)) + b"\0" * 4 + JPEG)
        path = self.fixture("thumbnail.jpg", jpeg_with_exif(tiff))
        self.assertEqual(self.compare_output("-b", "-ThumbnailImage", path).stdout, JPEG)
        self.compare(path, "-G1", "-b", fields=["-ThumbnailImage"])
        self.assertEqual(path.read_bytes(), jpeg_with_exif(tiff))

        invalid = jpeg_with_exif(tiff[:-len(JPEG)] + b"N" * len(JPEG))
        path = self.fixture("not-an-image.jpg", invalid)
        result = self.compare_output("-b", "-ThumbnailImage", path)
        self.assertEqual(result.stdout, b"")
        self.assertIn(b"ThumbnailImage is not a valid JPEG image", result.stderr)
        self.assertEqual(path.read_bytes(), invalid)

        tiff = tiff[:-len(JPEG) + 3]
        damaged = jpeg_with_exif(tiff)
        path = self.fixture("bad-thumbnail.jpg", damaged)
        result = run(EXE, "-b", "-ThumbnailImage", path)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, b"")
        self.assertEqual(path.read_bytes(), damaged)

    def test_strip_png_keeps_palette_transparency_and_animation(self):
        header = png_chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 3, 0, 0, 0))
        palette = png_chunk(b"PLTE", b"\x11\x22\x33")
        alpha = png_chunk(b"tRNS", b"\x7f")
        animation = png_chunk(b"acTL", struct.pack(">II", 1, 0))
        frame = png_chunk(b"fcTL", struct.pack(">IIIIIHHBB", 0, 1, 1, 0, 0, 1, 10, 0, 0))
        private = png_chunk(b"vpAg", b"private ancillary")
        image = png_chunk(b"IDAT", zlib.compress(b"\0\0"))
        end = png_chunk(b"IEND", b"")
        signature = b"\x89PNG\r\n\x1a\n"
        original = (signature + header + png_chunk(b"gAMA", struct.pack(">I", 45455)) +
                    animation + palette + alpha + png_chunk(b"tEXt", b"Comment\0Remove") +
                    private + frame + image + png_chunk(b"tEXt", b"Author\0Remove") + end + b"trailer")
        expected = signature + header + animation + palette + alpha + private + frame + image + end
        path = self.fixture("native.png", original)
        oracle = self.fixture("oracle.png", original)
        for _ in range(2):
            result = run(EXE, "-all=", path)
            expected_result = run(ORACLE, "-all=", oracle)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((result.returncode, result.stdout),
                             (expected_result.returncode, expected_result.stdout))
            self.assertEqual(result.stderr.replace(os.fsencode(path), b"TARGET"),
                             expected_result.stderr.replace(os.fsencode(oracle), b"TARGET"))
        self.assertEqual(path.read_bytes(), expected)
        self.assertEqual(oracle.read_bytes(), expected)
        self.assertEqual(path.with_name("native.png_original").read_bytes(), original)

    def test_png_group_deletion_and_exclusions(self):
        exif = png_chunk(b"eXIf", exif_tiff("<"))
        xmp = png_chunk(b"iTXt", b"XML:com.adobe.xmp\0\0\0\0\0" + XMP_PACKET)
        icc = png_chunk(b"iCCP", b"Test\0\0" + zlib.compress(icc_profile()))
        comment = png_chunk(b"tEXt", b"Comment\0Original")
        original = png_with_chunks(icc, exif, xmp, comment)
        for flags, expected in ((("-EXIF:all=", "-XMP:all="), png_with_chunks(icc, comment)),
                                (("-all=", "--ICC_Profile:all"), png_with_chunks(icc)),
                                (("-ICC_Profile=",), png_with_chunks(exif, xmp, comment))):
            with self.subTest(flags=flags):
                path = self.fixture("native.png", original)
                oracle = self.fixture("oracle.png", original)
                result = run(EXE, "-overwrite_original", *flags, path)
                reference = run(ORACLE, "-overwrite_original", *flags, oracle)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual((result.returncode, result.stdout), (reference.returncode, reference.stdout))
                self.assertEqual(result.stderr.replace(os.fsencode(path), b"TARGET"),
                                 reference.stderr.replace(os.fsencode(oracle), b"TARGET"))
                self.assertEqual(path.read_bytes(), expected)
                self.assertEqual(oracle.read_bytes(), expected)
                self.assertFalse(path.with_name("native.png_original").exists())

    def test_png_legacy_app1_profiles_follow_group_exclusions(self):
        def app1(profile):
            encoded = b"\nAPP1\n" + str(len(profile)).encode() + b"\n" + profile.hex().encode() + b"\n"
            return png_chunk(b"zTXt", b"Raw profile type APP1\0\0" + zlib.compress(encoded))

        exif = app1(b"Exif\0\0" + exif_tiff(">"))
        xmp = app1(b"http://ns.adobe.com/xap/1.0/\0" + XMP_PACKET)
        original = png_with_chunks(exif, xmp)
        for flags, expected in ((("-EXIF:all=",), original), (("-XMP:all=",), png_with_chunks(exif)),
                                (("-all=", "--EXIF:all"), png_with_chunks(exif)),
                                (("-all=", "--XMP:all"), original), (("-all=",), png_with_chunks())):
            with self.subTest(flags=flags):
                path = self.fixture("native.png", original)
                oracle = self.fixture("oracle.png", original)
                a = run(EXE, "-overwrite_original", *flags, path)
                b = run(ORACLE, "-overwrite_original", *flags, oracle)
                self.assertEqual(a.returncode, 0, a.stderr)
                self.assertEqual((a.returncode, a.stdout, a.stderr), (b.returncode, b.stdout, b.stderr))
                self.assertEqual(path.read_bytes(), expected)
                self.assertEqual(path.read_bytes(), oracle.read_bytes())

    def test_png_rewrite_moves_late_text_with_its_crc(self):
        comment = png_chunk(b"tEXt", b"Comment\0Original")
        private = png_chunk(b"vpAg", b"retain an unrelated chunk")
        late = png_chunk(b"tEXt", b"Author\0Test author")
        front = png_with_chunks(comment, private)
        original = front[:-12] + late + front[-12:]
        path = self.fixture("native.png", original)
        no_change = self.compare_output("-EXIF:all=", path)
        self.assertIn(b"1 image files unchanged", no_change.stdout)
        self.assertEqual(path.read_bytes(), original)
        oracle = self.fixture("oracle.png", original)
        a = run(EXE, "-overwrite_original", "-Comment=Updated", path)
        b = run(ORACLE, "-overwrite_original", "-Comment=Updated", oracle)
        self.assertEqual(a.returncode, 0, a.stderr)
        self.assertEqual((a.returncode, a.stdout), (b.returncode, b.stdout))
        self.assertEqual(a.stderr.replace(os.fsencode(path), b"TARGET"),
                         b.stderr.replace(os.fsencode(oracle), b"TARGET"))
        expected = png_with_chunks(png_chunk(b"tEXt", b"Comment\0Updated"), private, late)
        self.assertEqual(path.read_bytes(), expected)
        self.assertEqual(path.read_bytes(), oracle.read_bytes())

    def test_png_comment_write_and_reject_corrupt_chunks(self):
        private = png_chunk(b"vpAg", b"keep")
        original = png_with_chunks(private)
        path = self.fixture("native.png", original)
        oracle = self.fixture("oracle.png", original)
        timestamp = 1_700_000_009_123_456_789
        os.utime(path, ns=(timestamp, timestamp))
        for value in ("Simples", "São Paulo", "日本語", "", ""):
            args = ("-P", f"-Comment={value}")
            result = run(EXE, *args, path)
            reference = run(ORACLE, *args, oracle)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((result.returncode, result.stdout, result.stderr),
                             (reference.returncode, reference.stdout, reference.stderr))
            if value:
                values = self.compare(path, "-G1", fields=["-PNG:Comment"])
                self.assertEqual(values["PNG:Comment"], value)
            self.assertEqual(path.read_bytes(), oracle.read_bytes())
            self.assertEqual(path.stat().st_mtime_ns, timestamp)
        self.assertEqual(path.read_bytes(), original)
        self.assertEqual(path.with_name("native.png_original").read_bytes(), original)

        broken_crc = bytearray(original)
        broken_crc[33 + len(private) - 1] ^= 1
        for broken in (bytes(broken_crc), original[:-5], png_with_chunks(png_chunk(b"ABCD", b""))):
            path = self.fixture("bad.png", broken)
            result = run(EXE, "-all=", path)
            self.assertEqual(result.returncode, 1)
            self.assertEqual(path.read_bytes(), broken)
            self.assertFalse(path.with_name("bad.png_original").exists())

    def test_copy_metadata_between_png_and_jpeg_in_one_batch(self):
        exif = exif_tiff(">")
        profile = icc_profile()
        jpeg_source = (JPEG[:2] + jpeg_segment(0xe1, b"Exif\0\0" + exif)
                       + jpeg_segment(0xe2, b"ICC_PROFILE\0\x02\x02" + profile[92:])
                       + jpeg_segment(0xe2, b"ICC_PROFILE\0\x01\x02" + profile[:92])
                       + jpeg_segment(0xe1, b"http://ns.adobe.com/xap/1.0/\0" + XMP_PACKET) + JPEG[2:])
        png_source = png_with_chunks(
            png_chunk(b"iCCP", b"Original name\0\0" + zlib.compress(profile)),
            png_chunk(b"iTXt", b"XML:com.adobe.xmp\0\1\0\0\0" + zlib.compress(XMP_PACKET)),
            png_chunk(b"eXIf", exif),
        )

        def retained_png(raw):
            offset = 8
            kept = []
            while offset < len(raw):
                size, kind = struct.unpack_from(">I4s", raw, offset)
                end = offset + 12 + size
                if kind not in (b"eXIf", b"iTXt", b"iCCP"):
                    kept.append(raw[offset:end])
                offset = end
            return raw[:8] + b"".join(kept)

        prior_png = (b"\x89PNG\r\n\x1a\n"
                     + png_chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 3, 0, 0, 0))
                     + png_chunk(b"sRGB", b"\0") + png_chunk(b"vpAg", b"keep")
                     + png_chunk(b"PLTE", b"\x11\x22\x33") + png_chunk(b"tRNS", b"\x80")
                     + png_chunk(b"IDAT", zlib.compress(b"\0\0")) + png_chunk(b"IEND", b""))
        for extension, source in (("jpg", jpeg_source), ("png", png_source)):
            with self.subTest(source=extension):
                before = self.fixture(f"source.{extension}", source)
                targets = [self.fixture("native.jpg", JPEG), self.fixture("native.png", prior_png)]
                references = [self.fixture("oracle.jpg", JPEG), self.fixture("oracle.png", prior_png)]
                args = ("-TagsFromFile", before, "-EXIF", "-XMP", "-ICC_Profile")
                native = run(EXE, *args, *targets)
                oracle = run(ORACLE, *args, *references)
                self.assertEqual((native.returncode, native.stdout, native.stderr),
                                 (oracle.returncode, oracle.stdout, oracle.stderr))
                self.assertEqual(native.returncode, 0, native.stderr)
                for path, reference in zip(targets, references):
                    selectors = ("-G1", "-j", "-n", "-Orientation", "-Make", "-Title",
                                 "-ProfileDescription", "-ProfileName")
                    a = json.loads(run(ORACLE, *selectors, path).stdout)[0]
                    b = json.loads(run(ORACLE, *selectors, reference).stdout)[0]
                    del a["SourceFile"], b["SourceFile"]
                    self.assertEqual(a, b)
                    self.assertEqual(run(EXE, "-b", "-EXIF", path).stdout, exif)
                    self.assertEqual(run(EXE, "-b", "-ICC_Profile", path).stdout, profile)
                self.assertEqual(retained_png(targets[1].read_bytes()), prior_png)
                self.assertLess(targets[1].read_bytes().index(b"iCCP"), targets[1].read_bytes().index(b"PLTE"))
                self.assertTrue(targets[0].read_bytes().endswith(JPEG[4 + int.from_bytes(JPEG[4:6], "big"):]))
                self.assertEqual(targets[0].with_name("native.jpg_original").read_bytes(), JPEG)
                self.assertEqual(targets[1].with_name("native.png_original").read_bytes(), prior_png)
                self.assertEqual(before.read_bytes(), source)

    def test_copy_standalone_icc_to_image_containers(self):
        profile = icc_profile()
        source = self.fixture("source.icc", profile)
        simple = (FIXTURES / "solid-lossless.webp").read_bytes()
        extended = riff(b"WEBP", riff_chunk(b"VP8X", bytes([0, 0, 0, 0, 2, 0, 0, 1, 0, 0])),
                        simple[12:])
        formats = (("jpg", JPEG), ("png", png_with_chunks()), ("webp", extended))
        actual = [self.fixture(f"native.{ext}", data) for ext, data in formats]
        expected = [self.fixture(f"oracle.{ext}", data) for ext, data in formats]
        args = ("-TagsFromFile", source, "-ICC_Profile")
        result = run(EXE, *args, *actual)
        reference = run(ORACLE, *args, *expected)
        self.assertEqual((result.returncode, result.stdout, result.stderr),
                         (reference.returncode, reference.stdout, reference.stderr))
        for path, oracle_path, (_, initial) in zip(actual, expected, formats):
            self.assertEqual(run(EXE, "-b", "-ICC_Profile", path).stdout, profile)
            self.assertEqual(run(ORACLE, "-b", "-ICC_Profile", oracle_path).stdout, profile)
            self.assertEqual(path.with_name(path.name + "_original").read_bytes(), initial)
        self.assertEqual(source.read_bytes(), profile)

        broken = bytearray(profile)
        struct.pack_into(">I", broken, 128, 0xffffffff)
        source.write_bytes(broken)
        before = actual[0].read_bytes()
        result = run(EXE, "-overwrite_original", *args, actual[0])
        self.assertEqual(result.returncode, 0)
        self.assertIn(b"No writable tags set", result.stderr)
        self.assertEqual(actual[0].read_bytes(), before)
        self.assertEqual(source.read_bytes(), broken)

    def test_png_copy_keeps_existing_tags_and_skips_invalid_xmp(self):
        body = exif_tiff("<")
        xmp = png_chunk(b"iTXt", b"XML:com.adobe.xmp\0\0\0\0\0" + XMP_PACKET)
        original = png_with_chunks(png_chunk(b"eXIf", body), xmp)
        bad_source = self.fixture("bad.png", original[:-1] + bytes([original[-1] ^ 1]))
        destination = self.fixture("target.png", original)
        result = run(EXE, "-TagsFromFile", bad_source, "-EXIF", "-XMP", destination)
        self.assertEqual(result.returncode, 0)
        self.assertIn(b"No writable tags set", result.stderr)
        self.assertEqual(destination.read_bytes(), original)
        oversized = png_chunk(b"iTXt", b"XML:com.adobe.xmp\0\0\0\0\0" + XMP_PACKET + b" " * 66000)
        oversized_data = png_with_chunks(png_chunk(b"eXIf", body), oversized)
        source = self.fixture("large.png", oversized_data)
        initial_jpeg = jpeg_with_xmp(XMP_PACKET)
        path = self.fixture("target.jpg", initial_jpeg)
        oracle_path = self.fixture("oracle.jpg", initial_jpeg)
        result = run(EXE, "-TagsFromFile", source, "-EXIF", "-XMP", path)
        reference = run(ORACLE, "-TagsFromFile", source, "-EXIF", "-XMP", oracle_path)
        self.assertEqual((result.returncode, result.stdout, result.stderr),
                         (reference.returncode, reference.stdout, reference.stderr))
        self.assertIn(b"Invalid XMP data", result.stderr)
        self.assertEqual(run(EXE, "-b", "-EXIF", path).stdout, body)
        self.assertEqual(run(EXE, "-b", "-XMP", path).stdout, XMP_PACKET)
        self.assertEqual(run(ORACLE, "-s3", "-Make", path).stdout,
                         run(ORACLE, "-s3", "-Make", oracle_path).stdout)
        self.assertEqual(path.with_name("target.jpg_original").read_bytes(), initial_jpeg)
        self.assertEqual(source.read_bytes(), oversized_data)

        path = self.fixture("unchanged.png", original)
        result = run(EXE, "-TagsFromFile", source, "-XMP", path)
        reference = run(ORACLE, "-TagsFromFile", source, "-XMP", path)
        self.assertEqual((result.returncode, result.stdout, result.stderr),
                         (reference.returncode, reference.stdout, reference.stderr))
        self.assertEqual(path.read_bytes(), original)

    def test_copy_png_comment_keeps_destination_exif_when_source_has_none(self):
        comment = "São Paulo"
        source = self.fixture("source.png", png_with_chunks(
            png_chunk(b"iTXt", b"Comment\0\0\0\0\0" + comment.encode())))
        common = exif_tiff("<")
        png = png_with_chunks(png_chunk(b"eXIf", common))
        jpg = jpeg_with_exif(common)
        args = ("-overwrite_original", "-TagsFromFile", source, "-EXIF", "-Comment")
        for suffix, data in (("png", png), ("jpg", jpg)):
            with self.subTest(suffix=suffix):
                path = self.fixture(f"native.{suffix}", data)
                reference = self.fixture(f"oracle.{suffix}", data)
                a = run(EXE, *args, path)
                b = run(ORACLE, *args, reference)
                self.assertEqual((a.returncode, a.stdout, a.stderr), (b.returncode, b.stdout, b.stderr))
                self.assertEqual(a.returncode, 0)
                fields = self.compare(path, fields=["-Comment", "-Orientation"])
                self.assertEqual(fields["Comment"], comment)
                self.assertEqual(fields["Orientation"], "Rotate 90 CW")
                self.assertEqual(run(EXE, "-b", "-EXIF", path).stdout, common)
                self.assertFalse(path.with_name(f"native.{suffix}_original").exists())

    def test_core_tags_in_both_byte_orders(self):
        for order in ("<", ">"):
            for jpeg in (False, True):
                with self.subTest(order=order, jpeg=jpeg):
                    data = exif_tiff(order)
                    path = self.fixture("photo.jpg" if jpeg else "photo.tiff",
                                        jpeg_with_exif(data) if jpeg else data)
                    values = self.compare(path, "-G1", "-n")
                    self.assertEqual(values["IFD0:Orientation"], 6)
                    self.assertEqual(values["IFD0:Make"], "Jazz Camera")
                    self.assertEqual(values["IFD0:Model"], "A22")
                    self.assertEqual(values["ExifIFD:DateTimeOriginal"], "2026:12:01 13:14:15")
                    self.assertEqual(values["ExifIFD:ExifImageWidth"], 640)
                    self.assertEqual(values["IFD0:ImageWidth"], 1024)
                    if jpeg:
                        ungrouped = self.compare(path, "-n")
                        self.assertEqual(ungrouped["ImageWidth"], 3)
                        self.assertEqual(values["File:ImageWidth"], 3)
                        self.assertEqual(values["File:ImageHeight"], 2)
                    display = self.compare(path, "-G1")
                    self.assertEqual(display["IFD0:Orientation"], "Rotate 90 CW")

    def test_tiff_text_padding_is_trimmed_for_camera_strings(self):
        fields = [
            (0x010e, b"  Description \t\0"),
            (0x010f, b"  Manufacturer \t\r\n\0"),
            (0x0110, b" Model\x0b\0"),
            (0x0131, b"  Software   \0"),
            (0x013b, b"Artist\t \0"),
        ]
        table = bytearray(b"II" + struct.pack("<HIH", 42, 8, len(fields)))
        strings = bytearray()
        start = 8 + 6 + 12 * len(fields)
        for tag, value in fields:
            table.extend(struct.pack("<HHII", tag, 2, len(value), start + len(strings)))
            strings.extend(value)
        tiff = bytes(table + b"\0" * 4 + strings)
        for name, original in (("padded.tif", tiff), ("padded.jpg", jpeg_with_exif(tiff))):
            with self.subTest(name=name):
                path = self.fixture(name, original)
                tags = self.compare(path, "-n", fields=[
                    "-Make", "-Model", "-Software", "-Artist", "-ImageDescription",
                ])
                self.assertEqual(tags["Make"], "  Manufacturer")
                self.assertEqual(tags["ImageDescription"], "  Description \t")
                self.assertEqual(path.read_bytes(), original)

    def test_exposure_and_gps_in_each_exif_container(self):
        cases = [
            ("tiff", "<", b"S", b"E", 1, lambda data: data),
            ("jpg", ">", b"N", b"W", 0, jpeg_with_exif),
            ("png", "<", b"S", b"W", 1, png_with_exif),
        ]
        for suffix, order, lat, lon, alt_ref, wrap in cases:
            with self.subTest(container=suffix):
                data = camera_tiff(order, lat_ref=lat, lon_ref=lon, altitude_ref=alt_ref)
                path = self.fixture(f"gps.{suffix}", wrap(data))
                fields = CAMERA_FIELDS + GPS_FIELDS
                numeric = self.compare(path, "-G1", "-n", fields=fields)
                self.assertEqual(numeric["ExifIFD:ExposureTime"], 0.008)
                self.assertEqual(numeric["ExifIFD:ISO"], 400)
                self.assertEqual(numeric["ExifIFD:ExposureCompensation"], -0.3333333333)
                self.assertEqual(numeric["GPS:GPSLatitude"], 12.5083333333333)
                self.assertEqual(numeric["Composite:GPSLatitude"],
                                 -12.5083333333333 if lat == b"S" else 12.5083333333333)
                self.assertEqual(numeric["Composite:GPSLongitude"],
                                 -80.2625 if lon == b"W" else 80.2625)
                self.assertEqual(numeric["Composite:GPSAltitude"], -102.5 if alt_ref else 102.5)
                display = self.compare(path, "-G1", fields=fields)
                self.assertEqual(display["ExifIFD:ExposureTime"], "1/125")
                self.assertEqual(display["ExifIFD:FNumber"], 2.8)
                self.assertEqual(display["ExifIFD:FocalLength"], "35.0 mm")
                self.assertEqual(display["ExifIFD:ExposureCompensation"], "-1/3")

        path = self.fixture("west.tiff", camera_tiff(">", lat_ref=b"S", lon_ref=b"W"))
        ungrouped = self.compare(path, "-n", fields=GPS_FIELDS)
        self.assertEqual(ungrouped["GPSLatitude"], -12.5083333333333)
        self.assertEqual(ungrouped["GPSLongitude"], -80.2625)

    def test_fractional_gps_time_and_group_qualified_selectors(self):
        data = camera_tiff("<", seconds=(251234567, 10000000))
        path = self.fixture("gps.jpg", jpeg_with_exif(data))
        fields = ["-GPSTimeStamp", "-GPSDateTime", "-GPS:GPSLatitude", "-ExifIFD:ISO"]
        display = self.compare(path, "-G1", fields=fields)
        self.assertEqual(display["GPS:GPSTimeStamp"], "08:03:25.123457")
        self.assertEqual(display["Composite:GPSDateTime"], "2026:12:01 08:03:25.1234567Z")
        self.assertNotIn("Composite:GPSLatitude", display)
        numeric = self.compare(path, "-n", fields=["-GPS:GPSLatitude", "-GPS:GPSTimeStamp"])
        self.assertEqual(numeric["GPSLatitude"], 12.5083333333333)
        self.assertEqual(numeric["GPSTimeStamp"], "08:03:25.1234567")
        stored = self.compare(path, "-n", "-e", fields=GPS_FIELDS)
        self.assertEqual(stored["GPSLatitude"], 12.5083333333333)
        self.assertNotIn("GPSPosition", stored)
        self.assertNotIn("GPSDateTime", stored)

        path = self.fixture("dimensions.jpg", jpeg_with_exif(exif_tiff("<")))
        values = self.compare(path, "-n", fields=["-IFD0:ImageWidth"])
        self.assertEqual(values["ImageWidth"], 1024)

    def test_gps_zero_denominator_and_out_of_bounds_offset(self):
        path = self.fixture("infinite.tiff", camera_tiff("<", zero_denominator=True))
        values = self.compare(path, "-G1", "-n", fields=GPS_FIELDS)
        self.assertEqual(values["GPS:GPSAltitude"], "inf")
        self.assertNotIn("Composite:GPSAltitude", values)

        data = bytearray(camera_tiff("<"))
        gps_offset = struct.unpack_from("<I", data, 30)[0]
        struct.pack_into("<I", data, gps_offset + 2 + 12 * 2 + 8, 0xffffffff)
        path = self.fixture("out-of-bounds.tiff", data)
        result = run(EXE, "-j", path)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(result.stdout, b"")
        self.assertEqual(path.read_bytes(), data)

    def test_json_text_and_paths_preserve_utf8(self):
        original = exif_tiff("<")
        for sample, expected in [(b"Cam\xc3\xa9 Test", "Camé Test"), (b"Cam\xe9 Test", "Cam? Test")]:
            with self.subTest(sample=sample):
                data = original.replace(b"Jazz Camera\0", sample.ljust(12, b"\0"))
                path = self.fixture("câmera.tiff", data)
                self.assertEqual(self.compare(path, fields=["-Make"])["Make"], expected)

        path = self.fixture(os.fsdecode(b"bad-\xff.tiff"), original)
        values = self.compare(path, fields=["-Orientation"])
        self.assertTrue(values["SourceFile"].endswith("bad-?.tiff"))

    def test_jpeg_without_exif(self):
        values = self.compare(self.fixture("plain.jpg", JPEG), "-G1", "-n")
        self.assertEqual(values["File:ImageWidth"], 3)
        self.assertNotIn("IFD0:Orientation", values)

    def test_png_exif_and_gif_header(self):
        fields = FIELDS + ["-FileType", "-MIMEType", "-BitDepth", "-ColorType"]
        png = self.fixture("with-exif.png", png_with_exif(exif_tiff(">")))
        gif = self.fixture("plain.gif", GIF)

        values = self.compare(png, "-G1", "-n", fields=fields)
        self.assertEqual(values["PNG:ImageWidth"], 3)
        self.assertEqual(values["PNG:ColorType"], 6)
        self.assertEqual(values["IFD0:Orientation"], 6)
        display = self.compare(png, "-G1", fields=fields)
        self.assertEqual(display["PNG:ColorType"], "RGB with Alpha")
        values = self.compare(gif, "-G1", "-n", fields=fields)
        self.assertEqual(values["GIF:ImageHeight"], 2)
        self.assertEqual(values["File:FileType"], "GIF")

    def test_pdf_classic_and_compressed_objects(self):
        standard, _ = classic_pdf()
        for name, data in [("plain.pdf", standard), ("object-stream.pdf", object_stream_pdf())]:
            with self.subTest(name=name):
                path = self.fixture(name, data)
                fields = ["-PDF:all", "-XMP:Title", "-FileType", "-MIMEType"]
                values = self.compare(path, "-G1", fields=fields)
                self.assertEqual(values["PDF:Title"], "A (Draft)")
                self.assertEqual(values["PDF:Author"], "João")
                self.assertEqual(values["PDF:Keywords"], ["one", "two"])
                self.assertEqual(values["PDF:CreateDate"], "2026:12:01 13:14:15-03:00")
                self.assertEqual(values["PDF:PageCount"], 1)
                self.assertEqual(values["XMP-dc:Title"], "Sample title")
                self.assertFalse(self.compare(path, "-G1", "-n", fields=fields)["PDF:Linearized"])

    def test_write_pdf_info_in_classic_and_compressed_documents(self):
        fields = ["-PDF:Title", "-PDF:Author", "-PDF:Subject", "-PDF:PageCount", "-XMP:Title"]
        values = "São Paulo"
        for kind, original in [("classic", classic_pdf()[0]), ("compressed", bytes(object_stream_pdf()))]:
            with self.subTest(kind=kind):
                path = self.fixture(kind + ".pdf", original)
                oracle = self.fixture(kind + "-oracle.pdf", original)
                backup = path.with_name(path.name + "_original")
                for value in (values, ""):
                    assignment = f"-PDF:Title={value}"
                    native = run(EXE, assignment, path)
                    reference = run(ORACLE, assignment, oracle)
                    self.assertEqual(native.returncode, 0, native.stderr)
                    self.assertEqual(reference.returncode, 0, reference.stderr)
                    self.assertTrue(path.read_bytes().startswith(original))
                    self.assertEqual(backup.read_bytes(), original)
                    candidate = run(EXE, "-j", "-G1", *fields, path)
                    expected = run(ORACLE, "-j", "-G1", *fields, oracle)
                    self.assertEqual(candidate.returncode, 0, candidate.stderr)
                    self.assertEqual(expected.returncode, 0, expected.stderr)
                    actual = json.loads(candidate.stdout)[0]
                    upstream = json.loads(expected.stdout)[0]
                    del actual["SourceFile"], upstream["SourceFile"]
                    self.assertEqual(actual, upstream)
                    self.assertEqual(actual.get("PDF:Title"), value or None)
                    self.assertEqual(actual["XMP-dc:Title"], "Sample title")

    def test_write_pdf_info_without_old_dictionary_and_reject_encryption(self):
        original, _ = classic_pdf()
        absent = original.replace(b" /Info 4 0 R", b"", 1)
        path = self.fixture("no-info.pdf", absent)
        result = run(EXE, "-PDF:Author=Ana", "-overwrite_original", path)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.compare(path, "-G1", fields=["-PDF:Author"])["PDF:Author"], "Ana")
        self.assertFalse(path.with_name(path.name + "_original").exists())

        fake_encrypted = original.replace(b" /Info 4 0 R", b" /Info 4 0 R /Encrypt 9 0 R", 1)
        path = self.fixture("encrypted.pdf", fake_encrypted)
        result = run(EXE, "-PDF:Title=Should not apply", path)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(path.read_bytes(), fake_encrypted)
        self.assertFalse(path.with_name(path.name + "_original").exists())

    def test_pdf_incremental_updates_and_out_of_range_xref(self):
        base, previous = classic_pdf()
        updated = base + pdf_object(4, b"<< /Title (Replacement) >>")
        offset = len(updated)
        updated += (f"xref\n4 1\n{len(base):010d} 00000 n \ntrailer\n"
                    f"<< /Size 6 /Prev {previous} /Info 4 0 R >>\nstartxref\n{offset}\n%%EOF\n").encode()
        path = self.fixture("incremental.pdf", updated)
        values = self.compare(path, "-G1", fields=["-PDF:Title", "-PageCount"])
        self.assertEqual(values["PDF:Title"], "Replacement")
        self.assertEqual(values["PDF:PageCount"], 1)
        broken = updated.replace(f"startxref\n{offset}".encode(), b"startxref\n99999999")
        path = self.fixture("bad-xref.pdf", broken)
        result = run(EXE, "-j", path)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(result.stdout, b"")
        self.assertEqual(path.read_bytes(), broken)

    def test_tiff_based_raw_types_and_subifds(self):
        cameras = [("DNG", "Tinker"), ("CR2", "Canon"), ("NEF", "NIKON CORPORATION"),
                   ("NRW", "NIKON"), ("ARW", "SONY")]
        for kind, vendor in cameras:
            with self.subTest(kind=kind):
                path = self.fixture(f"sample.{kind.lower()}", raw_tiff(vendor, kind))
                fields = ["-FileType", "-FileTypeExtension", "-MIMEType", "-Make", "-Model",
                          "-ImageWidth", "-BitsPerSample", "-Compression", "-PhotometricInterpretation",
                          "-DNGVersion", "-DNGBackwardVersion", "-UniqueCameraModel"]
                values = self.compare(path, "-G1", "-n", fields=fields)
                self.assertEqual(values["File:FileType"], kind)
                self.assertEqual(values["IFD0:BitsPerSample"], 12)
                if kind == "DNG":
                    values = self.compare(path, "-G1", fields=fields)
                    self.assertEqual(values["IFD0:DNGVersion"], "1.4.0.0")

        source = raw_tiff("Synthetic", "DNG", ">", with_subifd=True)
        path = self.fixture("preview-and-raw.dng", source)
        fields = ["-SubIFD:ImageWidth", "-SubIFD:ImageHeight", "-SubIFD:BitsPerSample", "-DNGVersion"]
        values = self.compare(path, "-G1", "-n", fields=fields)
        self.assertEqual(values["SubIFD:ImageWidth"], 64)
        self.assertEqual(values["SubIFD:BitsPerSample"], 16)
        self.assertEqual(values["IFD0:DNGVersion"], "1 4 0 0")
        result = run(EXE, "-Orientation#=3", path)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(path.read_bytes(), source)
        self.assertFalse(path.with_name(path.name + "_original").exists())

        identifier = struct.pack(">HHII", 0x014a, 4, 1, 8 + 6 + 12 * 11)
        self.assertIn(identifier, source)
        damaged = source.replace(identifier, struct.pack(">HHII", 0x014a, 4, 1, 8), 1)
        path = self.fixture("recursive.dng", damaged)
        result = run(EXE, "-j", path)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(result.stdout, b"")
        self.assertEqual(path.read_bytes(), damaged)

    def test_mp4_mov_and_avif_metadata(self):
        tags = ["-MajorBrand", "-MinorVersion", "-CompatibleBrands", "-CreateDate",
                "-ModifyDate", "-TimeScale", "-Duration", "-TrackID", "-TrackDuration",
                "-ImageWidth", "-ImageHeight", "-MediaTimeScale", "-MediaDuration", "-CompressorID",
                "-AudioFormat", "-Title", "-Artist", "-FileType", "-FileTypeExtension", "-MIMEType"]
        for name in ("media-32x24.mp4", "media-32x24.mov", "solid-32x24.avif"):
            with self.subTest(name=name):
                path = self.fixture(name, (FIXTURES / name).read_bytes())
                fields = tags if name.endswith(".mov") else tags + ["-HandlerType", "-HandlerDescription"]
                numeric = self.compare(path, "-G1", "-n", fields=fields)
                human = self.compare(path, "-G1", fields=fields)
                if name.endswith(".avif"):
                    self.assertEqual(numeric["File:ImageWidth"], 32)
                    self.assertEqual(numeric["File:ImageHeight"], 24)
                else:
                    self.assertEqual(numeric["Track1:ImageWidth"], 32)
                    self.assertEqual(numeric["Track2:AudioFormat"], "mp4a")
                    self.assertEqual(numeric["QuickTime:CreateDate"], "2026:12:01 16:14:15")
                    self.assertEqual(human["QuickTime:Duration"], "1.00 s")
                    group = "ItemList" if name.endswith(".mp4") else "UserData"
                    self.assertEqual(human[f"{group}:Title"], "Sample")

    def test_m4a_metadata(self):
        path = self.fixture("audio-aac.m4a", (FIXTURES / "audio-aac.m4a").read_bytes())
        fields = ["-FileType", "-MIMEType", "-MajorBrand", "-Title", "-AudioFormat", "-MediaTimeScale"]
        values = self.compare(path, "-G1", fields=fields)
        self.assertEqual(values["File:FileType"], "M4A")
        self.assertEqual(values["Track1:AudioFormat"], "mp4a")
        self.assertEqual(values["ItemList:Title"], "Sample")

    def test_list_separator_across_metadata_formats(self):
        iptc = b"".join(iptc_dataset(2, 25, value) for value in (b"one", b"two"))
        jpeg = jpeg_with_xmp(XMP_PACKET)
        jpeg = jpeg[:2] + jpeg_segment(0xed, photoshop_iptc(iptc)) + jpeg[2:]
        audio = (FIXTURES / "audio-silent.flac").read_bytes()
        stream_end = 8 + int.from_bytes(audio[5:8], "big")
        comments = vorbis_comments(b"Fixture", [b"ARTIST=Ana", b"ARTIST=Beto"])
        flac = audio[:stream_end] + flac_block(0x84, comments)
        cases = (
            ("lists.jpg", jpeg, ("-Creator", "-Subject", "-IPTC:Keywords")),
            ("lists.pdf", classic_pdf()[0], ("-PDF:Keywords",)),
            ("lists.mp4", (FIXTURES / "media-32x24.mp4").read_bytes(), ("-CompatibleBrands",)),
            ("lists.flac", flac, ("-Vorbis:Artist",)),
        )
        for name, data, tags in cases:
            with self.subTest(file=name):
                path = self.fixture(name, data)
                self.compare_output("-s", "-separator", " / ", *tags, path)
                self.compare_output("-b", "-sep", r"\t", "-sep", r"\r\n", *tags, path)
                native = run(EXE, "-j", "-G1", "-sep", "", *tags, path)
                oracle = run(ORACLE, "-j", "-G1", "-sep", "", *tags, path)
                self.assertEqual((native.returncode, native.stderr), (oracle.returncode, oracle.stderr))
                self.assertEqual(json.loads(native.stdout), json.loads(oracle.stdout))
                self.assertEqual(path.read_bytes(), data)

        path = self.fixture("xmp.jpg", jpeg)
        self.compare_output("-s3", "-sep", "-Comment=", "-Creator", path)
        self.compare_output("-s3", "-sep", r"\n", "-Creator", path)
        self.compare_output("-b", "-sep", "", "-sep", "|", "-Creator", path)
        self.compare_output("-sep")
        numeric = XMP_PACKET.replace(b">Ana<", b">1<").replace(b">Beto<", b">2<")
        path = self.fixture("numeric.jpg", jpeg_with_xmp(numeric))
        self.compare_output("-j", "-Creator", path)
        self.compare_output("-j", "-sep", ".", "-Creator", path)

    def test_flac_stream_comments_and_cover_art(self):
        audio = (FIXTURES / "audio-silent.flac").read_bytes()
        path = self.fixture("silence.flac", audio)
        fields = ["-FLAC:all", "-Vorbis:all", "-Duration", "-FileType", "-MIMEType"]
        human = self.compare(path, "-G1", fields=fields)
        self.assertEqual(human["Vorbis:Artist"], "João")
        self.assertEqual(human["Composite:Duration"], "0.25 s")
        raw = self.compare(path, "-G1", "-n", fields=fields)
        self.assertEqual(raw["FLAC:SampleRate"], 8000)
        self.assertEqual(raw["FLAC:TotalSamples"], 2000)

        stream_len = int.from_bytes(audio[5:8], "big")
        stream = audio[:8 + stream_len]
        comments = vorbis_comments(b"Fixture", [b"ARTIST=Ana", b"ARTIST=Beto", b"TRACKNUMBER=02"])
        mime, label = b"image/jpeg", b"Cover"
        picture = (struct.pack(">II", 3, len(mime)) + mime + struct.pack(">I", len(label)) + label
                   + struct.pack(">IIIII", 3, 2, 8, 0, len(JPEG)) + JPEG)
        media = stream + flac_block(4, comments) + flac_block(0x86, picture)
        path = self.fixture("cover.flac", media)
        fields = ["-Vorbis:all", "-PictureType", "-PictureMIMEType", "-PictureDescription",
                  "-PictureWidth", "-PictureHeight", "-PictureBitsPerPixel", "-PictureIndexedColors",
                  "-PictureLength"]
        values = self.compare(path, "-G1", fields=fields)
        self.assertEqual(values["Vorbis:Artist"], ["Ana", "Beto"])
        self.assertEqual(values["Vorbis:TrackNumber"], "02")
        self.assertEqual(values["FLAC:PictureType"], "Front Cover")
        self.assertEqual(values["FLAC:PictureLength"], len(JPEG))
        self.assertEqual(self.compare_output("-b", "-FLAC:Picture", path).stdout, JPEG)
        self.compare(path, "-G1", "-b", fields=["-FLAC:Picture"])
        self.assertEqual(path.read_bytes(), media)

        url = b"https://example.org/test-cover.jpg"
        linked = (struct.pack(">II", 3, 3) + b"-->" + struct.pack(">I", 0)
                  + struct.pack(">IIIII", 0, 0, 0, 0, len(url)) + url)
        original = stream + flac_block(0x86, linked)
        path = self.fixture("link.flac", original)
        self.assertEqual(self.compare_output("-b", "-FLAC:Picture", path).stdout, url)
        values = self.compare(path, "-G1", "-b", fields=["-FLAC:Picture"])
        self.assertEqual(values["FLAC:Picture"], url.decode())
        self.assertEqual(path.read_bytes(), original)

        broken = stream + flac_block(0x84, struct.pack("<II", 0xffffffff, 0))
        path = self.fixture("bad.flac", broken)
        result = run(EXE, "-j", path)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, b"")
        self.assertEqual(path.read_bytes(), broken)

    def test_mp3_id3_versions_and_mpeg_frame_metadata(self):
        for version in (3, 4):
            with self.subTest(version=version):
                source = (FIXTURES / f"audio-id3v2{version}.mp3").read_bytes()
                path = self.fixture(f"audio-id3v2{version}.mp3", source)
                group = f"ID3v2_{version}"
                fields = [f"-{group}:all", "-MPEGAudioVersion", "-AudioLayer", "-AudioBitrate",
                          "-SampleRate", "-ChannelMode", "-Duration", "-FileType", "-MIMEType"]
                values = self.compare(path, "-G1", fields=fields)
                self.assertEqual(values[f"{group}:Artist"], "João")
                self.assertEqual(values[f"{group}:Track"], "2/4")
                self.assertEqual(values["MPEG:SampleRate"], 44100)
                self.assertEqual(values["MPEG:AudioLayer"], 3)
                raw = self.compare(path, "-G1", "-n", fields=fields)
                self.assertEqual(raw["MPEG:AudioBitrate"], 64000)

        length = 0
        for byte in source[6:10]:
            length = (length << 7) | byte
        payload = source[10 + length:]
        path = self.fixture("no-tags.mp3", payload)
        self.assertEqual(self.compare(path, "-G1", fields=["-AudioLayer", "-FileType"])["MPEG:AudioLayer"], 3)
        malformed = source[:6] + b"\xff" + source[7:]
        path = self.fixture("invalid-id3.mp3", malformed)
        result = run(EXE, "-j", path)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, b"")
        self.assertEqual(path.read_bytes(), malformed)

    def test_ogg_opus_and_vorbis_comments(self):
        for name in ("audio-silent.opus", "audio-silent.ogg"):
            with self.subTest(name=name):
                source = (FIXTURES / name).read_bytes()
                path = self.fixture(name, source)
                fields = ["-Opus:all", "-Vorbis:all", "-Duration", "-FileType", "-FileTypeExtension",
                          "-MIMEType"]
                data = self.compare(path, "-G1", fields=fields)
                self.compare(path, "-G1", "-n", fields=fields)
                self.assertEqual(data["Vorbis:Artist"], "João")
                self.assertEqual(data["Vorbis:Title"], "Fixture")

        source = (FIXTURES / "audio-silent.opus").read_bytes()
        lace = source[27:27 + source[26]]
        header = source[:27 + len(lace) + sum(lace)]
        serial = struct.unpack_from("<I", header, 14)[0]
        title = b"long title " * 30
        packet = b"OpusTags" + vorbis_comments(b"Fixture", [b"TITLE=" + title])
        first = ogg_page(0, serial, 1, [255], packet[:255])
        last = ogg_page(1 | 4, serial, 2, [len(packet) - 255], packet[255:])
        data = header + first + last
        path = self.fixture("split-comments.opus", data)
        values = self.compare(path, "-G1", fields=["-Title", "-Vendor"])
        self.assertEqual(values["Vorbis:Title"].encode(), title)

        broken = header + first + last[:-1]
        path = self.fixture("bad.opus", broken)
        result = run(EXE, "-j", path)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, b"")
        self.assertEqual(path.read_bytes(), broken)

    def test_bmff_long_sizes_and_version_one_timestamp(self):
        created = 4324838400
        header = struct.pack(">IQQIQ", 1 << 24, created, 0, 1000, 1234) + bytes(80)
        movie = atom(b"moov", atom(b"mvhd", header), large=True)
        brand = atom(b"ftyp", b"isom" + bytes(4) + b"isom", large=True)
        payload = brand + movie + b"\0\0\0\0mdat"
        path = self.fixture("large-boxes.mp4", payload)
        fields = ["-MovieHeaderVersion", "-CreateDate", "-ModifyDate", "-TimeScale", "-Duration"]
        native = run(EXE, "-j", "-G1", "-n", *fields, path)
        self.assertEqual(native.returncode, 0, native.stderr)
        values = json.loads(native.stdout)[0]
        self.assertEqual(values["QuickTime:MovieHeaderVersion"], 1)
        self.assertEqual(values["QuickTime:Duration"], 1.234)
        expected = datetime(1904, 1, 1) + timedelta(seconds=created)
        self.assertEqual(values["QuickTime:CreateDate"], expected.strftime("%Y:%m:%d %H:%M:%S"))
        self.assertEqual(values["QuickTime:ModifyDate"], "0000:00:00 00:00:00")

        broken = bytearray(payload)
        struct.pack_into(">Q", broken, len(brand) + 8, 0xffffffffffffffff)
        path = self.fixture("bad-size.mp4", broken)
        result = run(EXE, "-j", path)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, b"")
        self.assertEqual(path.read_bytes(), broken)

    def test_heif_item_metadata_absolute_and_inline(self):
        data = heif_file(exif_tiff("<"), XMP_PACKET)
        path = self.fixture("metadata.heic", data)
        fields = ["-Orientation", "-XMP:Title", "-ImageWidth", "-ImageHeight", "-MajorBrand", "-FileType", "-MIMEType"]
        values = self.compare(path, "-G1", "-n", fields=fields)
        self.assertEqual(values["File:ImageWidth"], 64)
        self.assertEqual(values["File:ImageHeight"], 48)
        self.assertEqual(values["IFD0:Orientation"], 6)
        self.assertEqual(values["XMP-dc:Title"], "Sample title")

        embedded = heif_file(exif_tiff(">"), XMP_PACKET, inline=True)
        path = self.fixture("idat.heic", embedded)
        result = run(EXE, "-j", "-G1", "-n", *fields, path)
        self.assertEqual(result.returncode, 0, result.stderr)
        inline = json.loads(result.stdout)[0]
        self.assertEqual(inline["IFD0:Orientation"], 6)
        self.assertEqual(inline["XMP-dc:Title"], "Sample title")
        self.assertEqual(path.read_bytes(), embedded)

        broken = heif_file(exif_tiff("<"), XMP_PACKET, bad_offset=True)
        path = self.fixture("bad-offset.heic", broken)
        result = run(EXE, "-j", path)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, b"")
        self.assertEqual(path.read_bytes(), broken)

    def test_icc_in_standalone_jpeg_png_tiff_and_webp(self):
        profile = icc_profile()
        app2 = b"ICC_PROFILE\0"
        jpg = (JPEG[:2] + jpeg_segment(0xe2, app2 + b"\x02\x02" + profile[123:])
               + jpeg_segment(0xe2, app2 + b"\x01\x02" + profile[:123]) + JPEG[2:])
        png = png_with_chunks(png_chunk(b"iCCP", b"Synthetic\0\0" + zlib.compress(profile)))
        tiff = tiff_metadata(34675, 7, profile)
        vp8x = b"\x20\0\0\0\x02\0\0\x01\0\0"
        simple = (FIXTURES / "solid-lossless.webp").read_bytes()
        webp = riff(b"WEBP", riff_chunk(b"VP8X", vp8x), riff_chunk(b"ICCP", profile), simple[12:])
        tags = ["-ProfileVersion", "-ProfileClass", "-ColorSpaceData", "-ProfileConnectionSpace",
                "-ProfileDateTime", "-ProfileFileSignature", "-RenderingIntent",
                "-ProfileDescription", "-ProfileCopyright", "-ProfileName", "-MIMEType"]
        for name, data in [("profile.icc", profile), ("picture.jpg", jpg), ("picture.png", png),
                           ("picture.tiff", tiff), ("picture.webp", webp)]:
            with self.subTest(name=name):
                path = self.fixture(name, data)
                display = self.compare(path, "-G1", fields=tags)
                self.assertEqual(display["ICC-header:ProfileVersion"], "4.3.0")
                self.assertEqual(display["ICC-header:RenderingIntent"], "Media-Relative Colorimetric")
                self.assertEqual(display["ICC_Profile:ProfileDescription"], "Test Profile")
                self.assertEqual(display["ICC_Profile:ProfileCopyright"], "Synthetic Fixture")
                raw = self.compare(path, "-n", fields=["-ICC_Profile:ProfileVersion", "-RenderingIntent"])
                self.assertEqual(raw["ProfileVersion"], 1072)
                self.assertEqual(raw["RenderingIntent"], 1)

        broken = JPEG[:2] + jpeg_segment(0xe2, app2 + b"\x01\x02" + profile[:123]) + JPEG[2:]
        path = self.fixture("missing-segment.jpg", broken)
        self.assertEqual(run(EXE, "-j", path).returncode, 1)
        self.assertEqual(path.read_bytes(), broken)

        struct.pack_into(">I", profile, 136, 0xffffffff)
        path = self.fixture("invalid-offset.icc", profile)
        malformed = run(EXE, "-j", path)
        self.assertEqual(malformed.returncode, 0)
        self.assertIn(b"Bad ICC_Profile table", malformed.stderr)
        self.assertEqual(path.read_bytes(), profile)

    def test_jpeg_iptc_jfif_comments_and_frame(self):
        fields = ["-IPTC:all", "-JFIF:all", "-Comment", "-EncodingProcess",
                  "-ColorComponents", "-BitsPerSample"]
        iptc = b"".join([
            iptc_dataset(1, 90, b"\x1b%G"),
            iptc_dataset(2, 0, b"\0\x04"),
            iptc_dataset(2, 5, b"Scene"),
            iptc_dataset(2, 25, b"one"),
            iptc_dataset(2, 25, b"two", extended=True),
            iptc_dataset(2, 55, b"20261201"),
            iptc_dataset(2, 60, b"131415-0300"),
            iptc_dataset(2, 80, "João".encode()),
            iptc_dataset(2, 90, "São Paulo".encode()),
            iptc_dataset(2, 120, b"Caption"),
        ])
        image = (JPEG[:2] + jpeg_segment(0xed, photoshop_iptc(iptc))
                 + jpeg_segment(0xfe, "comentário".encode()) + JPEG[2:])
        path = self.fixture("news.jpg", image)
        for flags in (("-G1",), ("-G1", "-n")):
            values = self.compare(path, *flags, fields=fields)
            self.assertEqual(values["IPTC:Keywords"], ["one", "two"])
            self.assertEqual(values["IPTC:By-line"], "João")
            self.assertEqual(values["IPTC:TimeCreated"], "13:14:15-03:00")
            self.assertEqual(values["File:Comment"], "comentário")
            self.assertEqual(values["File:BitsPerSample"], 8)

        profile = photoshop_iptc(b"\x1c\x02\x05\x80\x05short")
        broken = JPEG[:2] + jpeg_segment(0xed, profile) + JPEG[2:]
        path = self.fixture("bad-iptc.jpg", broken)
        result = run(EXE, "-j", path)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, b"")
        self.assertEqual(path.read_bytes(), broken)

    def test_write_add_replace_and_delete_jpeg_comment(self):
        path = self.fixture("native.jpg", JPEG)
        oracle = self.fixture("oracle.jpg", JPEG)
        backup = path.with_name(path.name + "_original")
        insertion = 4 + int.from_bytes(JPEG[4:6], "big")
        for val in ("São Paulo", "A longer replacement", "", ""):
            arg = f"-Comment={val}"
            native = run(EXE, arg, path)
            reference = run(ORACLE, arg, oracle)
            self.assertEqual(native.returncode, 0, native.stderr)
            self.assertEqual(native.returncode, reference.returncode)
            self.assertEqual(native.stdout, reference.stdout)
            expected = (JPEG[:insertion] + jpeg_segment(0xfe, val.encode()) + JPEG[insertion:]
                        if val else JPEG)
            self.assertEqual(path.read_bytes(), expected)
            self.assertEqual(backup.read_bytes(), JPEG)
            values = self.compare(path, "-G1", fields=["-Comment"])
            self.assertEqual(values.get("File:Comment"), val or None)

        duplicate = (JPEG[:insertion] + jpeg_segment(0xfe, b"first")
                     + jpeg_segment(0xfe, b"second") + JPEG[insertion:])
        path = self.fixture("duplicate.jpg", duplicate)
        self.assertEqual(run(EXE, "-Comment=blocked", path).returncode, 1)
        self.assertEqual(path.read_bytes(), duplicate)
        self.assertFalse(path.with_name(path.name + "_original").exists())

    def test_delete_jpeg_metadata_groups_in_one_update(self):
        exif = jpeg_segment(0xe1, b"Exif\0\0" + exif_tiff("<"))
        xmp = jpeg_segment(0xe1, b"http://ns.adobe.com/xap/1.0/\0" + XMP_PACKET)
        icc = jpeg_segment(0xe2, b"ICC_PROFILE\0\x01\x01" + icc_profile())
        comment = jpeg_segment(0xfe, b"leave in place")
        app = jpeg_segment(0xe3, b"custom data")
        original = JPEG[:2] + exif + comment + xmp + app + icc + JPEG[2:]
        path = self.fixture("native.jpg", original)
        oracle = self.fixture("oracle.jpg", original)
        args = ["-EXIF:all=", "-XMP:all=", "-ICC_Profile="]
        for index in range(2):
            with self.subTest(index=index):
                native = run(EXE, *args, path)
                reference = run(ORACLE, *args, oracle)
                self.assertEqual(native.returncode, 0, native.stderr)
                self.assertEqual((native.returncode, native.stdout),
                                 (reference.returncode, reference.stdout))
                self.assertEqual(native.stderr.replace(os.fsencode(path), b"TARGET"),
                                 reference.stderr.replace(os.fsencode(oracle), b"TARGET"))
        self.assertEqual(path.read_bytes(), JPEG[:2] + comment + app + JPEG[2:])
        self.assertEqual(path.with_name("native.jpg_original").read_bytes(), original)
        tags = self.compare(path, "-G1", fields=["-Make", "-Title", "-ProfileDescription", "-Comment"])
        self.assertEqual(tags["File:Comment"], "leave in place")
        self.assertEqual(set(tags), {"SourceFile", "File:Comment"})

    def test_copy_jpeg_blocks_preserves_source_and_unrelated_segments(self):
        photo = exif_tiff(">")
        exif = jpeg_segment(0xe1, b"Exif\0\0" + photo)
        xmp = jpeg_segment(0xe1, b"http://ns.adobe.com/xap/1.0/\0" + XMP_PACKET)
        profile = icc_profile()
        app2 = b"ICC_PROFILE\0"
        icc = (jpeg_segment(0xe2, app2 + b"\x02\x02" + profile[123:]) +
               jpeg_segment(0xe2, app2 + b"\x01\x02" + profile[:123]))
        comment = jpeg_segment(0xfe, "copiado, São Paulo".encode())
        source_bytes = JPEG[:2] + exif + xmp + icc + comment + JPEG[2:]
        source = self.fixture("source.jpg", source_bytes)
        custom = jpeg_segment(0xe3, b"retain exact bytes")
        destination = jpeg_with_exif(exif_tiff("<"))
        destination = destination[:2] + custom + destination[2:]
        native_path = self.fixture("native.jpg", destination)
        oracle_path = self.fixture("oracle.jpg", destination)
        args = ["-TagsFromFile", source, "-EXIF", "-XMP", "-ICC_Profile", "-File:Comment", "-P"]
        os.utime(native_path, ns=(1_700_000_000_000_000_000, 1_700_000_000_123_456_789))
        mtime = native_path.stat().st_mtime_ns
        native = run(EXE, *args, native_path)
        reference = run(ORACLE, *args, oracle_path)
        self.assertEqual(native.returncode, 0, native.stderr)
        self.assertEqual((native.returncode, native.stdout, native.stderr),
                         (reference.returncode, reference.stdout, reference.stderr))
        self.assertEqual(native_path.stat().st_mtime_ns, mtime)
        self.assertEqual(native_path.read_bytes(), JPEG[:2] + custom + exif + xmp + icc + comment + JPEG[2:])
        self.assertEqual(native_path.with_name("native.jpg_original").read_bytes(), destination)
        self.assertEqual(source.read_bytes(), source_bytes)
        self.assertEqual(run(ORACLE, "-b", "-EXIF", native_path).stdout,
                         run(ORACLE, "-b", "-EXIF", oracle_path).stdout)
        self.assertEqual(run(ORACLE, "-b", "-ICC_Profile", native_path).stdout, profile)
        selectors = ["-Orientation", "-Make", "-Title", "-ProfileDescription", "-Comment"]
        after = self.compare(native_path, "-G1", fields=selectors)
        expected = json.loads(run(ORACLE, "-j", "-G1", *selectors, oracle_path).stdout)[0]
        after.pop("SourceFile")
        expected.pop("SourceFile")
        self.assertEqual(after, expected)

    def test_copy_missing_source_or_tag_and_reject_truncated_target(self):
        path = self.fixture("target.jpg", jpeg_with_exif(exif_tiff(">")))
        snapshot = path.read_bytes()
        absent = self.root / "absent.jpg"
        empty = self.fixture("empty.jpg", JPEG)
        for source in (absent, empty):
            with self.subTest(source=source):
                args = ["-TagsFromFile", source, "-EXIF", path]
                native = run(EXE, *args)
                oracle = run(ORACLE, *args)
                self.assertEqual((native.returncode, native.stdout, native.stderr),
                                 (oracle.returncode, oracle.stdout, oracle.stderr))
                self.assertEqual(path.read_bytes(), snapshot)
        args = ["-TagsFromFile", empty, "-EXIF", absent]
        native = run(EXE, *args)
        oracle = run(ORACLE, *args)
        self.assertEqual((native.returncode, native.stdout, native.stderr),
                         (oracle.returncode, oracle.stdout, oracle.stderr))
        self.assertFalse(absent.exists())
        broken = JPEG[:2] + b"\xff\xe1\xff\xffExif\0\0" + JPEG[2:]
        path = self.fixture("truncated.jpg", broken)
        native = run(EXE, "-EXIF:all=", path)
        self.assertEqual(native.returncode, 1)
        self.assertEqual(path.read_bytes(), broken)
        self.assertFalse(path.with_name("truncated.jpg_original").exists())

        app2 = b"ICC_PROFILE\0"
        profile = icc_profile()
        partial = JPEG[:2] + jpeg_segment(0xe2, app2 + b"\x01\x02" + profile[:123]) + JPEG[2:]
        source = self.fixture("partial-profile.jpg", partial)
        destination = JPEG[:2] + jpeg_segment(0xe2, app2 + b"\x01\x01" + profile) + JPEG[2:]
        path = self.fixture("complete-profile.jpg", destination)
        native = run(EXE, "-TagsFromFile", source, "-ICC_Profile", path)
        self.assertEqual(native.returncode, 0)
        self.assertIn(b"Warning: No writable tags set from", native.stderr)
        self.assertIn(b"    1 image files unchanged\n", native.stdout)
        self.assertEqual(path.read_bytes(), destination)
        self.assertEqual(source.read_bytes(), partial)
        self.assertFalse(path.with_name("complete-profile.jpg_original").exists())

    def test_strip_jpeg_preserves_image_and_adobe_marker(self):
        adobe = jpeg_segment(0xee, b"Adobe\0\x64\0\0\0\0\x01")
        unknown = b"".join(jpeg_segment(kind, b"metadata" + bytes([kind]))
                           for kind in range(0xe0, 0xf0))
        icc = jpeg_segment(0xe2, b"ICC_PROFILE\0\x01\x01" + icc_profile())
        comment = jpeg_segment(0xfe, b"remove this comment")
        late = jpeg_segment(0xfe, b"comment after first scan")
        for filename in ("gray-3x2.jpg", "gray-3x2-progressive.jpg"):
            with self.subTest(filename=filename):
                base = (FIXTURES / filename).read_bytes()
                jfif_end = 4 + int.from_bytes(base[4:6], "big")
                original = (base[:jfif_end] + unknown + adobe + icc + comment + base[jfif_end:-2]
                            + late + base[-2:] + b"opaque trailer")
                expected = base[:2] + adobe + base[jfif_end:-2] + late + base[-2:]
                path = self.fixture(f"native-{filename}", original)
                oracle = self.fixture(f"oracle-{filename}", original)
                for index in range(2):
                    native = run(EXE, "-all=", path)
                    reference = run(ORACLE, "-all=", oracle)
                    self.assertEqual(native.returncode, 0, native.stderr)
                    self.assertEqual((native.returncode, native.stdout),
                                     (reference.returncode, reference.stdout))
                    self.assertEqual(native.stderr.replace(os.fsencode(path), b"TARGET"),
                                     reference.stderr.replace(os.fsencode(oracle), b"TARGET"))
                self.assertEqual(path.read_bytes(), expected)
                self.assertEqual(path.read_bytes(), oracle.read_bytes())
                self.assertEqual(path.with_name(f"{path.name}_original").read_bytes(), original)

    def test_strip_jpeg_group_exclusions_and_separate_adobe_delete(self):
        adobe = jpeg_segment(0xee, b"Adobe\0\x64\0\0\0\0\x01")
        exif = jpeg_segment(0xe1, b"Exif\0\0" + exif_tiff("<"))
        xmp = jpeg_segment(0xe1, b"http://ns.adobe.com/xap/1.0/\0" + XMP_PACKET)
        icc = jpeg_segment(0xe2, b"ICC_PROFILE\0\x01\x01" + icc_profile())
        comment = jpeg_segment(0xfe, b"remove me")
        trailer = b"keep trailer"
        jfif_end = 4 + int.from_bytes(JPEG[4:6], "big")
        prefix, image = JPEG[:jfif_end], JPEG[jfif_end:]
        original = prefix + exif + xmp + adobe + icc + comment + image + trailer
        path = self.fixture("native.jpg", original)
        oracle = self.fixture("oracle.jpg", original)
        opts = ("-overwrite_original", "--JFIF:all", "-all:all=", "--EXIF:all",
                "--ICC_Profile:all", "--XMP:all", "--Trailer:all")
        native = run(EXE, *opts, path)
        reference = run(ORACLE, *opts, oracle)
        self.assertEqual(native.returncode, 0, native.stderr)
        self.assertEqual((native.returncode, native.stdout, native.stderr),
                         (reference.returncode, reference.stdout, reference.stderr))
        self.assertEqual(path.read_bytes(), prefix + exif + xmp + adobe + icc + image + trailer)
        fields = ("-G1", "-j", "-n", "-Make", "-Orientation", "-Title", "-ProfileDescription")
        actual = json.loads(run(ORACLE, *fields, path).stdout)[0]
        expected = json.loads(run(ORACLE, *fields, oracle).stdout)[0]
        actual.pop("SourceFile")
        expected.pop("SourceFile")
        self.assertEqual(actual, expected)
        native = run(EXE, "-overwrite_original", "-Adobe:all=", "-Trailer:all=", path)
        reference = run(ORACLE, "-overwrite_original", "-Adobe:all=", "-Trailer:all=", oracle)
        self.assertEqual(native.returncode, 0, native.stderr)
        self.assertEqual((native.returncode, native.stdout, native.stderr),
                         (reference.returncode, reference.stdout, reference.stderr))
        self.assertEqual(path.read_bytes(), prefix + exif + xmp + icc + image)
        self.assertFalse(path.with_name("native.jpg_original").exists())

    def test_strip_jpeg_checks_eoi_and_stuffed_byte_at_read_boundary(self):
        path = self.fixture("truncated.jpg", JPEG[:-2])
        before = path.read_bytes()
        native = run(EXE, "-all=", path)
        reference = run(ORACLE, "-all=", path)
        self.assertEqual(native.returncode, 1)
        self.assertEqual((native.returncode, native.stdout, native.stderr),
                         (reference.returncode, reference.stdout, reference.stderr))
        self.assertEqual(path.read_bytes(), before)
        self.assertFalse(path.with_name("truncated.jpg_original").exists())

        # A length-bearing marker can carry 0xffd9 without ending the JPEG.
        late = jpeg_segment(0xfe, b"late\xff\xd9comment")
        # Put a stuffed prefix at the end of a scan buffer and its zero in the next.
        scan = JPEG.index(b"\xff\xda")
        start = scan + 2 + int.from_bytes(JPEG[scan+2:scan+4], "big")
        padding = b"\x21" * (65535 - len(JPEG[start:-2])) + b"\xff\0\xff\xd0"
        path = self.fixture("boundary.jpg", JPEG[:-2] + padding + late + JPEG[-2:] + b"trailer")
        reference_image = JPEG[:2] + JPEG[4 + int.from_bytes(JPEG[4:6], "big"):-2]
        result = run(EXE, "-overwrite_original", "-all=", path)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(path.read_bytes(), reference_image + padding + late + JPEG[-2:])

    def test_xmp_sidecar_and_embedded_packets(self):
        containers = [
            ("sidecar.xmp", XMP_PACKET),
            ("picture.jpg", jpeg_with_xmp(XMP_PACKET)),
            ("image.tiff", tiff_with_xmp(XMP_PACKET)),
            ("image.png", png_with_chunks(
                png_chunk(b"iTXt", b"XML:com.adobe.xmp\0\x01\0\0\0" + zlib.compress(XMP_PACKET)))),
        ]
        for name, image in containers:
            with self.subTest(name=name):
                path = self.fixture(name, image)
                fields = ["-XMP:all", "-FileType", "-FileTypeExtension", "-MIMEType"]
                values = self.compare(path, "-G1", fields=fields)
                self.assertEqual(values["XMP-dc:Title-pt-BR"], "Título")
                self.assertEqual(values["XMP-dc:Creator"], ["Ana", "Beto"])
                self.assertEqual(values["XMP-dc:Subject"], ["design", "sample"])
                self.assertEqual(values["XMP-xmp:CreatorTool"], "Exiftoose & Co")
                self.assertEqual(values["XMP-xmp:Rating"], 4)
                self.assertEqual(values["XMP-xmp:CreateDate"], "2026:12:01 13:14:15.123-03:00")
        path = self.fixture("language.xmp", XMP_PACKET)
        self.assertEqual(self.compare(path, fields=["-Title-pt-BR"])["Title-pt-BR"], "Título")

    def test_rejects_invalid_xml_dtd_depth_and_inflate_budget(self):
        packets = [
            b"<unclosed>",
            b"<!DOCTYPE x [<!ENTITY test 'value'>]><x>&test;</x>",
            b"<x>" * 33 + b"</x>" * 33,
        ]
        images = [jpeg_with_xmp(packet) for packet in packets]
        images.extend([
            png_with_chunks(png_chunk(b"zTXt", b"Title\0\0not-zlib")),
            png_with_chunks(png_chunk(b"zTXt", b"Title\0\0" + zlib.compress(b"x" * (512 * 1024 + 1)))),
        ])
        for index, image in enumerate(images):
            with self.subTest(index=index):
                path = self.fixture(f"bad-packet-{index}", image)
                result = run(EXE, "-j", path)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertEqual(result.stdout, b"")
                self.assertEqual(path.read_bytes(), image)

    def test_png_text_density_and_timestamp(self):
        image = png_with_chunks(
            png_chunk(b"tEXt", "Comment\0comentário".encode("latin-1")),
            png_chunk(b"zTXt", b"Author\0\0" + zlib.compress(b"Ana")),
            png_chunk(b"iTXt", b"Description\0\x01\0pt-BR\0Descri"
                      + "ção".encode() + b"\0" + zlib.compress("Órfão".encode())),
            png_chunk(b"pHYs", struct.pack(">IIB", 2835, 5669, 1)),
            png_chunk(b"tIME", struct.pack(">H5B", 2026, 12, 1, 13, 14, 15)),
        )
        path = self.fixture("properties.png", image)
        fields = ["-PNG:all", "-PNG-pHYs:all"]
        values = self.compare(path, "-G1", fields=fields)
        self.assertEqual(values["PNG:Comment"], "comentário")
        self.assertEqual(values["PNG:Description-pt-BR"], "Órfão")
        self.assertEqual(values["PNG:ModifyDate"], "2026:12:01 13:14:15")
        self.assertEqual(values["PNG-pHYs:PixelUnits"], "meters")
        self.assertEqual(self.compare(path, "-G1", "-n", fields=fields)["PNG-pHYs:PixelUnits"], 1)

    def test_gif_comment_and_animation(self):
        content = gif_with_extensions()
        path = self.fixture("animated.gif", content)
        fields = ["-GIF:all", "-File:Comment"]
        values = self.compare(path, "-G1", fields=fields)
        self.assertEqual(values["GIF:AnimationIterations"], "Infinite")
        self.assertEqual(values["File:Comment"], "onetwo")
        numeric = self.compare(path, "-G1", "-n", fields=fields)
        self.assertEqual(numeric["GIF:Duration"], 0.12)
        self.assertEqual(numeric["GIF:AnimationIterations"], 0)
        bad = self.fixture("truncated.gif", content[:-1])
        result = run(EXE, "-j", bad)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, b"")

    def test_riff_webp_metadata_and_wav_info(self):
        simple = (FIXTURES / "solid-lossless.webp").read_bytes()
        canvas = b"\x0c\0\0\0\x02\0\0\x01\0\0"
        extended = riff(b"WEBP", riff_chunk(b"VP8X", canvas), simple[12:],
                        riff_chunk(b"EXIF", exif_tiff("<")), riff_chunk(b"XMP ", XMP_PACKET))
        fields = ["-RIFF:all", "-FileType", "-FileTypeExtension", "-MIMEType",
                  "-Orientation", "-XMP:Title"]
        values = self.compare(self.fixture("extended.webp", extended), "-G1", fields=fields)
        self.assertEqual(values["File:FileType"], "Extended WEBP")
        self.assertEqual(values["RIFF:WebP_Flags"], "XMP, EXIF")
        self.assertEqual(values["IFD0:Orientation"], "Rotate 90 CW")
        self.assertEqual(values["XMP-dc:Title"], "Sample title")
        for name in ("solid-lossless.webp", "solid-lossy.webp"):
            path = self.fixture(name, (FIXTURES / name).read_bytes())
            values = self.compare(path, "-G1", "-n", fields=fields)
            self.assertEqual(values["RIFF:ImageWidth"], 3)

        info = (riff_chunk(b"INAM", b"Fixture\0") + riff_chunk(b"IART", b"Ana\0")
                + riff_chunk(b"ICMT", b"hello\0"))
        wav = riff(b"WAVE", riff_chunk(b"fmt ", struct.pack("<HHIIHH", 1, 1, 8000, 16000, 2, 16)),
                   riff_chunk(b"data", bytes(3200)), riff_chunk(b"LIST", b"INFO" + info))
        path = self.fixture("recording.wav", wav)
        fields = ["-RIFF:all", "-Duration", "-FileType", "-FileTypeExtension", "-MIMEType"]
        values = self.compare(path, "-G1", fields=fields)
        self.assertEqual(values["RIFF:Encoding"], "Microsoft PCM")
        self.assertEqual(values["RIFF:Artist"], "Ana")
        self.assertEqual(self.compare(path, "-G1", "-n", fields=fields)["Composite:Duration"],
                         len(wav) / 16000)
        bad = self.fixture("bad.wav", wav[:-1])
        self.assertEqual(run(EXE, "-j", bad).returncode, 1)

    def test_text_output_and_requested_tag_order(self):
        photo = self.fixture("picture.jpg", jpeg_with_exif(exif_tiff("<")))
        xmp = self.fixture("sidecar.xmp", XMP_PACKET)
        cases = [
            ("-Orientation", "-ImageWidth", "-Make", photo),
            ("-s", "-G1", "-Orientation", "-Make", "-ImageWidth", photo),
            ("-s2", "-G1", "-Orientation", photo),
            ("-s3", "-G1", "-Orientation", photo),
            ("-G1", "-Title-pt-BR", "-Creator", "-CreatorTool", xmp),
            ("-n", "-ImageWidth", photo, photo),
        ]
        for args in cases:
            with self.subTest(args=args):
                native = run(EXE, *args)
                oracle = run(ORACLE, *args)
                self.assertEqual(native.returncode, 0, native.stderr)
                self.assertEqual(native.returncode, oracle.returncode)
                self.assertEqual(native.stdout, oracle.stdout)
                self.assertEqual(native.stderr, oracle.stderr)
        self.assertIn(b"Orientation", run(EXE, photo).stdout)

        args = ("-n", "-ImageWidth", self.root / "unknown.jpg", photo)
        native = run(EXE, *args)
        oracle = run(ORACLE, *args)
        self.assertEqual(native.returncode, 1)
        self.assertEqual(native.returncode, oracle.returncode)
        self.assertEqual(native.stdout, oracle.stdout)
        self.assertEqual(native.stderr, oracle.stderr)

    def test_rejects_truncated_png_chunks_and_gif_headers(self):
        png = png_with_exif(exif_tiff("<"))
        cases = [
            ("truncated.png", png[:-2]),
            ("invalid-chunk.png", png[:33] + b"\xff\xff\xff\xff" + png[37:]),
            ("truncated.gif", GIF[:10]),
        ]
        for name, contents in cases:
            with self.subTest(name=name):
                path = self.fixture(name, contents)
                result = run(EXE, "-j", path)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertEqual(result.stdout, b"")
                self.assertEqual(path.read_bytes(), contents)

    def test_bad_offsets_truncated_segments_and_cycles(self):
        data = exif_tiff("<")
        cycle = data[:82] + struct.pack("<I", 8) + data[86:]
        outside = data[:42] + struct.pack("<I", 0xffffffff) + data[46:]
        for index, (suffix, contents) in enumerate([
            ("tiff", b"II\x2a\x00"),
            ("tiff", data[:20]),
            ("tiff", cycle),
            ("tiff", outside),
            ("jpg", jpeg_with_exif(outside)),
            ("jpg", b"\xff\xd8\xff\xe1\xff\xff"),
        ]):
            with self.subTest(index=index):
                path = self.fixture(f"bad{index}.{suffix}", contents)
                result = run(EXE, "-j", path)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertEqual(result.stdout, b"")
                self.assertIn(b"Invalid or unreadable", result.stderr)
                self.assertEqual(path.read_bytes(), contents)

    def test_sparse_file_and_mixed_batch(self):
        name = self.root / "sparse.tiff"
        with name.open("wb") as output:
            output.write(b"II" + struct.pack("<HIH", 42, 8, 1))
            output.write(struct.pack("<HHIHHI", 0x0112, 3, 1, 6, 0, 0))
            output.truncate(5 * 1024**3)
        other = self.fixture("plain.jpg", JPEG)
        result = run(EXE, "-j", "-n", "-orientation", name, self.root / "missing.tiff", other)
        self.assertEqual(result.returncode, 1)
        values = json.loads(result.stdout, object_pairs_hook=unique_object)
        self.assertEqual(values, [{"SourceFile": str(name), "Orientation": 6},
                                  {"SourceFile": str(other)}])
        self.assertIn(b"File not found", result.stderr)
        self.assertEqual(name.stat().st_size, 5 * 1024**3)

    def test_probe_rejects_fifo_and_directories(self):
        name = self.root / "fifo"
        os.mkfifo(name)
        self.assertEqual(run(EXE, "--probe", name).returncode, 1)
        self.assertEqual(run(EXE, "--probe", self.root).returncode, 1)

    def test_update_orientation_and_preserve_first_backup(self):
        for order in ("<", ">"):
            for jpeg in (False, True):
                with self.subTest(order=order, jpeg=jpeg):
                    original = exif_tiff(order)
                    if jpeg:
                        original = jpeg_with_exif(original)
                    suffix = "jpg" if jpeg else "tiff"
                    path = self.fixture(f"native.{suffix}", original)
                    oracle = self.fixture(f"oracle.{suffix}", original)
                    backup = path.with_name(path.name + "_original")
                    reference_backup = oracle.with_name(oracle.name + "_original")
                    offset = 66 + (12 if jpeg else 0)
                    for value in (3, 8):
                        native = run(EXE, f"-Orientation#={value}", path)
                        reference = run(ORACLE, f"-Orientation#={value}", oracle)
                        self.assertEqual(native.returncode, 0, native.stderr)
                        self.assertEqual(reference.returncode, 0, reference.stderr)
                        self.assertEqual(native.stdout, reference.stdout)
                        expected = original[:offset] + struct.pack(order + "H", value) + original[offset + 2:]
                        self.assertEqual(path.read_bytes(), expected)
                        self.assertEqual(backup.read_bytes(), original)
                        self.assertEqual(reference_backup.read_bytes(), original)
                        self.assertEqual(self.compare(path, "-G1", "-n")["IFD0:Orientation"], value)
                    backup.unlink()
                    reference_backup.unlink()

    def test_overwrite_original_and_preserve_mtime(self):
        original = exif_tiff("<")
        native_path = self.fixture("native.tiff", original)
        oracle_path = self.fixture("oracle.tiff", original)
        timestamp = 1600000000
        for path in (native_path, oracle_path):
            os.utime(path, (timestamp, timestamp))
        args = ("-overwrite_original", "-P", "-Orientation#=3")
        native = run(EXE, *args, native_path)
        reference = run(ORACLE, *args, oracle_path)
        self.assertEqual(native.returncode, 0, native.stderr)
        self.assertEqual(native.returncode, reference.returncode)
        self.assertEqual(native.stdout, reference.stdout)
        self.assertEqual(native_path.stat().st_mtime, timestamp)
        self.assertEqual(native_path.stat().st_mtime, oracle_path.stat().st_mtime)
        self.assertFalse(native_path.with_name("native.tiff_original").exists())
        self.assertEqual(self.compare(native_path, "-n")["Orientation"], 3)

        contents = native_path.read_bytes()
        bad = run(EXE, "-Orientation#=4", native_path, "-unknown")
        self.assertEqual(bad.returncode, 2)
        self.assertEqual(native_path.read_bytes(), contents)

    def test_writer_refuses_symlinks_and_lock_conflicts(self):
        original = exif_tiff("<")
        path = self.fixture("original.tiff", original)
        alias = self.root / "alias.tiff"
        alias.symlink_to(path)
        self.assertEqual(run(EXE, "-Orientation#=3", alias).returncode, 1)

        with path.open("rb") as locked:
            fcntl.flock(locked, fcntl.LOCK_EX)
            self.assertEqual(run(EXE, "-Orientation#=3", path).returncode, 1)
        plain = self.fixture("plain.jpg", JPEG)

        backup = self.root / "original.tiff_original"
        backup.symlink_to(plain)
        self.assertEqual(run(EXE, "-Orientation#=3", path).returncode, 1)
        self.assertTrue(backup.is_symlink())
        self.assertEqual(path.read_bytes(), original)
        self.assertEqual(plain.read_bytes(), JPEG)
        self.assertEqual(list(self.root.glob(".exiftoose-*")), [])

    @unittest.skipUnless(hasattr(os, "setxattr"), "requires xattrs")
    def test_writer_refuses_to_drop_extended_attributes(self):
        original = exif_tiff("<")
        path = self.fixture("labeled.tiff", original)
        try:
            os.setxattr(path, "user.exiftoose_test", b"preserve")
        except OSError as error:
            self.skipTest(f"fixture filesystem has no writable xattrs: {error}")
        result = run(EXE, "-Orientation#=3", path)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(os.getxattr(path, "user.exiftoose_test"), b"preserve")
        self.assertEqual(path.read_bytes(), original)
        self.assertFalse(self.root.joinpath("labeled.tiff_original").exists())

    def test_fails_explicitly_for_unimplemented_option(self):
        path = self.fixture("plain.jpg", JPEG)
        result = run(EXE, "-j", "-fast", path)
        self.assertEqual(result.returncode, 2)
        self.assertEqual(result.stdout, b"")
        self.assertIn(b"Unsupported option or tag", result.stderr)


if __name__ == "__main__":
    unittest.main()
