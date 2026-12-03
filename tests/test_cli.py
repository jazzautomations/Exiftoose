"""Differential CLI checks against synthetic or repository fixtures."""
import hashlib
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import unittest


EXE = os.environ.get("EXIFTOOSE")
if not EXE and len(sys.argv) > 1:
    EXE = sys.argv.pop(1)
if not EXE:
    EXE = str(Path(__file__).parents[1] / "build" / "exiftoose")
EXE = str(Path(EXE).resolve())
FIXTURES = Path(__file__).with_name("fixtures")
REFERENCE = os.environ.get("EXIFTOOL", "exiftool")


class DirectoryTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        for directory in ("images", "images/sub", "images/.hidden", "images/empty"):
            (self.root / directory).mkdir()
        self.paths = {
            "images/z.JPG": "gray-3x2.jpg",
            "images/a.gif": "rgba-3x2.gif",
            "images/new\nline.jpg": "gray-3x2.jpg",
            "images/.dot.jpg": "gray-3x2.jpg",
            "images/sub/nested.jpg": "gray-3x2.jpg",
            "images/.hidden/nested.gif": "rgba-3x2.gif",
            "images/z.JPG_original": "gray-3x2.jpg",
            "images/alternate.unknownextension": "gray-3x2.jpg",
        }
        for path, fixture in self.paths.items():
            (self.root / path).write_bytes((FIXTURES / fixture).read_bytes())
        (self.root / "images/photo-link.jpg").symlink_to("z.JPG")
        (self.root / "images/dir-link").symlink_to("sub", target_is_directory=True)

    def _run(self, exe, *args):
        return subprocess.run([exe, "-s", "-FileType", *args], cwd=self.root,
                              capture_output=True, timeout=5)

    def _hashes(self):
        return {path: hashlib.sha256((self.root / path).read_bytes()).digest()
                for path in self.paths}

    def _compare(self, *args):
        native = self._run(EXE, *args)
        oracle = self._run(REFERENCE, *args)
        self.assertEqual(native.returncode, oracle.returncode)
        self.assertEqual(native.stderr, oracle.stderr)
        self.assertEqual(native.stdout, oracle.stdout)

    def test_directory_order_output_and_counts(self):
        before = self._hashes()
        for args in (("images",), ("-r", "images"), ("-j", "-recurse.", "./images/"),
                     ("-r", "images", "missing"), ("-j", "images/empty")):
            with self.subTest(args=args):
                self._compare(*args)
        self.assertEqual(self._hashes(), before)

    def test_extension_and_ignore_rules(self):
        before = self._hashes()
        for args in (("-r", "-ext", ".JPG", "images"),
                     ("-r.", "--ext", "jpg", "-i", "HIDDEN", "images"),
                     ("-r", "-i", "SYMLINKS", "-i", "sub", "images"),
                     ("-j", "-ext", "*", "--ext", "GIF", "images"),
                     ("-extension+", "unknownextension", "images"),
                     ("-ext", "gif", "images/z.JPG"),
                     ("-ext", "jpg", "images/z.JPG", "images/a.gif"),
                     ("-ext", "png", "images"), ("-ext",)):
            with self.subTest(args=args):
                self._compare(*args)
        self.assertEqual(self._hashes(), before)

    def test_symbolic_link_cycle_is_skipped(self):
        path = self.root / "images/sub/cycle"
        path.symlink_to("..", target_is_directory=True)
        before = self._hashes()
        output = self._run(EXE, "-r", "images")
        self.assertEqual(output.returncode, 0)
        self.assertEqual(output.stderr, b"")
        self.assertIn(b"    4 directories scanned\n", output.stdout)
        self.assertIn(b"    7 image files read\n", output.stdout)
        self.assertNotIn(b"/cycle/", output.stdout)
        self.assertEqual(os.readlink(path), "..")
        self.assertEqual(self._hashes(), before)


class DuplicateTagTests(unittest.TestCase):
    def _compare(self, *args):
        native = subprocess.run([EXE, *args], capture_output=True, timeout=5)
        oracle = subprocess.run([REFERENCE, *args], capture_output=True, timeout=5)
        self.assertEqual(native.returncode, 0)
        self.assertEqual(native.returncode, oracle.returncode)
        self.assertEqual(native.stderr, oracle.stderr)
        self.assertEqual(native.stdout, oracle.stdout)

    def test_jpeg_comments_in_same_group(self):
        original = (FIXTURES / "gray-3x2.jpg").read_bytes()
        repeated = (original[:2] + b"\xff\xfe\x00\x07first\xff\xfe\x00\x08second" +
                    original[2:])
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "duplicate.jpg"
            path.write_bytes(repeated)
            for flags in (("-s",), ("-s", "-a"), ("-s", "-G1", "-duplicates"),
                          ("-j", "-a"), ("-j", "-G1", "-a")):
                with self.subTest(flags=flags):
                    self._compare(*flags, "-Comment", str(path))
            self.assertEqual(path.read_bytes(), repeated)

    def test_track_ids_from_distinct_groups(self):
        path = FIXTURES / "media-32x24.mp4"
        before = path.read_bytes()
        for flags in (("-s",), ("-s", "-a"), ("-s", "-G1", "-a"),
                      ("-j", "-a"), ("-j", "-G1"), ("-j", "-G1", "-a")):
            with self.subTest(flags=flags):
                self._compare(*flags, "-TrackID", str(path))
        self.assertEqual(path.read_bytes(), before)


class StayOpenTests(unittest.TestCase):
    def _readline(self, proc):
        ready, _, _ = select.select([proc.stdout], [], [], 5)
        self.assertTrue(ready, "persistent CLI did not flush its response")
        line = proc.stdout.readline()
        self.assertNotEqual(line, b"", "persistent CLI closed stdout early")
        return line

    def test_execute_and_execute_number_keep_process_open(self):
        jpeg = FIXTURES / "gray-3x2.jpg"
        gif = FIXTURES / "rgba-3x2.gif"
        proc = subprocess.Popen(
            [EXE, "-stay_open", "True", "-@", "-"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            bufsize=0,
        )
        try:
            proc.stdin.write(f"--probe\n{jpeg}\n-execute7\n".encode())
            proc.stdin.flush()
            self.assertEqual(self._readline(proc), b"JPEG\n")
            self.assertEqual(self._readline(proc), b"{ready7}\n")

            proc.stdin.write(f"--probe\n{gif}\n-execute\n".encode())
            proc.stdin.flush()
            self.assertEqual(self._readline(proc), b"GIF\n")
            self.assertEqual(self._readline(proc), b"{ready}\n")

            proc.stdin.write("-stay_open\nFalse\n".encode())
            proc.stdin.flush()
            proc.stdin.close()
            self.assertEqual(proc.wait(timeout=5), 0)
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()

    def test_protocol_against_reference(self):
        jpeg = FIXTURES / "gray-3x2.jpg"
        gif = FIXTURES / "rgba-3x2.gif"
        commands = (f"-s3\n-ImageWidth\n{jpeg}\n-execute42\n"
                    f"-s3\n-ImageHeight\n{gif}\n-execute\n-stay_open\nFalse\n").encode()
        reference = os.environ.get("EXIFTOOL", "exiftool")
        args = ["-stay_open", "True", "-@", "-"]
        native = subprocess.run([EXE, *args], input=commands, capture_output=True, timeout=10)
        oracle = subprocess.run([reference, *args], input=commands, capture_output=True, timeout=10)
        self.assertEqual(native.returncode, oracle.returncode)
        self.assertEqual(native.stdout, oracle.stdout)
        self.assertEqual(native.stderr, oracle.stderr)

    def test_one_shot_probe_still_works(self):
        jpeg = FIXTURES / "gray-3x2.jpg"
        result = subprocess.run([EXE, "--probe", str(jpeg)], text=True,
                                capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "JPEG\n")
        self.assertEqual(result.stderr, "")

    def test_false_runs_pending_arguments_without_ready_marker(self):
        jpeg = FIXTURES / "gray-3x2.jpg"
        proc = subprocess.Popen(
            [EXE, "-stay_open", "True", "-@", "-"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            bufsize=0,
        )
        try:
            proc.stdin.write(f"--probe\n{jpeg}\n-stay_open\nFalse\n".encode())
            proc.stdin.flush()
            proc.stdin.close()
            self.assertEqual(proc.stdout.readline(), b"JPEG\n")
            self.assertEqual(proc.wait(timeout=5), 0)
            self.assertEqual(proc.stdout.read(), b"")
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()


if __name__ == "__main__":
    unittest.main()
