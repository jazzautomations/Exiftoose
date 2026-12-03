"""Smoke tests for the experimental native format probe.

Run: python3 tests/test_probe.py ./build/exiftoose
No third-party dependencies. Synthetic headers are not valid complete images.
"""
import hashlib
import pathlib
import subprocess
import sys
import tempfile
import unittest

EXE = str(pathlib.Path(sys.argv.pop(1)).resolve()) if len(sys.argv) > 1 else "./build/exiftoose"


class ProbeTests(unittest.TestCase):
    def test_signatures_and_input_preservation(self):
        cases = [
            (b"\xff\xd8\xff", "JPEG"),
            (b"\x89PNG\r\n\x1a\n", "PNG"),
            (b"GIF87a", "GIF"),
            (b"GIF89a", "GIF"),
            (b"II\x2a\x00", "TIFF"),
            (b"MM\x00\x2a", "TIFF"),
            (b"", "UNKNOWN"),
            (b"\xff\xd8", "UNKNOWN"),
            (b"\x89PNG\r\n\x1a", "UNKNOWN"),
            (b"GIF89", "UNKNOWN"),
            (b"II\x2a", "UNKNOWN"),
            (b"RIFF\x04\x00\x00\x00WEBP", "WEBP"),
            (b"RIFF\x04\x00\x00\x00WAVE", "WAV"),
            (b"RIFF\x04\x00\x00\x00WAV", "UNKNOWN"),
            (b"not a recognized signature", "UNKNOWN"),
        ]
        with tempfile.TemporaryDirectory() as d:
            for index, (data, expected) in enumerate(cases):
                with self.subTest(index=index, expected=expected):
                    path = pathlib.Path(d) / f"{index}.bin"
                    path.write_bytes(data)
                    before = hashlib.sha256(data).digest()
                    p = subprocess.run(
                        [EXE, "--probe", str(path)], capture_output=True,
                        text=True, timeout=5, check=False,
                    )
                    self.assertEqual(p.returncode, 0, p.stderr)
                    self.assertEqual(p.stdout.strip(), expected)
                    self.assertEqual(p.stderr, "")
                    self.assertEqual(hashlib.sha256(path.read_bytes()).digest(), before)

    def test_bad_arguments(self):
        p = subprocess.run([EXE], capture_output=True, timeout=5)
        self.assertEqual(p.returncode, 2)
        self.assertEqual(p.stdout, b"")

    def test_missing_file(self):
        with tempfile.TemporaryDirectory() as d:
            p = subprocess.run(
                [EXE, "--probe", str(pathlib.Path(d) / "missing")],
                capture_output=True, timeout=5,
            )
            self.assertEqual(p.returncode, 1)
            self.assertEqual(p.stdout, b"")


if __name__ == "__main__":
    unittest.main()
