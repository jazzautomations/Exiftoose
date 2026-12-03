# Verified Linux toolchain

| Dependency | Verified version |
| --- | --- |
| Goose | [v2026.3](https://github.com/aardappel/goose/releases/tag/v2026.3), runtime `4d3da949e563` |
| C compiler | GCC 13.3.0 |
| Platform | Linux x86-64 with glibc 2.39 |
| ExifTool oracle | [12.76](https://github.com/exiftool/exiftool/tree/12.76), Ubuntu package `libimage-exiftool-perl 12.76+dfsg-1` |
| Python test runner | 3.12.3 |
| XML and DEFLATE development libraries | Expat 2.6.1 and zlib 1.3 |

The official `goose-v2026.3-linux-x64.tar.gz` archive used in verification has SHA-256 `06ac30284338269d3996d457412bf4f2b47c1f9a5601de65b6317187fe78d5c9`. Extract it and add its directory to PATH or set `GOOSE` to the executable's absolute path. Set `EXIFTOOL` to a pinned alternate path when the system version differs.

Install the Expat and zlib C headers and linker libraries before building. On Ubuntu these are provided by `libexpat1-dev` and `zlib1g-dev`. The tested build dynamically links system Expat and zlib.

The current standard-library `read_file` appends the entire input. The sidecar supplies POSIX open, bounded positional reads, validated file replacement, and C-locale decimal serialization for ExifTool-compatible numeric precision. Metadata recognition, decoding, tag lookup, and output are implemented in Goose.
