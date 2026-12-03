# Architecture

## Invariants
- Parsing is read-only. Never mutate the input while extracting metadata.
- All input is untrusted; reject invalid ranges before reads, conversions and allocations.
- Maintain provenance: container, group, tag ID, and source offset where available. Preserve raw value separately from normalized and rendered forms.
- Unknown or unsupported is not equivalent to missing; report diagnostic status.
- Keep compatibility mode distinct from a versioned, opt-in compact agent mode.

## Layers
1. CLI: option parsing, selection, path traversal, batch processing and exit statuses.
2. Reader: bounded reads, file size, endian-aware integers, checked offset/length arithmetic, limits, diagnostics.
3. Detection: signature and structural validation; extensions are only hints.
4. Container parsers: JPEG markers, TIFF directories, PNG chunks, GIF blocks; later BMFF/QuickTime, RIFF, PDF and other families.
5. Metadata decoders: EXIF/TIFF, XMP, IPTC, ICC, maker notes, embedded metadata. Container dispatch and semantic decoding are separate.
6. Tag registry: format/group/tag key, type, cardinality, conversion rules, provenance and write support. Use original schema; record provenance and licensing for data sources.
7. Normalization: arrays, rationals, encodings, timestamps, computed values and display conversions.
8. Output: upstream-compatible human/JSON modes; opt-in agent mode with explicit truncation and stable diagnostics.
9. Writer (later): explicit write requests only, format-specific validation, atomic replacement where supported, backup policy, preservation of unrelated metadata, re-read verification.

## Memory and throughput
Keep each file's transient records in a bounded lifetime. Reuse per-worker resources only when safe; avoid retaining all records for a batch. Stream output where semantics permit. Use independent per-file workers with deterministic ordering only after serial parity. Limit nested structures, tag counts, decompression output, file bytes examined and diagnostic volume. Distinguish actual resident memory from virtual stack reservation.

## Layout
- src/ : native Goose CLI and library
- tests/ : synthetic corpus, differential and malformed input tests
- benchmarks/ : methodology, reproducible runners and raw results
- docs/ : research, compatibility matrix, architecture and roadmap

See [Compatibility](COMPATIBILITY.md) for the implemented modules and verified format and CLI scope.
