# Implementation specification and upstream study

Status: design, not implemented. Reviewed 2026-12-01. The project aims at full practical CLI compatibility with ExifTool, including supported write operations, not merely EXIF extraction. The existing probe recognizes signatures only.

## 1. Authority and source map

Use a versioned reference set: public file-format standards determine structural validity; a pinned ExifTool executable determines CLI behavior; Goose's pinned compiler and library determine implementation constraints. If these disagree, preserve the evidence, record the divergence and decide explicitly. Never infer support from a filename or tag table alone.

| Area | Primary source | What to derive |
|---|---|---|
| Goose memory model | https://aardappel.github.io/goose/docs/reference.html | Ownership, dynamic value layout, lifetime and copy costs |
| Goose language specification | https://aardappel.github.io/goose/docs/goose_spec.html | Arithmetic, bounds, reference and worker guarantees |
| Goose binary/OS modules | https://aardappel.github.io/goose/docs/stdlib.html | Exact read APIs, failure semantics and byte-order handling |
| Goose compiler/build | https://aardappel.github.io/goose/docs/command_line.html | Native build flags, toolchain and error behavior |
| ExifTool CLI | https://exiftool.org/exiftool_pod.html | Options, selection, formatting, warnings, batches and persistent mode |
| ExifTool API | https://www.exiftool.org/ExifTool.html | Extraction, conversion, grouping and write semantics |
| Tag names | https://exiftool.org/TagNames/ | Vocabulary, grouping, types, writable status |
| EXIF groups | https://exiftool.org/TagNames/EXIF.html | IFD and tag semantics |
| Exif standard | https://www.cipa.jp/e/std/std-sec.html | CIPA DC-008-Translation-2026, Exif 3.1, plus historical versions |
| XMP standards | https://developer.adobe.com/xmp/docs/xmp-specifications/ | Data model, schemas, embedding |
| Upstream test corpus | https://github.com/exiftool/exiftool/tree/master/t | Observable behavior; review rights before reuse |
| Camera samples | https://exiftool.org/sample_images.html | Broad device variation; check permissions before downloading/redistributing |
| Upstream FAQ | https://exiftool.org/faq.html | Edge cases and user-visible behavior |

Inspect upstream source modules by responsibility (main application, Image::ExifTool, format-specific modules, tag tables, writer modules and tests). Build a mapping of module to observable behavior and test coverage, not a line-by-line translation. Record pinned upstream commit and document revisions before implementation. This document is not an exhaustive audit of all modules. No upstream source or tables are imported here.

## 2. Goose-specific engineering

Compiler-managed data stacks and inline dynamic values are promising for per-file arenas of metadata, but virtual address reservation is not peak RSS. The parser must not rely on unchecked release arithmetic, implicit resource limits or assumptions about C interoperability.

- Use the binary module for foreign formats, not Goose's own serialization. Confirm exact signatures and behavior at the pinned revision with small compiled API probes.
- Design a reader around file-relative and container-relative bounded spans. Each checked read returns either a value or a structured error. Check offset against length before subtracting; check count against available bytes before multiplying. Use explicit checked casts.
- Compare windowed reads with bounded whole-file reads. Measure file bytes read, peak RSS, transient allocations/copying and end-to-end runtime. Do not retain whole input or output across a batch without a documented need.
- Keep immutable tag definitions separate from per-file metadata. Prefer contiguous typed records and stable numeric indices if the compiler supports the design; benchmark against simpler representations.
- Test variable-length byte values, text and list fields with actual Goose programs before committing to a record layout. Use explicit pools or separate tables if nested resizable values impose constraints.
- Use one native worker first; then evaluate isolated workers, deterministic aggregation and memory per worker. A faster parallel run is not a single-thread language comparison.
- Minimize FFI; any C code is outside the language's native memory safety claims. Document and audit any dependency, version and boundary. Do not promise 32-bit or static linkage until tested.
- Debug and optimized builds must pass the same fixture suite. Record the C compiler and generated-C build flags. Do not benchmark the unoptimized in-process runner as the release executable.

## 3. Internal contracts

These are conceptual interfaces, not verified Goose syntax.

Reader: source identity, total length, bounded subspan, unsigned/signed integer reads by byte order, exact byte read, diagnostic on failure. No write capability.

Container dispatcher: format candidate, confidence/validation state, metadata payload locations, media payload locations, warnings. The container parser does not convert semantic values.

Decoder: metadata records carrying group path, tag identifier, instance, declared type/count, raw value, source range, normalized value, display value and diagnostic status. Preserve rational numerator/denominator and text encoding information until output conversion; distinguish missing, unsupported, malformed and intentionally omitted. Duplicate instances must remain distinct internally. Do not use user-provided strings as code or commands.

Registry: documented tag identifier, group, type, cardinality, conversion, write eligibility and provenance. Version independently of parser releases; define collision policy. No copied third-party tables without review.

CLI renderer: upstream-compatible selection, formatting and errors by default. An opt-in agent schema may use smaller keys or explicit budgets; it cannot silently suppress requested information or masquerade as upstream JSON.

## 4. Format work packages and dependencies

| Work package | Read scope | Later write scope | Completion evidence |
|---|---|---|---|
| JPEG + classic TIFF | Marker boundaries, APP1 EXIF, IFD graph, byte order, types and core tags | Valid segment/IFD rebuild, untouched image payload | Synthetic endian fixtures and oracle parity |
| PNG/GIF/WebP | Chunk/block structure and applicable metadata payloads | Preserve unrelated chunks and media | Structural validation and cross-tool reread |
| XMP | Namespace-aware data model, arrays, structs, embedded packets | Preserve namespaces and unrelated properties | Independent expected values and oracle fixtures |
| IPTC/ICC | Dataset/profile semantics, container-specific placement | Rebuild with integrity checks | Multi-container tests |
| MakerNotes and RAW | Vendor/version variants, offsets, unknown data | Only after each variant has preservation tests | Licensed or synthetic per-variant corpus |
| BMFF/QuickTime/HEIF/AVIF | Box hierarchy, item and track metadata | Container-specific offsets and payload preservation | Large/fragmented files and oracle cases |
| PDF and other documents | Format-specific metadata and embedded structures | Explicit format-specific semantics | Independent validator and oracle comparison |
| Audio and remaining families | Tags, stream/container distinctions, embedded artwork | Preservation and supported tag edits | Inventory-based coverage matrix |

The matrix is illustrative, not the complete inventory. At the pinned upstream version, enumerate readable and writable file types and supported CLI features; every entry needs evidence or an explicit unsupported status. Extend to all upstream-supported families progressively.

## 5. First real parser milestone

Start with standard JPEG APP1 / classic TIFF EXIF and standalone classic TIFF. Exclude BigTIFF, MakerNotes, compressed metadata, and writing from the first gate; report those exclusions rather than calling them complete.

1. Pin and compile the existing probe. Record compiler version and SHA, C compiler, platform and ExifTool version. Fix API drift before writing another parser.
2. Add reusable reader and explicit format result (candidate, supported, malformed, unsupported). Check both byte orders and truncated input.
3. Implement JPEG segment enumeration and TIFF-relative decoding separately. Validate lengths and ranges before access. Bound directory traversal and report inconsistent references.
4. Decode a small documented set of core standard fields: orientation, dimensions, camera make/model, and timestamps. Preserve raw and converted values; distinguish image dimensions from EXIF dimensions.
5. Add grouped, numeric and human-rendered comparison modes. Only mark a field verified when all declared test cases pass.
6. Add support for nested IFDs, rational and text variants, unknown tags and duplicate groups in subsequent gates. Never mutate files in read mode.
7. Publish a benchmark only for the exact proven feature scope. A signature probe compared to full ExifTool extraction is invalid.

## 6. Writing is a distinct subsystem

Use explicit authorization to write and operate on temporary copies in tests. Plan and validate changes before serialization. Preserve unrelated bytes/metadata whenever the format permits, and document cases where exact byte preservation is impossible. Re-read and independently validate the output before committing a change; handle disk-full, interruption and replacement failure. Define backup, file permission, timestamp and symlink policy for compatibility. Do not claim forensic integrity for a file that was modified. ExifTool's write behavior differs by format; for example, PDF updates can be incremental and do not guarantee permanent removal of previous information.

## 7. Definition of done

A feature is verified only when the pinned native debug/release build passes deterministic unit tests, independent expected-value fixtures, upstream differential tests, malformed-file tests and read-only integrity checks. For writes, add independent structural validation and round-trip/preservation tests. Track every unsupported feature, mismatched tag and warning. A release must include exact dependency versions, commands, raw test outputs, corpus manifest, platform and known limitations. No performance target is a measured result until a reproducible experiment exists.

See TESTING.md and ../benchmarks/README.md for the test and benchmark plans. See AGENTS.md for repository development constraints.
