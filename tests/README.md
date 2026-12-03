# Tests

Run from the repository root with the versions in [Toolchain](../docs/TOOLCHAIN.md).

```sh
sh tests/verify.sh
```

Use `GOOSE`, `EXIFTOOL` or `PYTHON` to select executables. The verification script checks compilation and runs both test suites against debug and optimized binaries. The debug build keeps all compiler-generated bounds checks. The differential suite requires ExifTool 12.76 and compares selected fields against it and independently calculated values, including a write on a disposable copy. The runtime has no Perl or ExifTool dependency.
