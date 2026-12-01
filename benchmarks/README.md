# Benchmark protocol

No results yet. Do not publish speedup or memory-saving percentages until measured.

## Scenarios
- Single-file startup latency (small JPEG with EXIF).
- Large batches in one invocation (1,000 and 10,000+ redistributable mixed-size fixtures).
- Identical selected tags vs identical full metadata coverage.
- Large files where bytes read and seeking behavior matter.
- ExifTool default vs equivalent -fast modes, and persistent operation separately.
- Serial throughput first; parallel scaling separately with disclosed worker counts.
- Agent-mode output bytes and tokenizer counts, separately from compatibility-mode runtime.

## Procedure
Pin both tool versions, native optimized builds, host CPU/architecture, OS, RAM, storage and corpus SHA-256 manifest. Use the same file paths, flags, semantics and output destination. Check equivalent metadata first. Perform warmup and at least ten measured repetitions when practical; alternate execution order and report median, dispersion and outliers. Distinguish warm-cache and controlled cold-cache runs; do not label a run cold unless cache state is established. Capture peak resident set size (not virtual allocation), wall/user/system time, files/s, bytes/s and output bytes. Include startup and teardown; measure output formatting separately only as a labeled experiment. Preserve raw samples and failures.

## Reporting
Report both absolute measurements and ratios with exact commands and reproducible setup. Use baseline divided by candidate for speedup; percentage reduction in peak RSS = (baseline - candidate) / baseline * 100. Do not hide slower workloads. Record format coverage and matching tags adjacent to every published comparison.

Results directory and automation to be added once compiler and oracle revisions are pinned.
