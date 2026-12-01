# Verification plan

## Gates
1. Compiler check and native debug/release builds with a pinned Goose revision.
2. Reader unit tests: endian reads, empty data, boundary values, offset overflow, truncated ranges.
3. Deterministic generated fixtures: JPEG/EXIF little and big endian, nested IFDs, PNG/GIF, Unicode, rational values, missing/duplicate tags.
4. Differential tests: same fixtures and CLI switches against pinned ExifTool. Preserve expected/actual stdout, stderr and exit status. Compare tag values, groups, array order and type; review differences rather than normalizing them away.
5. Robustness: invalid lengths, cyclic references, truncated metadata, malformed XML, excessive nesting and oversized decoded data. Enforce time/memory limits, explicit errors, and no input mutation. Run debug and release, plus sanitizer-compatible native builds where supported.
6. Writer tests (when implemented): use copies only; compare before/after tags, untouched image/audio payload, unrelated metadata, backups, failure recovery and cross-tool readability.
7. CI: Linux x86-64 first, then macOS/Windows and ARM64 if the pinned toolchain supports them. Run the corpus on every change. Do not report passing until logs exist.

## Corpus policy
Use synthetic files first. For public fixtures, record source, permission/license, hash, file type, expected features and provenance. Do not commit real private images or personal metadata. Upstream test fixtures may be used only after licensing review. A test run must be deterministic and offline after dependencies are installed.

## Success criteria
No unexpected crashes, hangs or mutations on supported read operations; no unexplained mismatches for the declared compatibility scope; unsupported operations explicit. Track passed cases, failed cases and uncovered features separately. A benchmark result is eligible only if the corresponding correctness check passes.

## Initial harness
The benchmark/test runner can be Python or shell tooling; the product parser and CLI must be Goose. Pin Python/tool versions as necessary. The oracle is never a production runtime dependency.
