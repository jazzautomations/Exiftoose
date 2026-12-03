"""ID3v2.2 frame parsing compared with ExifTool 12.76."""
import os
import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

EXE = str(Path(sys.argv.pop(1)).resolve())
ORACLE = os.environ.get("EXIFTOOL", "exiftool")
REFERENCE = (Path(__file__).parent / "fixtures" / "audio-id3v23.mp3").read_bytes()


def frame(code, value):
    body = b"\x03" + value.encode()
    return code + bytes((0, 0, len(body))) + body


def make_mp3(frames):
    body = b"".join(frames)
    tag_size = bytes(((len(body) >> 21) & 0x7f, (len(body) >> 14) & 0x7f,
                      (len(body) >> 7) & 0x7f, len(body) & 0x7f))
    audio_start = 10 + ((REFERENCE[6] & 0x7f) << 21) + ((REFERENCE[7] & 0x7f) << 14) + ((REFERENCE[8] & 0x7f) << 7) + (REFERENCE[9] & 0x7f)
    return b"ID3\x02\x00\x00" + tag_size + body + REFERENCE[audio_start:]


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=20)


class ID3v22(unittest.TestCase):
    def test_text_frames_match_oracle(self):
        data = make_mp3((frame(b"TT2", "Title 2.2"), frame(b"TP1", "Érica"),
                         frame(b"TAL", "Album"), frame(b"TRK", "03/12"), frame(b"TYE", "1999")))
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "v22.mp3"
            path.write_bytes(data)
            flags = ("-G1", "-s", "-a", "-Title", "-Artist", "-Album", "-Track", "-Year")
            actual, expected = run(EXE, *flags, path), run(ORACLE, *flags, path)
            self.assertEqual((actual.returncode, actual.stdout, actual.stderr),
                             (expected.returncode, expected.stdout, expected.stderr))
            numeric = run(EXE, "-j", "-n", "-Title", "-Artist", "-Album", "-Track", "-Year", path)
            reference = run(ORACLE, "-j", "-n", "-Title", "-Artist", "-Album", "-Track", "-Year", path)
            self.assertEqual(numeric.returncode, reference.returncode)
            self.assertEqual(json.loads(numeric.stdout), json.loads(reference.stdout))
            self.assertEqual(path.read_bytes(), data)

    def test_truncated_frame_rejected(self):
        valid = make_mp3((frame(b"TT2", "Title"),))
        malformed = valid[:10] + b"TT2\0\0\x20\x03short" + valid[10 + 10 + 6:]
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "bad.mp3"
            path.write_bytes(malformed)
            result = run(EXE, "-j", path)
            reference = run(ORACLE, "-j", path)
            self.assertEqual(result.returncode, reference.returncode)
            self.assertEqual(path.read_bytes(), malformed)


if __name__ == "__main__":
    unittest.main()
