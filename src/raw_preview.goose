import .reader;
import .output;

// Reads the JPEG byte range used by the TIFF-based RAW preview layouts covered
// here. Offsets and lengths are TIFF LONG values, relative to the TIFF header.
fn raw_preview_pair(reader: Reader, ifd: i64, little: bool,
                    out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
                    tags: u8[:][:], group: const u8[:], name: const u8[:],
                    start_name: const u8[:], length_name: const u8[:]) -> bool {
    var count_bytes: u8[>..] = [];
    if !read_at(reader, ifd, 2, count_bytes) { return false; }
    let count = uint16(count_bytes, 0, little);
    if count > 4096 { return false; }
    var entries: u8[>..] = [];
    if !read_at(reader, ifd + 2, count * 12 + 4, entries) { return false; }
    var offset = 0;
    var length = 0;
    for i in count {
        let entry = entries[i * 12..i * 12 + 12];
        let id = uint16(entry, 0, little);
        if (id == 0x0201 || id == 0x0202) && uint16(entry, 2, little) == 4 &&
           uint32(entry, 4, little) == 1 {
            let value = uint32(entry, 8, little);
            if id == 0x0201 { offset = value; }
            else { length = value; }
        }
    }
    if offset == 0 && length == 0 { return true; }
    if offset < 8 || length < 3 || !within(reader.size, offset, length) {
        if selected(tags, group, name) {
            let warning = if name == "PreviewImage" { "Warning: [minor] Error reading PreviewImage from file - " }
                           else if name == "JpgFromRaw" { "Warning: Error reading JpgFromRaw from file - " }
                           else { "Warning: Error reading ThumbnailImage from file - " };
            diagnostic(warning, options.source_path);
        }
        return true;
    }
    emit_tag(out, keys, options, tags, group, start_name, offset, "", true);
    emit_tag(out, keys, options, tags, group, length_name, length, "", true);
    var signature: u8[>..] = [];
    if !read_at(reader, offset, 3, signature) { return false; }
    if probe(signature) != "JPEG" {
        if selected(tags, group, name) {
            diagnostic(str("Warning: [minor] ", name, " is not a valid JPEG image - "), options.source_path);
        }
        return true;
    }
    return emit_file_packet(reader, offset, length, out, keys, options, tags, group, name);
}

fn raw_first_subifd(reader: Reader, ifd: i64, little: bool) -> i64 {
    var count_bytes: u8[>..] = [];
    if !read_at(reader, ifd, 2, count_bytes) { return -1; }
    let count = uint16(count_bytes, 0, little);
    if count > 4096 { return -1; }
    var entries: u8[>..] = [];
    if !read_at(reader, ifd + 2, count * 12, entries) { return -1; }
    for i in count {
        let entry = entries[i * 12..i * 12 + 12];
        if uint16(entry, 0, little) != 0x014a || uint16(entry, 2, little) != 4 { continue; }
        let n = uint32(entry, 4, little);
        if n == 0 || n > 64 { return -1; }
        if n == 1 { return uint32(entry, 8, little); }
        let array_offset = uint32(entry, 8, little);
        var first: u8[>..] = [];
        if array_offset < 8 || !read_at(reader, array_offset, 4, first) { return -1; }
        return uint32(first, 0, little);
    }
    return 0;
}

fn raw_next_ifd(reader: Reader, ifd: i64, little: bool) -> i64 {
    var count_bytes: u8[>..] = [];
    if !read_at(reader, ifd, 2, count_bytes) { return -1; }
    let count = uint16(count_bytes, 0, little);
    if count > 4096 { return -1; }
    var tail: u8[>..] = [];
    if !read_at(reader, ifd + 2 + count * 12, 4, tail) { return -1; }
    return uint32(tail, 0, little);
}

fn read_raw_tiff_preview(reader: Reader, head: const u8[:], format: const u8[:],
                         out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
                         tags: u8[:][:]) -> bool {
    if format != "ARW" && format != "NEF" && format != "PEF" && format != "SRW" { return true; }
    let little = head[..2] == "II";
    let first = uint32(head, 4, little);
    if first < 8 { return false; }
    if format == "ARW" {
        return raw_preview_pair(reader, first, little, out, keys, options, tags, "IFD0", "PreviewImage",
                                "PreviewImageStart", "PreviewImageLength");
    }
    if format == "NEF" {
        let child = raw_first_subifd(reader, first, little);
        if child < 0 { return false; }
        if child == 0 { return true; }
        return raw_preview_pair(reader, child, little, out, keys, options, tags, "SubIFD", "JpgFromRaw",
                                "JpgFromRawStart", "JpgFromRawLength");
    }
    if format == "PEF" {
        let second = raw_next_ifd(reader, first, little);
        if second < 8 { return second == 0; }
        let third = raw_next_ifd(reader, second, little);
        if third < 8 { return third == 0; }
        return raw_preview_pair(reader, third, little, out, keys, options, tags, "IFD2", "JpgFromRaw",
                                "JpgFromRawStart", "JpgFromRawLength");
    }
    let second = raw_next_ifd(reader, first, little);
    if second < 8 { return second == 0; }
    let child = raw_first_subifd(reader, second, little);
    if child < 0 { return false; }
    if child == 0 { return true; }
    return raw_preview_pair(reader, child, little, out, keys, options, tags, "SubIFD", "ThumbnailImage",
                            "ThumbnailOffset", "ThumbnailLength");
}
