# Compatibility contract

Full practical ExifTool CLI compatibility is the long-term goal, not a current claim. Pin upstream release and define scope per release. Do not silently accept unimplemented switches. The native CLI must never delegate to ExifTool during benchmarks; ExifTool is a test oracle only.

## Initial contract

| Area | Candidate behavior | Status |
|---|---|---|
| CLI | -ver, help, single file, multiple files | Planned |
| Extraction | JPEG/TIFF EXIF tags, PNG/GIF headers | Planned |
| Selection | -TAG, -s, -n, -G1, -a | Planned |
| Serialization | -j including groups, arrays and numeric/display values | Planned |
| Directory | -r, -ext, ordering and errors | Planned |
| Additional metadata | XMP, IPTC, ICC and maker notes | Planned |
| Optimization | equivalent -fast modes, batch and persistent operation | Planned |
| Writing | tag edits, backups, copying and verification | Planned |
| Agent mode | separate versioned JSON schema, explicit omissions | Planned |

## Compatibility details
Test exit status, stdout, stderr, warnings, unsupported files and mixed batches. Compare numeric and display forms separately. Ignore only explicitly documented volatile or implementation identity fields; retain missing/extra tags as discrepancies. JSON object key order is not semantic, array order can be. Use grouped keys for duplicates where supported, and detect duplicate JSON keys rather than silently dropping them. Compare per-format behavior to an identical upstream invocation and preserve raw outputs for review. File paths, locale and file system metadata require controlled fixtures.

Extract the upstream readable/writable format inventories at the chosen release and maintain a checked-in coverage manifest. Mark each feature unsupported, experimental, partial, or verified; only verified entries count towards coverage. Do not imply full parity based on one passing fixture.
