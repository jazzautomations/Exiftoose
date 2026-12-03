"""Additional GPS IFD fields: display/numeric values, endian and bad offsets."""
import json
import struct
import subprocess
import sys
import tempfile
from pathlib import Path
import unittest

EXE = str(Path(sys.argv.pop(1)).resolve())
ORACLE = "exiftool"
FIELDS = ("GPSStatus", "GPSMeasureMode", "GPSSatellites", "GPSDOP",
          "GPSMapDatum", "GPSHPositioningError")


def tiff(order="<", bad_dop=False):
    p = lambda fmt, *values: struct.pack(order + fmt, *values)
    gps = [
        (8, 2, 2, b"8\0"),
        (9, 2, 2, b"A\0"),
        (10, 2, 2, b"3\0"),
        (11, 5, 1, p("II", 3, 2)),
        (18, 2, 7, b"WGS-84\0"),
        (31, 5, 1, p("II", 7, 2)),
    ]
    root_offset = 8
    gps_offset = 26
    payload_offset = gps_offset + 2 + 12 * len(gps) + 4
    payload = bytearray()

    def directory(entries, start):
        result = bytearray(p("H", len(entries)))
        for tag, kind, count, data in entries:
            result.extend(p("HHI", tag, kind, count))
            if len(data) <= 4:
                result.extend(data.ljust(4, b"\0"))
            else:
                offset = 0xffffffff if bad_dop and tag == 11 else payload_offset + len(payload)
                result.extend(p("I", offset))
                payload.extend(data)
        result.extend(p("I", 0))
        return result

    header = (b"II" if order == "<" else b"MM") + p("HI", 42, root_offset)
    root = directory([(0x8825, 4, 1, p("I", gps_offset))], root_offset)
    gps_ifd = directory(gps, gps_offset)
    return header + root + gps_ifd + payload


def run(tool, *args):
    return subprocess.run([tool, *map(str, args)], capture_output=True, timeout=20)


class ExtendedGps(unittest.TestCase):
    def test_gps_extra_fields_match_display_numeric_and_json(self):
        for order in ("<", ">"):
            with self.subTest(order=order), tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / "gps.tif"
                path.write_bytes(tiff(order))
                tags = tuple(f"-{name}" for name in FIELDS)
                for flags in (("-s", "-G1"), ("-s", "-G1", "-n"), ("-j", "-G1")):
                    native = run(EXE, *flags, *tags, path)
                    oracle = run(ORACLE, *flags, *tags, path)
                    self.assertEqual((native.returncode, native.stderr),
                                     (oracle.returncode, oracle.stderr))
                    if "-j" in flags:
                        self.assertEqual(json.loads(native.stdout), json.loads(oracle.stdout))
                    else:
                        self.assertEqual(native.stdout, oracle.stdout)
                parsed = json.loads(run(EXE, "-j", "-G1", "-n", *tags, path).stdout)[0]
                self.assertEqual(parsed["GPS:GPSStatus"], "A")
                self.assertEqual(parsed["GPS:GPSMeasureMode"], "3")
                self.assertEqual(parsed["GPS:GPSDOP"], 1.5)
                self.assertEqual(parsed["GPS:GPSHPositioningError"], 3.5)

    def test_bad_external_rational_offset_is_bounded(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "bad.tif"
            path.write_bytes(tiff("<", bad_dop=True))
            native = run(EXE, "-j", "-G1", "-GPSDOP", path)
            self.assertIn(native.returncode, (0, 1))
            if native.returncode == 0:
                self.assertNotIn("GPS:GPSDOP", json.loads(native.stdout)[0])


if __name__ == "__main__":
    unittest.main()
