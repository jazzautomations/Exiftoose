#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

goose=${GOOSE:-goose}
python=${PYTHON:-python3}
build_dir=${EXIFTOOSE_VERIFY_DIR:-build}
mkdir -p "$build_dir"

"$goose" version
"$goose" check src/main.goose
"$goose" build --debug --no-bce -o "$build_dir/exiftoose-debug" src/main.goose
"$goose" build -o "$build_dir/exiftoose" src/main.goose

for binary in "$build_dir/exiftoose-debug" "$build_dir/exiftoose"; do
    for suite in tests/test_*.py; do
        "$python" "$suite" "$binary"
    done
done
