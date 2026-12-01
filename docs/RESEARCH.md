# Research notes — 2026-12-01

## Goose: what matters for this project

Goose is a systems language that emits C and uses compiler-managed data stacks for dynamic values. Its design favors contiguous records, scope-based reclamation, checked references, and in-place construction. These are promising for parsing many variable-length metadata records. They do not prove an end-to-end advantage: disk I/O, decompression, text decoding, and formatting may dominate.

The official library documents binary, JSON, OS, regex, base64 and FFI modules. Start with binary and OS primitives; avoid FFI until a measured need justifies it. C dependencies are outside the language's memory-safety guarantees. Use explicitly checked arithmetic, resource budgets and error paths even when the compiler provides bounds checks. In particular, do not depend on debug-only overflow/cast checks for release correctness.

Use the native build for measurement, not the unoptimized in-process runner. Pin the compiler revision and C compiler; record the runtime version. Test Linux x86-64 first; add other OS/architecture combinations when tested. No 32-bit or static-linking promises before validation.

Primary sources:
- https://aardappel.github.io/goose/
- https://aardappel.github.io/goose/docs/index.html
- https://aardappel.github.io/goose/docs/stdlib.html
- https://aardappel.github.io/goose/docs/command_line.html
- https://github.com/aardappel/goose

## ExifTool: behavioral reference

ExifTool is a Perl CLI and library for metadata extraction and modification. Its responsibilities extend beyond EXIF: format detection, metadata containers (EXIF/TIFF, IPTC, XMP, ICC), maker-specific fields, embedded documents, computed tags, numeric and human-readable conversions, formatting and file operations. A JPEG parser is not an ExifTool replacement.

Read upstream CLI documentation, supported format table, tag definitions and verification tests; select a pinned release as the compatibility oracle. Pay attention to grouped tags, duplicate tag handling, unknown values, arrays, rational values, character encodings, timezone semantics, warnings, file system metadata, binary data and output typing. Upstream fast modes trade completeness for throughput; benchmark identical extraction scopes. Persistent operation is a separate workload from launching a process per file.

Original software is distributed under Perl's licensing terms (Artistic License or GPL); Goose is Apache-2.0. The project must review rights before importing code, tag tables or fixtures. Prefer original implementation from documented behavior and public standards. Do not assume permission to relicense upstream material. Exiftoose's own license is pending owner decision.

Primary sources:
- https://exiftool.org/
- https://exiftool.org/exiftool_pod.html
- https://exiftool.org/faq.html
- https://github.com/exiftool/exiftool
- https://github.com/exiftool/exiftool/tree/master/t
- https://github.com/exiftool/exiftool/blob/master/lib/Image/ExifTool.pod
- https://github.com/exiftool/exiftool/blob/master/LICENSE

Some official exiftool.org pages returned HTTP 403 during direct retrieval; the repository and indexed official documentation were available. The study is a starting point, not an exhaustive audit of every upstream module. No performance measurements yet.
