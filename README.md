# Exiftoose

An independent native reimplementation of ExifTool in the Goose programming language, developed by Jazz Automations. The long-term target is practical compatibility with ExifTool's reading, writing and CLI behavior.

## Current coverage

- Read selected standard EXIF fields in JPEG, classic TIFF and PNG, including orientation, dimensions, camera identification, timestamps, ISO, shutter speed, aperture, exposure compensation and focal length.
- Read EXIF GPS coordinates, altitude and UTC fix time, including calculated position and date-time fields.
- Read IPTC captions, keywords and credit in JPEG Photoshop resources, plus JFIF resolution and JPEG comments.
- Read selected ICC color-profile fields from standalone ICC and JPEG, PNG, TIFF and WebP.
- Read selected XMP properties from sidecars and JPEG, TIFF, PNG and WebP. This includes lists and language alternatives.
- Read PNG text, density and modification time, GIF comments and animation, WebP dimensions and embedded EXIF, and WAV audio and INFO metadata.
- Read PDF document properties, page count and XMP, including cross-reference streams, compressed objects and incremental updates.
- Read selected TIFF/EXIF metadata from DNG, CR2, NEF, NRW and ARW, including SubIFDs.
- Read Fujifilm RAF headers, selected sensor and crop metadata, and EXIF from embedded JPEG previews. Decode selected Fujifilm and Nikon MakerNotes.
- Read Olympus ORF and Panasonic/Leica RAW, RW2 and RWL. Extract selected sensor fields and Olympus/Panasonic MakerNotes.
- Read movie and track metadata from MP4, MOV and M4A, plus image dimensions and supported EXIF and XMP items from AVIF and HEIF.
- Read FLAC stream information and cover-art metadata, Vorbis comments from FLAC, Ogg and Opus, and selected ID3 and MPEG Layer III fields from MP3.
- Report format identifiers, filename extensions and MIME types.
- Output text or JSON for one file or a batch. Use `-G1` for grouped keys, `-a` for duplicate tags in text, `-n` for numeric values, and `-e` to omit calculated tags.
- Join metadata lists on read with `-sep STR`. Without it, JSON keeps list values as arrays.
- Extract selected metadata packets and embedded images with `-b`. Combine with `-j` to include the values in JSON.
- Scan directories for supported formats. Use `-r` for recursion, `-r.` to include dot directories, and `-ext` to select extensions.
- Add, update or remove JPEG comments and selected EXIF IFD0 tags, including Orientation, Make, Model, ImageDescription, Software, ModifyDate, Artist and Copyright. JPEG, classic TIFF and PNG support setting, growing and deleting several of these tags in one command. In PNG, use `-EXIF:Make=VALUE` to select EXIF and `-PNG:Make=VALUE` to select the native PNG field. The same command can edit both. Text values accept UTF-8. The default creates an `_original` backup and retains the first backup on subsequent updates. Use `-P` to preserve the modification time and `-overwrite_original` to skip backup creation.
- Create, update or remove selected XMP fields in sidecars, JPEG APP1 and PNG iTXt with `-XMP:TAG=VALUE` or a schema prefix. Writes support scalar values, repeated list values and language alternatives such as `-XMP-dc:Title-pt-BR=Olá`.
- Copy EXIF, XMP, ICC profiles and comments between JPEG and PNG files with explicit selectors after `-TagsFromFile`. Remove EXIF, XMP and ICC blocks individually or together.
- Copy selected EXIF IFD0 fields between JPEG and classic TIFF with `-TagsFromFile`, including direct redirection between supported fields. Other destination metadata stays in place.
- Use `-all=` on JPEG to strip application segments and comments before the first scan, as well as trailers after the end marker. It preserves Adobe APP14 by default. A group exclusion such as `--ICC_Profile:all` keeps the selected block.
- Add, replace or delete PNG comments with `-Comment=`. Remove EXIF, XMP, ICC or trailers individually, or use `-all=` for the PNG metadata groups handled by the writer.
- Identify JPEG, PNG, GIF classic TIFF, WebP, WAV, ICC, MP4/MOV, HEIF/AVIF, FLAC, Ogg, MP3 and PDF signatures with `--probe`.

See the [compatibility matrix](docs/COMPATIBILITY.md) for tested behavior and remaining coverage. Runtime and memory advantages are open questions until measured against equivalent extraction.

## Build and run

Install the [pinned Goose and test tools](docs/TOOLCHAIN.md). On Linux x86-64, run:

```sh
mkdir -p build
goose build -o build/exiftoose src/main.goose
./build/exiftoose -s -G1 -Orientation -Make -Model example.jpg
./build/exiftoose -j -G1 -XMP:all example.webp
./build/exiftoose -j -G1 -Duration -TrackID -Title example.mp4
./build/exiftoose -j -G1 -PDF:all -XMP:Title example.pdf
./build/exiftoose -j -G1 -n -GPSPosition -GPSDateTime -ExposureTime -FNumber example.jpg
./build/exiftoose -r -ext jpg -j -FileType -Orientation photos/
./build/exiftoose -b -PreviewImage camera.raf > preview.jpg
./build/exiftoose -j -G1 -b -EXIF -ICC_Profile example.jpg
./build/exiftoose '-Orientation#=3' disposable-copy.jpg
./build/exiftoose '-Comment=Example' disposable-copy.jpg
./build/exiftoose -TagsFromFile source.jpg -EXIF -ICC_Profile disposable-copy.jpg
./build/exiftoose -TagsFromFile source.png -EXIF -XMP -ICC_Profile disposable-copy.jpg
./build/exiftoose -TagsFromFile source.tif -IFD0:Make -Orientation# '-Artist<Copyright' disposable-copy.jpg
./build/exiftoose '-EXIF:all=' '-XMP:all=' disposable-copy.jpg
./build/exiftoose '-all=' --ICC_Profile:all disposable-copy.jpg
./build/exiftoose '-EXIF:all=' '-XMP:all=' disposable-copy.png
sh tests/verify.sh
```

The executable runs without ExifTool. The differential tests use ExifTool 12.76 as an oracle.

## Development

- [ExifTool source map and REA observations](docs/EXIFTOOL-OBSERVATIONS.md)
- [Architecture](docs/ARCHITECTURE.md) and [implementation specification](docs/IMPLEMENTATION-SPEC.md)
- [Acceptance tests](docs/ACCEPTANCE-TESTS.md) and [verification plan](docs/TESTING.md)
- [Benchmark protocol](benchmarks/README.md) and [agent instructions](AGENTS.md)

Review upstream licensing before importing code, tables or fixtures. Exiftoose's own license is pending a maintainer decision.
