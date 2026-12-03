"""WebP XMP field edits against ExifTool, including RIFF and VP8X integrity."""
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

EXE = str(Path(sys.argv.pop(1)).resolve())
ORACLE = os.environ.get("EXIFTOOL", "exiftool")
SIMPLE = (Path(__file__).parent / "fixtures" / "solid-lossless.webp").read_bytes()


def chunk(kind, data):
    return kind + struct.pack("<I", len(data)) + data + (b"\0" if len(data) & 1 else b"")


def webp(*chunks):
    body = b"WEBP" + b"".join(chunks)
    return b"RIFF" + struct.pack("<I", len(body)) + body


def fixture(with_xmp=False):
    # VP8X canvas is 3x2. Preserve the original VP8L image chunk exactly.
    chunks = [chunk(b"VP8X", b"\x00\0\0\0\x02\0\0\x01\0\0"), SIMPLE[12:]]
    if with_xmp:
        chunks.append(chunk(b"XMP ", b"<x:xmpmeta xmlns:x='adobe:ns:meta/'><rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'/></x:xmpmeta>"))
        chunks[0] = chunk(b"VP8X", b"\x04\0\0\0\x02\0\0\x01\0\0")
    return webp(*chunks)


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=30)


class WebPXmpWriter(unittest.TestCase):
    def test_create_update_and_remove_match_oracle_and_keep_image_chunks(self):
        original = fixture()
        with tempfile.TemporaryDirectory() as folder:
            paths = [Path(folder) / (name + ".webp") for name in ("native", "reference")]
            for path in paths:
                path.write_bytes(original)
            for args in (("-XMP-dc:Title=Olá", "-XMP-dc:Subject=Um", "-XMP-dc:Subject=Dois"),
                         ("-XMP-dc:Title=Atualizado",), ("-XMP-dc:Title=", "-XMP-dc:Subject=")):
                native, reference = [run(tool, "-overwrite_original", *args, path)
                                     for tool, path in zip((EXE, ORACLE), paths)]
                self.assertEqual((native.returncode, native.stdout, native.stderr),
                                 (reference.returncode, reference.stdout, reference.stderr))
                for path in paths:
                    read = run(ORACLE, "-s", "-a", "-G1", "-Title", "-Subject", "-WebP_Flags", path)
                    self.assertEqual(read.returncode, 0, read.stderr)
                self.assertEqual(run(EXE, "-s", "-a", "-G1", "-Title", "-Subject", "-WebP_Flags", paths[0]).stdout,
                                 run(ORACLE, "-s", "-a", "-G1", "-Title", "-Subject", "-WebP_Flags", paths[1]).stdout)
            final = paths[0].read_bytes()
            self.assertEqual(final, SIMPLE)
            chunks = final[12:]
            self.assertEqual(chunks, SIMPLE[12:])

    def test_existing_xmp_is_updated_and_malformed_riff_is_untouched(self):
        original = fixture(with_xmp=True)
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "source.webp"
            path.write_bytes(original)
            result = run(EXE, "-overwrite_original", "-XMP-dc:Title=Novo", path)
            self.assertEqual(result.returncode, 0, result.stderr)
            data = path.read_bytes()
            self.assertEqual(data[4:8], struct.pack("<I", len(data) - 8))
            self.assertTrue(data[20] & 4)
            self.assertEqual(data[12:20], original[12:20])
            bad = webp(chunk(b"VP8X", b"\0\0\0\0\x02\0\0\x01\0\0"),
                       chunk(b"XMP ", b"<bad>"), chunk(b"XMP ", b"<bad>"), SIMPLE[12:])
            path.write_bytes(bad)
            failed = run(EXE, "-XMP-dc:Title=Nope", path)
            self.assertEqual(failed.returncode, 1)
            self.assertEqual(path.read_bytes(), bad)


if __name__ == "__main__":
    unittest.main()
