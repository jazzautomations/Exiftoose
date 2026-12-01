# Exiftoose

An experimental reimplementation of ExifTool in the Goose programming language, developed by Jazz Automations. The goal is full practical compatibility with ExifTool, with a focus on performance, memory efficiency, portability and compact output for AI agents.

## Status

Project initialization. No working parser or benchmark results are published yet. Performance improvements are hypotheses, not measured claims.

## Roadmap

- Implement read-only metadata extraction for JPEG/EXIF/TIFF, PNG, GIF and XMP, then extend format coverage.
- Match ExifTool's CLI, tag names, values, warnings, exit codes and JSON output through differential tests.
- Add remaining media and document formats, maker notes, and metadata editing with explicit write operations and compatibility tests.
- Provide an opt-in compact agent output mode without changing compatibility defaults.
- Test malformed inputs, bounds checks, resource limits and evidence preservation.
- Publish reproducible benchmarks and compatibility results in this repository.

## Benchmark methodology

Compare the same corpus and equivalent operations against a pinned ExifTool release. Record versions, CPU, OS, file counts, bytes processed, elapsed time, peak resident memory, output size and correctness. Include warm and cold runs, individual files and batch processing. Report medians and variation across repeated runs. Validate equivalent metadata extraction before comparing speed. Measure agent output size separately from parsing performance. Use redistributable fixtures and record their hashes.

## References

- [ExifTool](https://exiftool.org/)
- [ExifTool source](https://github.com/exiftool/exiftool)

This project is independent of ExifTool. Compatibility and performance claims will require verification.
