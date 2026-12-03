"""Oracle-backed field writes with untouched XML and image byte checks."""
import json
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest
import zlib

from test_exif_write import EXE, png_chunk, png_chunks, png_fixture
ORACLE = os.environ.get("EXIFTOOL", "exiftool")
JPEG = (Path(__file__).parent / "fixtures" / "gray-3x2.jpg").read_bytes()
JPEG_ID = b"http://ns.adobe.com/xap/1.0/\0"
PNG_ID = b"XML:com.adobe.xmp\0"
XML = b"""<?xpacket begin='' id='example'?>
<x:xmpmeta xmlns:x="adobe:ns:meta/">
 <r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
  <r:Description xmlns:d="http://purl.org/dc/elements/1.1/"
                 a:Label="Original" xmlns:a="http://ns.adobe.com/xap/1.0/"
                 xmlns:odd="urn:example:unknown" odd:note="keep &amp; inspect" r:about="">
   <!-- retained formatting -->
   <odd:record r:parseType="Resource"><odd:item r:resource="urn:keep"/></odd:record>
   <d:title><r:Alt><r:li xml:lang="x-default">Old</r:li><r:li xml:lang="fr-FR">Bonjour</r:li></r:Alt></d:title>
   <d:subject><r:Bag><r:li>Previous</r:li></r:Bag></d:subject>
  </r:Description>
 </r:RDF>
</x:xmpmeta>
<?xpacket end='w'?>"""


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=20)


def jpeg_xmp(packet):
    return JPEG[:2] + b"\xff\xe1" + struct.pack(">H", 2 + len(JPEG_ID) + len(packet)) + JPEG_ID + packet + JPEG[2:]


def png_xmp(packet, compressed=False):
    body = b"\x01\0\0\0" + zlib.compress(packet) if compressed else b"\0\0\0\0" + packet
    return png_fixture(png_chunk(b"iTXt", PNG_ID + body))


class XmpFieldWriter(unittest.TestCase):
    def compare_tags(self, native, reference, tags):
        flags = ("-s", "-a", "-G1", *tags)
        actual = run(ORACLE, *flags, native)
        expected = run(ORACLE, *flags, reference)
        self.assertEqual(actual.returncode, 0, actual.stderr)
        self.assertEqual(actual.stdout, expected.stdout)

    def test_create_and_remove_fields_from_jpeg_and_png(self):
        for suffix, original in (("jpg", JPEG), ("png", png_fixture())):
            with self.subTest(suffix=suffix), tempfile.TemporaryDirectory() as folder:
                paths = [Path(folder) / f"{name}.{suffix}" for name in ("native", "reference")]
                for path in paths:
                    path.write_bytes(original)
                for options in (("-XMP-dc:Subject=Sul", "-XMP-dc:Subject=Norte", "-XMP:Title=Olá & <luz>",
                                 "-XMP-dc:Title-pt-BR=Brasil", "-XMP-xmp:Rating=4"),
                                ("-XMP-dc:Title=", "-XMP-dc:Subject=", "-XMP-xmp:Rating=")):
                    native, reference = [run(tool, *options, file) for tool, file in zip((EXE, ORACLE), paths)]
                    self.assertEqual((native.returncode, native.stdout, native.stderr),
                                     (reference.returncode, reference.stdout, reference.stderr))
                    self.compare_tags(*paths, ("-Title", "-Title-pt-BR", "-Subject", "-Rating"))
                self.assertEqual(paths[0].read_bytes(), original)
                self.assertEqual(Path(str(paths[0]) + "_original").read_bytes(), original)

    def test_targeted_edits_preserve_unknown_xml_and_localized_values(self):
        for suffix, input_ in (("xmp", XML), ("jpg", jpeg_xmp(XML)), ("png", png_xmp(XML, compressed=True))):
            with self.subTest(suffix=suffix), tempfile.TemporaryDirectory() as folder:
                paths = [Path(folder) / f"{name}.{suffix}" for name in ("native", "reference")]
                for path in paths:
                    path.write_bytes(input_)
                    os.utime(path, (1600000000, 1600000000))
                args = ("-P", "-XMP-xmp:Label=New & brighter", "-XMP-dc:Title-x-default=New",
                        "-XMP-dc:Title-pt-BR=À vista", "-XMP-dc:Subject=One",
                        "-XMP-dc:Subject=Two", "-XMP-photoshop:City=São Paulo",
                        "-XMP:CreateDate=2026:12:02 09:08:07Z")
                native, reference = [run(tool, *args, file) for tool, file in zip((EXE, ORACLE), paths)]
                self.assertEqual(native.returncode, 0, native.stderr)
                self.assertEqual(reference.returncode, 0, reference.stderr)
                self.assertEqual(native.stdout, reference.stdout)
                self.compare_tags(*paths, ("-Label", "-Title", "-Title-fr-FR", "-Title-pt-BR",
                                           "-Subject", "-City", "-CreateDate"))
                new_data = paths[0].read_bytes()
                if suffix == "png":
                    packet = run(EXE, "-b", "-XMP", paths[0]).stdout
                    keep = lambda data: [c for k, c in png_chunks(data) if k != b"iTXt"]
                    self.assertEqual(keep(input_), keep(new_data))
                elif suffix == "jpg":
                    start = new_data.index(JPEG_ID) - 4
                    end = start + 2 + struct.unpack_from(">H", new_data, start + 2)[0]
                    self.assertEqual(new_data[:start] + new_data[end:], JPEG)
                    packet = new_data[start + 4 + len(JPEG_ID):end]
                else:
                    packet = new_data
                self.assertIn(b'odd:note="keep &amp; inspect"', packet)
                self.assertIn(b"<!-- retained formatting -->", packet)
                self.assertIn(b'<odd:record r:parseType="Resource"><odd:item r:resource="urn:keep"/></odd:record>', packet)
                self.assertIn(b'<r:li xml:lang="fr-FR">Bonjour</r:li>', packet)
                self.assertIn(b"<?xpacket end='w'?>", packet)
                self.assertEqual(paths[0].stat().st_mtime, 1600000000)
                self.assertEqual(Path(str(paths[0]) + "_original").read_bytes(), input_)

    def test_malformed_or_unsafe_xml_leaves_original_intact(self):
        invalid = (b"<a><b></a>", b'<?xml version="1.0" encoding="iso-8859-1"?>' + XML.split(b"?>", 1)[1], b'<!DOCTYPE a [<!ENTITY b "unsafe">]><a>&b;</a>',
                   XML.replace(b'a:Label="Original"', b'a:Label="One" a:Label="Two"'))
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "unsafe.jpg"
            for payload in invalid:
                original = jpeg_xmp(payload)
                path.write_bytes(original)
                result = run(EXE, "-XMP:Label=Replacement", path)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertEqual(path.read_bytes(), original)
                self.assertFalse(Path(str(path) + "_original").exists())

    def test_list_append_and_remove_match_oracle(self):
        packet = b"<x:xmpmeta xmlns:x='adobe:ns:meta/'><rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'><rdf:Description rdf:about=''><dc:subject xmlns:dc='http://purl.org/dc/elements/1.1/'><rdf:Bag><rdf:li>red</rdf:li><rdf:li>blue</rdf:li></rdf:Bag></dc:subject></rdf:Description></rdf:RDF></x:xmpmeta>"
        with tempfile.TemporaryDirectory() as folder:
            paths = [Path(folder) / f"{name}.xmp" for name in ("native", "reference")]
            for path in paths:
                path.write_bytes(packet)
            for assignment in ("-XMP-dc:Subject+=green", "-XMP-dc:Subject-=red"):
                native, reference = [run(tool, assignment, path)
                                     for tool, path in zip((EXE, ORACLE), paths)]
                self.assertEqual((native.returncode, native.stdout, native.stderr),
                                 (reference.returncode, reference.stdout, reference.stderr))
                self.compare_tags(*paths, ("-Subject",))

    def test_write_list_separator_matches_oracle(self):
        cases = (
            ("-XMP-dc:Subject=Água|vento", "-sep", "|", "-XMP-dc:Title=a|b"),
            ("-sep", " | ", "-XMP-dc:Subject= red| blue  | green "),
            ("-sep", " ", "-XMP-dc:Subject=red\tblue  green"),
            ("-sep", "|", "-XMP-dc:Subject=a|b", "-separator", ";", "-XMP-dc:Subject=c;;d;"),
            ("-sep", "", "-XMP-dc:Subject=ab"),
            ("-sep", "", "-XMP-dc:Subject=é漢"),
            ("-sep", " \t", "-XMP-dc:Subject=a\t\tb"),
            ("-sep", r"\n", r"-XMP-dc:Subject=red\nblue"),
            ("-sep", "|", "-XMP-dc:Subject=a|a|b|c"),
            ("-sep", "|", "-XMP-dc:Subject-=a|c", "-XMP-dc:Subject+=x|y|z"),
            ("-sep", "|", "-XMP-dc:Subject-=absent|missing"),
            ("-sep", "|", "-XMP-dc:Subject=|"),
            ("-sep", "|", "-XMP-dc:Subject="),
        )
        with tempfile.TemporaryDirectory() as folder:
            paths = [Path(folder) / f"{name}.jpg" for name in ("native", "reference")]
            original = jpeg_xmp(XML)
            for path in paths:
                path.write_bytes(original)
            for args in cases:
                with self.subTest(args=args):
                    before = paths[0].read_bytes()
                    native, reference = [run(tool, *args, path)
                                         for tool, path in zip((EXE, ORACLE), paths)]
                    self.assertEqual((native.returncode, native.stdout, native.stderr),
                                     (reference.returncode, reference.stdout, reference.stderr))
                    values = []
                    for path in paths:
                        result = run(ORACLE, "-j", "-XMP-dc:Subject", "-XMP-dc:Title", path)
                        self.assertEqual((result.returncode, result.stderr), (0, b""))
                        value = json.loads(result.stdout)[0]
                        del value["SourceFile"]
                        values.append(value)
                    self.assertEqual(*values)
                    if "-XMP-dc:Subject-=absent|missing" in args:
                        self.assertEqual(paths[0].read_bytes(), before)
                    data = paths[0].read_bytes()
                    start = data.index(JPEG_ID) - 4
                    end = start + 2 + struct.unpack_from(">H", data, start + 2)[0]
                    self.assertEqual(data[:start] + data[end:], JPEG)
            self.assertEqual(Path(str(paths[0]) + "_original").read_bytes(), original)

    def test_invalid_list_separator_arguments_leave_file_intact(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "input.jpg"
            path.write_bytes(JPEG)
            result = run(EXE, "-XMP-dc:Subject=a|b", path, "-sep")
            self.assertEqual(result.returncode, 1)
            self.assertEqual(result.stderr, b"Expecting list item separator for -sep option\n")
            args = ("-sep", "|", "-XMP-dc:Subject+=", path)
            result, reference = run(EXE, *args), run(ORACLE, *args)
            self.assertEqual((result.returncode, result.stdout, result.stderr),
                             (reference.returncode, reference.stdout, reference.stderr))
            result = run(EXE, "-sep", "|", "-XMP-dc:Subject=" + "|".join(["a"] * 257), path)
            self.assertEqual(result.returncode, 2)
            self.assertEqual(path.read_bytes(), JPEG)
            self.assertFalse(Path(str(path) + "_original").exists())


if __name__ == "__main__":
    unittest.main()
