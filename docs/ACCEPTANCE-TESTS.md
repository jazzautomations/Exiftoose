# Compatibility verification: executable acceptance plan

The matrix below describes acceptance targets. See [Compatibility](COMPATIBILITY.md) for coverage verified by the current tests and [Toolchain](TOOLCHAIN.md) for pinned versions. Use synthetic or permission-cleared fixtures. The production parser runs independently of the oracle.

## Fixture inventory

Record for each fixture: stable ID, relative path, SHA-256, generation script or permitted source, license/permissions, format, metadata features, expected behavior, relevant standard section and oracle version. Separate synthetic fixtures with independently calculated values from third-party samples. Never upload private photos or real identifying metadata.

Initial test IDs (planned):
- J01/J02: equivalent JPEG EXIF metadata in both TIFF byte orders.
- T01/T02: standalone TIFF in each byte order.
- T03: zero, one and multiple supported tag values; compare declared type and rendered form.
- T04: missing optional tags vs present empty values.
- T05: duplicate names in different groups; maintain separate instances.
- T06: rational values and text encodings, including non-ASCII synthetic text.
- J03: valid JPEG without EXIF; distinguish no metadata from unsupported format.
- R01: truncated input; return bounded error or documented partial result.
- R02: invalid offsets, lengths and references; no crashes or hangs.
- R03: unrelated segments/unknown tags; do not report invented values.
- B01: multiple files including unsupported and missing paths; compare exit and diagnostic behavior.
- W01 (future): explicit modification on disposable copies, independent validation and preservation of unrelated metadata.

## Oracle command matrix

Run each on the same supported fixture and preserve both raw outputs, stderr and exit status separately. Substitute the pinned executable and fixture path.

| Case | Reference invocation | Compare |
|---|---|---|
| Identity | `exiftool -ver` | Record reference version; do not require the candidate to report the same version |
| Names | `exiftool -s FILE` | Tag names and displayed values |
| Numeric | `exiftool -n -s FILE` | Numeric forms independent of display conversions |
| Groups | `exiftool -G1 -a -s FILE` | Grouped names and duplicates |
| JSON | `exiftool -j -G1 -a -s FILE` | Serialization, types and groups |
| Numeric JSON | `exiftool -j -G1 -a -s -n FILE` | Numeric and typed value behavior |
| Selected | `exiftool -j -n -Orientation -Make -Model FILE` | Selected-tag scope only |
| Batch | `exiftool -j -G1 -n FILE1 FILE2` | Per-file results, errors and ordering |

ExifTool may suppress or rename duplicate keys depending on options; verify the exact oracle behavior before implementing the renderer. Evaluate family-4 instance grouping when necessary. Keep diagnostics and formatting tests separate from normalized semantic comparison.

## Comparator rules

1. Parse JSON with duplicate-key detection; never silently keep the last value. Preserve the original output as an artifact.
2. Compare grouped keys, instances, values, types and array order. JSON object ordering is not semantic unless testing byte-level output.
3. Compare raw numeric and display values separately. Do not coerce every field to text, trim whitespace globally, or discard missing tags.
4. Maintain an explicit, versioned allowlist for intentionally volatile system fields and implementation identity. Use controlled timestamps, paths, locale and environment. Each exclusion must have a reason.
5. Distinguish unsupported features, expected differences, regressions and untested areas. Expected differences are not passing parity results.
6. Check SHA-256 of inputs before and after all read tests. Record process timeout, exit status, stdout and stderr separately.
7. For written copies, compare affected tags, unrelated tags and media payload integrity; do not expect two different valid encoders to generate identical whole-file bytes.

## CI and release gates

- Gate A: pin exact toolchain revisions and record installation/build instructions; compile debug and optimized native binaries.
- Gate B: run independent fixtures and malformed-file tests with process resource limits.
- Gate C: differential tests against pinned ExifTool, with machine-readable summary and full failed-case artifacts.
- Gate D: run correctness-qualified benchmarks; publish raw samples and environment manifest.
- Gate E: repeat for each additional OS/architecture before claiming support.

Candidate CI matrix: Linux x86-64 mandatory first; ARM64, macOS and Windows only after supported compiler builds are demonstrated. No CI badge or release claim until observed successful runs. A skipped test is not a pass.

## Coverage reporting

Track supported format, supported option, verified tag/group, extraction vs writing, passed/failed/unrun cases, known limitations, oracle commit and candidate commit. Report coverage denominator explicitly rather than one misleading global percentage. Generate the inventory from the pinned reference's documented formats and option lists; review licensing before copying any upstream data.

## Sources

- https://exiftool.org/exiftool_pod.html
- https://exiftool.org/faq.html
- https://exiftool.org/TagNames/
- https://exiftool.org/sample_images.html
- https://github.com/exiftool/exiftool/tree/master/t
- https://www.cipa.jp/e/std/std-sec.html
- https://aardappel.github.io/goose/docs/command_line.html
