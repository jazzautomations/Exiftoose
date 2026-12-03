extern fn exiftoose_splice(path: const u8[:], fd: i32, offset: i64,
                          expected: const u8[:], replacement: const u8[:],
                          overwrite: bool, keep_time: bool) -> i32;
extern fn exiftoose_open(path: const u8[:], size: i64&) -> i32;
extern fn exiftoose_close(fd: i32);
extern fn exiftoose_read(fd: i32, offset: i64, count: i64, out: u8[>..]&) -> bool;

struct Reader {
    fd: i32,
    start: i64,
    size: i64,
}

fn within(size: i64, offset: i64, count: i64) -> bool {
    return offset >= 0 && offset <= size && count >= 0 && count <= size - offset;
}

fn read_at(reader: Reader, offset: i64, count: i64, out: u8[>..]&) -> bool {
    if !within(reader.size, offset, count) { return false; }
    return exiftoose_read(reader.fd, reader.start + offset, count, out);
}

fn uint16(bytes: const u8[:], offset: i64, little: bool) -> i64 {
    let a = bytes[offset] as i64;
    let b = bytes[offset + 1] as i64;
    if little { return a | (b << 8); }
    return (a << 8) | b;
}

fn uint32(bytes: const u8[:], offset: i64, little: bool) -> i64 {
    let a = uint16(bytes, offset, little);
    let b = uint16(bytes, offset + 2, little);
    if little { return a | (b << 16); }
    return (a << 16) | b;
}

fn be_integer(data: const u8[:], offset: i64, length: i64) -> i64 {
    if length > 8 || !within(data.len, offset, length) { return -1; }
    if length == 8 && data[offset] > 0x7f { return -1; }
    var value = 0;
    for byte in data[offset..offset + length] { value = (value << 8) | byte; }
    return value;
}

fn mpeg_layer_three(data: const u8[:], pos: i64) -> bool {
    if !within(data.len, pos, 4) { return false; }
    return data[pos] == 0xff && (data[pos + 1] & 0xe0) == 0xe0 &&
           ((data[pos + 1] >> 3) & 3) != 1 && ((data[pos + 1] >> 1) & 3) == 1 &&
           (data[pos + 2] >> 4) > 0 && (data[pos + 2] >> 4) < 15 && ((data[pos + 2] >> 2) & 3) < 3;
}

fn probe(data: const u8[:]) -> const u8[:] {
    if data.len >= 5 && data[..5] == "%PDF-" { return "PDF"; }
    if data.len >= 16 && data[..16] == "FUJIFILMCCD-RAW " { return "RAF"; }
    if data.len >= 3 {
        if data[0] == 255 && data[1] == 216 && data[2] == 255 {
            return "JPEG";
        }
    }
    if data.len >= 8 {
        if data[0] == 137 && data[1] == 80 && data[2] == 78 &&
           data[3] == 71 && data[4] == 13 && data[5] == 10 &&
           data[6] == 26 && data[7] == 10 {
            return "PNG";
        }
    }
    if data.len >= 6 {
        if data[..6] == "GIF87a" || data[..6] == "GIF89a" {
            return "GIF";
        }
    }
    if data.len >= 4 && data[..4] == "OggS" { return "OGG"; }
    if data.len >= 4 && data[..4] == "fLaC" { return "FLAC"; }
    if data.len >= 4 {
        let little = data[..2] == "II";
        if little || data[..2] == "MM" {
            let magic = uint16(data, 2, little);
            if magic == 42 { return "TIFF"; }
            if magic == 0x4f52 || magic == 0x5352 { return "ORF"; }
            if magic == 0x55 {
                if data.len >= 24 && uint32(data, 4, little) >= 24 &&
                   data[8..24] == "\x88\xe7\x74\xd8\xf8\x25\x1d\x4d\x94\x7a\x6e\x77\x82\x2b\x5d\x6a" {
                    return "RW2";
                }
                return "RAW";
            }
        }
    }
    if data.len >= 12 && data[..4] == "RIFF" {
        if data[8..12] == "WEBP" { return "WEBP"; }
        if data[8..12] == "WAVE" { return "WAV"; }
    }
    if data.len >= 12 && data[4..8] == "ftyp" {
        let offset = if uint32(data, 0, false) == 1 { 16 } else { 8 };
        if data.len >= offset + 4 {
            let brand = data[offset..offset + 4];
            if brand == "qt  " { return "MOV"; }
            if brand == "avif" { return "AVIF"; }
            if brand == "heic" { return "HEIC"; }
            if brand == "mif1" || brand == "heix" { return "HEIF"; }
            if brand == "M4A " { return "M4A"; }
            if brand == "isom" || brand == "iso2" || brand == "iso4" || brand == "iso5" || brand == "iso6" ||
               brand == "mp41" || brand == "mp42" || brand == "avc1" || brand == "dash" { return "MP4"; }
        }
    }
    if data.len >= 8 && data[4..8] == "moov" { return "MOV"; }
    if data.len >= 10 && data[..3] == "ID3" { return "MP3"; }
    if mpeg_layer_three(data, 0) { return "MP3"; }
    if data.len >= 40 && data[36..40] == "acsp" { return "ICC"; }
    return "UNKNOWN";
}

let MAX_METADATA_PACKET = 512 * 1024;

fn read_packet(reader: Reader, offset: i64, count: i64, out: u8[>..]&) -> bool {
    if count > MAX_METADATA_PACKET || !within(reader.size, offset, count) { return false; }
    var read = 0;
    while read < count {
        let chunk = min(count - read, 65536);
        if !read_at(reader, offset + read, chunk, out) { return false; }
        read += chunk;
    }
    return true;
}

fn byte_index(data: const u8[:], wanted: u8) -> i64 {
    for c, i in data { if c == wanted { return i; } }
    return -1;
}
