# ExifTool 12.76 application observations

REA 6.8.0 ran the installed `/usr/bin/exiftool` against disposable 26-byte little-endian TIFF fixtures containing one IFD0 SHORT Orientation value, initially 6. The executable was a Perl script with SHA-256 `3a73ca38a112f2be23ee803df18b8670c3a50e0cde109ec9374ecf4f1778b886`.

| Scenario | Observed result | REA evidence |
| --- | --- | --- |
| `-j -G1 -n -Orientation read.tiff` | Status 0, JSON with numeric `IFD0:Orientation` equal to 6, unchanged input digest | `ev_748302bfe41cbacbb33f52aa588f82604b2e8b84908675a1abbc9b073da93239` |
| `-j -G1 -n -Orientation missing.tiff` | Status 1 and a file-not-found diagnostic | `ev_9de9d2ea190d6e6988db76fae08512dc2083263a786d6e37a2b9c0e9e213abf9` |
| `-Orientation#=3 write.tiff` | Status 0, one file updated, new input digest and a `write.tiff_original` copy matching the starting digest | `ev_b08aadee0c20d59a23ec0c79a3cef5cd42b7eebd33af83e05ab477f0f6e154cd` |

The original snapshots are in the local checkout's `build/rea` directory. These captures use a PTY and before/after filesystem observations. The Python tests run the commands with separate stdout and stderr and verify the relevant file contents. A separate pair of write calls changed the working Orientation twice while the first backup remained unchanged.

Independent Perl API probes inspected `%INC` after calling `ImageInfo` and `WriteInfo` on the same fixture type. Read loaded `Image/ExifTool.pm`, `Exif.pm` and `MakerNotes.pm`. Write also loaded `Writer.pl`, `WriteExif.pl`, `TagLookup.pm`, and other support modules. That shows which modules were loaded in those API calls. The task map below uses the installed Perl source for function responsibilities.

| Responsibility | Upstream source entry points |
| --- | --- |
| CLI options, text, JSON, files and batch coordination | [exiftool](https://github.com/exiftool/exiftool/blob/12.76/exiftool) |
| Detection, extraction, groups and values | [Image::ExifTool](https://github.com/exiftool/exiftool/blob/12.76/lib/Image/ExifTool.pm), including `GetFileType`, `ExtractInfo`, `GetInfo`, `ProcessJPEG` and `ProcessTIFF` |
| Tag schema, EXIF directories and value conversion | [Exif.pm](https://github.com/exiftool/exiftool/blob/12.76/lib/Image/ExifTool/Exif.pm), including `ProcessExif` |
| Write routing, tag lookup and rebuilding IFDs | [Writer.pl](https://github.com/exiftool/exiftool/blob/12.76/lib/Image/ExifTool/Writer.pl) and [WriteExif.pl](https://github.com/exiftool/exiftool/blob/12.76/lib/Image/ExifTool/WriteExif.pl) |

The byte layouts for new readers are defined by the [PNG specification](https://www.w3.org/TR/2025/REC-png-3-20250624/#eXIf), the [GIF89a specification](https://www.w3.org/Graphics/GIF/spec-gif89a.txt), and the [CIPA EXIF standards](https://www.cipa.jp/e/std/std-sec.html).

## Canon MakerNote FileNumber probe (12.76)

In the Canon MakerNote IFD, entry `0x0008` is `FileNumber`, declared `int32u` by the installed ExifTool 12.76 `Canon.pm`. A synthetic TIFF with value `12345678` produced `Canon:FileNumber` = `1234-5678` in grouped JSON and `12345678` with `-n`. The same fixture is generated in both TIFF byte orders by `tests/test_canon_file_number.py`; it also checks that extraction leaves the source bytes unchanged. The reader accepts only one unsigned LONG value and relies on the existing Canon recognition pair (`CanonImageType` and `CanonFirmwareVersion`) before emitting it. This does not cover Canon's many model-dependent CameraSettings/ShotInfo subdirectories.
