# Tests

The initial smoke harness uses only the Python standard library and synthetic byte signatures. The probe is a draft, not a validated parser. It recognizes header signatures only, not file validity or metadata. The source and harness have not been built or executed against Goose in the authoring environment.

After installing a pinned Goose compiler, run from the repository root:

    goose version
    goose check src/main.goose
    goose build --debug -o build/exiftoose src/main.goose
    python3 tests/test_probe.py ./build/exiftoose
    goose build -o build/exiftoose src/main.goose
    python3 tests/test_probe.py ./build/exiftoose

Record the compiler and C compiler versions. The next test milestone is independent bounded TIFF/EXIF decoding and differential tests against the pinned upstream tool. See ../docs/TESTING.md.
