# Synthetic raster fixtures

The raster fixtures contain solid colors. They were generated for this repository with Pillow 13.0.0.

| File | Generation | SHA-256 |
| --- | --- | --- |
| `gray-3x2.jpg` | `Image.new("L", (3, 2), 128).save(path, quality=75)` | `39c92e7bee61e94e59d41a59f5167e5fa15880dc75d329d7974e83014ec5ff88` |
| `gray-3x2-progressive.jpg` | `Image.new("L", (3, 2), 128).save(path, quality=75, progressive=True)` | `7c2b3c9ef55bbe8044244c1ad220cbd34614e86ecc5fd89e9a0f5ced49e440cc` |
| `rgba-3x2.gif` | `Image.new("RGBA", (3, 2), (1, 2, 3, 127)).save(path)` | `e730105f56a6df1ba69442324ff09fa6080699fe31d1518761fddc9b1416abaa` |

| `solid-lossless.webp` | `Image.new("RGB", (3, 2), (1, 2, 3)).save(path, lossless=True)` | `91137ce60f7ad1a38b01a00a9c8f1c235c41b90989e5394218d0d3a384d845a1` |
| `solid-lossy.webp` | `Image.new("RGB", (3, 2), (1, 2, 3)).save(path)` | `3ca3db3216a0dc41c17792becdb0b0819eb222343e3fa6c9a0206fad8d8f0f9c` |

The test suite inserts generated APP1 data into the JPEG. It constructs the TIFF, PNG, extended WebP and WAV fixtures with the Python standard library.

## Media fixtures

The test media are solid black pixels and silent audio with synthetic titles and dates. FFmpeg 7.0.2 and Pillow 13.0.0 generated the checked-in fixtures. The Python tests run without either generator installed.

| File | Creation | SHA-256 |
| --- | --- | --- |
| `media-32x24.mp4` | FFmpeg 1 s of black 32×24 MPEG-4 video at 4 fps and 8 kHz mono AAC. Title `Sample`, artist `Ana`, creation time `2026-12-01T16:14:15Z` | `c593ba37c79af5567604bbe1fca3b9ea46f556431bb1ae989edf63f3f67980e7` |
| `media-32x24.mov` | FFmpeg stream copy of the MP4 into MOV with metadata preserved | `d70c33039eecf855f3832d4b2cff7d9c916ae0fa38049c03e9c1ad31b9d575ab` |
| `audio-aac.m4a` | FFmpeg stream copy of the MP4 audio track into M4A | `c4470fbd34a4f59b916c436c6f6989edea1ef700207dc6058ba93cd04112589d` |
| `solid-32x24.avif` | `Image.new("RGB", (32, 24), "black").save(path)` | `c9e63f530eadc797c450371fda6d2232b5b3230174d22451925c35ed60262d62` |
| `audio-silent.flac` | FFmpeg 0.25 s of 8 kHz mono FLAC. Title `Fixture`, artist `João`, album `Álbum`, track `2`, date `2026` | `c19a5a9a4edef7a9194b69a80bd74b703af153f66720175b97ddff9eba3efea4` |
| `audio-silent.ogg` | FFmpeg 0.25 s of 22.05 kHz mono Vorbis. Title `Fixture`, artist `João` | `f65fd54609b08edc9eb6e039ffa7816559a8bf5e5c4fe235a179905eff8c5f3c` |
| `audio-silent.opus` | FFmpeg 0.25 s of 48 kHz mono Opus. Title `Fixture`, artist `João` | `e5e8a93509bf7a64d209ce50094a045097eddb575542e14e39869bfeb92e297b` |
| `audio-id3v24.mp3` | FFmpeg 0.25 s of 44.1 kHz mono MPEG Layer III, 64 kbps, with UTF-8 ID3v2.4 metadata | `ccedf83703842a7e6ec3cdfa1160596bb99a3b3c24bfd0993769a6725bbb4a9f` |
| `audio-id3v23.mp3` | FFmpeg MPEG audio stream copy with the same metadata converted to ID3v2.3 | `f20407fab1c4341a96f7f8ecf11a9060e131ea6be5078a724d04bae7fdf002f1` |

Tests also construct synthetic HEIC item tables, BMFF version-1 headers, FLAC pictures and split Ogg comment packets.
