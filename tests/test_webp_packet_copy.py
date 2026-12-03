"""Oracle-backed selected metadata packet copying to extended WebP."""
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
SIMPLE = (Path(__file__).parent / "fixtures" / "solid-lossless.webp").read_bytes()
XMP_ID = b"http://ns.adobe.com/xap/1.0/\0"


def chunk(kind, data):
    return kind + struct.pack("<I", len(data)) + data + (b"\0" if len(data) & 1 else b"")


def webp(*chunks):
    body = b"WEBP" + b"".join(chunks)
    return b"RIFF" + struct.pack("<I", len(body)) + body


def extended(xmp=None):
    flags = 4 if xmp is not None else 0
    chunks = [chunk(b"VP8X", bytes([flags, 0, 0, 0, 2, 0, 0, 1, 0, 0])), SIMPLE[12:]]
    if xmp is not None:
        chunks.append(chunk(b"XMP ", xmp))
    return webp(*chunks)


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=30)


def icc_profile():
    payload = "Synthetic Profile".encode("utf-16-be")
    tag = b"desc" + struct.pack(">II", 156, 28 + len(payload)) + b"mluc" + struct.pack(">III", 0, 1, 12)
    tag += b"enUS" + struct.pack(">II", len(payload), 28) + payload
    header = bytearray(128)
    header[4:8] = b"test"
    header[8:12] = b"\x04\x30\0\0"
    header[12:24] = b"mntrRGB XYZ "
    struct.pack_into(">6H", header, 24, 2026, 12, 1, 13, 14, 15)
    header[36:44] = b"acspAPPL"
    struct.pack_into(">I", header, 128 - 64, 0)
    table = struct.pack(">I", 1) + tag[:4] + struct.pack(">II", 144, len(tag) - 12)
    profile = header + table + tag[12:]
    struct.pack_into(">I", profile, 0, len(profile))
    return bytes(profile)


def png_chunk(kind, payload):
    body = kind + payload
    return struct.pack(">I", len(payload)) + body + struct.pack(">I", zlib.crc32(body) & 0xffffffff)


class WebPPacketCopy(unittest.TestCase):
    def test_copy_xmp_from_standalone_sidecar(self):
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / "source.xmp"
            target = Path(folder) / "target.webp"
            expected = Path(folder) / "expected.webp"
            packet = (b"<?xpacket begin='\xef\xbb\xbf'?>"
                      b"<x:xmpmeta xmlns:x='adobe:ns:meta/'>"
                      b"<rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'>"
                      b"<rdf:Description rdf:about='' xmlns:dc='http://purl.org/dc/elements/1.1/'>"
                      b"<dc:title><rdf:Alt><rdf:li xml:lang='x-default'>Sidecar title</rdf:li>"
                      b"</rdf:Alt></dc:title></rdf:Description></rdf:RDF></x:xmpmeta>"
                      b"<?xpacket end='w'?>")
            source.write_bytes(packet)
            target.write_bytes(extended())
            expected.write_bytes(extended())
            args = ("-overwrite_original", "-TagsFromFile", source, "-XMP")
            actual_result = run(EXE, *args, target)
            oracle_result = run(ORACLE, *args, expected)
            self.assertEqual((actual_result.returncode, actual_result.stdout, actual_result.stderr),
                             (oracle_result.returncode, oracle_result.stdout, oracle_result.stderr))
            actual = run(EXE, "-s", "-G1", "-Title", target)
            reference = run(ORACLE, "-s", "-G1", "-Title", expected)
            self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                             (reference.returncode, reference.stdout, reference.stderr))

    def test_copy_exif_xmp_and_icc_from_png_or_jpeg(self):
        with tempfile.TemporaryDirectory() as folder:
            for selector, tag, source_suffix in (("-EXIF", "-Make", "jpg"),
                                                  ("-XMP", "-Title", "jpg"),
                                                  ("-ICC_Profile", "-ProfileDescription", "png")):
                with self.subTest(selector=selector):
                    source = Path(folder) / f"source-{selector[1:]}.{source_suffix}"
                    target = Path(folder) / f"target-{selector[1:]}.webp"
                    expected = Path(folder) / f"expected-{selector[1:]}.webp"
                    if selector == "-ICC_Profile":
                        ihdr = struct.pack(">IIBBBBB", 3, 2, 8, 2, 0, 0, 0)
                        profile = icc_profile()
                        source.write_bytes(b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", ihdr) +
                                           png_chunk(b"iCCP", b"test\0\0" + zlib.compress(profile)) +
                                           png_chunk(b"IDAT", zlib.compress((b"\0" + b"\0\0\0" * 3) * 2)) +
                                           png_chunk(b"IEND", b""))
                    else:
                        source.write_bytes(JPEG)
                        assignment = "-Make=Copied camera" if selector == "-EXIF" else "-XMP-dc:Title=Copied title"
                        setup = run(ORACLE, "-overwrite_original", assignment, source)
                        self.assertEqual(setup.returncode, 0, setup.stderr)
                    target.write_bytes(extended())
                    expected.write_bytes(extended())
                    args = ("-overwrite_original", "-TagsFromFile", source, selector)
                    actual_result = run(EXE, *args, target)
                    oracle_result = run(ORACLE, *args, expected)
                    self.assertEqual((actual_result.returncode, actual_result.stdout, actual_result.stderr),
                                     (oracle_result.returncode, oracle_result.stdout, oracle_result.stderr))
                    actual = run(EXE, "-s", "-a", "-G1", tag, target)
                    reference = run(ORACLE, "-s", "-a", "-G1", tag, expected)
                    self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                                     (reference.returncode, reference.stdout, reference.stderr))
                    self.assertEqual(actual.returncode, 0, actual.stderr)

    def test_copy_xmp_to_extended_webp_and_replace_existing_packet(self):
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / "source.jpg"
            source.write_bytes(JPEG)
            setup = run(ORACLE, "-overwrite_original", "-XMP-dc:Title=Copied title", source)
            self.assertEqual(setup.returncode, 0, setup.stderr)
            old = b"<x:xmpmeta xmlns:x='adobe:ns:meta/'><rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'><rdf:Description rdf:about=''><dc:title xmlns:dc='http://purl.org/dc/elements/1.1/'><rdf:Alt><rdf:li xml:lang='x-default'>Old</rdf:li></rdf:Alt></dc:title></rdf:Description></rdf:RDF></x:xmpmeta>"
            target = Path(folder) / "target.webp"
            target.write_bytes(extended(old))
            expected = Path(folder) / "expected.webp"
            expected.write_bytes(extended(old))
            args = ("-overwrite_original", "-TagsFromFile", source, "-XMP",)
            actual_result = run(EXE, *args, target)
            oracle_result = run(ORACLE, *args, expected)
            self.assertEqual((actual_result.returncode, actual_result.stdout, actual_result.stderr),
                             (oracle_result.returncode, oracle_result.stdout, oracle_result.stderr))
            flags = ("-s", "-a", "-G1", "-Title", "-WebP_Flags")
            actual = run(EXE, *flags, target)
            reference = run(ORACLE, *flags, expected)
            self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                             (reference.returncode, reference.stdout, reference.stderr))
            data = target.read_bytes()
            self.assertEqual(data[4:8], struct.pack("<I", len(data) - 8))
            self.assertTrue(data[20] & 4)
            self.assertEqual(data[30:30 + len(SIMPLE[12:])], SIMPLE[12:])
            self.assertEqual(Path(str(target) + "_original").exists(), False)

    def test_malformed_source_and_destination_are_not_written(self):
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / "bad.jpg"
            target = Path(folder) / "target.webp"
            source.write_bytes(JPEG[:20])
            original = extended()
            target.write_bytes(original)
            result = run(EXE, "-overwrite_original", "-TagsFromFile", source, "-XMP", target)
            reference = run(ORACLE, "-overwrite_original", "-TagsFromFile", source, "-XMP", target)
            self.assertEqual((result.returncode, result.stdout, result.stderr),
                             (reference.returncode, reference.stdout, reference.stderr))
            self.assertEqual(target.read_bytes(), original)
            self.assertEqual(source.read_bytes(), JPEG[:20])
            source.write_bytes(JPEG)
            setup = run(ORACLE, "-overwrite_original", "-XMP-dc:Title=Available", source)
            self.assertEqual(setup.returncode, 0, setup.stderr)
            broken = bytearray(original)
            broken[4:8] = struct.pack("<I", len(broken) + 1)
            target.write_bytes(broken)
            result = run(EXE, "-overwrite_original", "-TagsFromFile", source, "-XMP", target)
            self.assertEqual(result.returncode, 1)
            self.assertEqual(target.read_bytes(), broken)


if __name__ == "__main__":
    unittest.main()
