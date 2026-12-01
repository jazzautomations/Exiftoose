# Exiftoose

An experimental native reimplementation of ExifTool in the Goose programming language, developed by Jazz Automations.

## Goals

- Full practical compatibility with ExifTool, including reading and writing metadata.
- Measured improvements in throughput and peak resident memory, without sacrificing correctness.
- Portable native builds and an optional compact interface for AI agents.
- Safe, bounded parsing of untrusted files; evidence is never modified in read mode.

## Current status

**Research and initial prototype.** An experimental native format-signature probe is checked in, with synthetic smoke tests for JPEG, PNG, GIF and TIFF. It does not yet extract EXIF tags or validate complete files. Compilation and test execution have not yet been verified. No benchmark results or compatibility claims exist.

## Documentation

- [Research and upstream sources](docs/RESEARCH.md)
- [Architecture](docs/ARCHITECTURE.md)
- [Detailed implementation specification and source map](docs/IMPLEMENTATION-SPEC.md)
- [Acceptance tests, oracle commands and release gates](docs/ACCEPTANCE-TESTS.md)
- [Compatibility contract and matrix](docs/COMPATIBILITY.md)
- [Verification plan](docs/TESTING.md)
- [Smoke tests and build instructions](tests/README.md)
- [Benchmark protocol](benchmarks/README.md)
- [Instructions for coding agents](AGENTS.md)

## Try the draft

Install Goose and a C compiler from the official [Goose documentation](https://aardappel.github.io/goose/). Pin their versions before reporting results.

```sh
goose check src/main.goose
goose build -o build/exiftoose src/main.goose
./build/exiftoose --probe example.jpg
python3 tests/test_probe.py ./build/exiftoose
```

The probe reports a candidate format based on a few header bytes; this is not proof of format validity. Build and tests remain unverified.

## Roadmap

1. Pin the toolchain and reference ExifTool release; verify the build.
2. Implement bounded binary reads and JPEG APP1 / TIFF IFD metadata extraction with differential tests.
3. Expand EXIF, PNG, GIF, XMP, IPTC, ICC and maker-note coverage; implement CLI parity progressively.
4. Extend to audio, video, documents, RAW formats and other supported upstream families.
5. Implement explicitly requested metadata writes with preservation and round-trip verification.
6. Publish reproducible correctness, speed, RAM, output-size and portability results.

## References and licensing

Independent of [ExifTool](https://github.com/exiftool/exiftool) and [Goose](https://github.com/aardappel/goose). Review upstream licensing before importing code, tables or fixtures. The project's own license is pending a maintainer decision.

No speed or memory advantage is assumed before measurement.