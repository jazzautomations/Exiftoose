import .reader;
import .output;
import .jpeg;
import .tiff;

let RAF_FIELDS = ["RAFVersion", "RawImageFullSize", "RawImageCropTopLeft",
                  "RawImageCroppedSize", "RawImageAspectRatio", "FujiLayout", "XTransLayout",
                  "WB_GRGBLevelsAuto", "WB_GRGBLevelsDaylight", "WB_GRGBLevelsCloudy"];

fn emit_raf_entry(data: const u8[:], id: i64, group: const u8[:], out: u8[>..]&,
                  keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) {
    if data.len == 4 && (id == 0x100 || id == 0x110 || id == 0x111 || id == 0x115) {
        let first = uint16(data, 0, false);
        let second = uint16(data, 2, false);
        let name = if id == 0x100 { "RawImageFullSize" } else if id == 0x110 { "RawImageCropTopLeft" }
                   else if id == 0x111 { "RawImageCroppedSize" } else { "RawImageAspectRatio" };
        let sep = if options.numeric || id == 0x110 { " " } else if id == 0x115 { ":" } else { "x" };
        let value = if id == 0x110 { str(first, sep, second) } else { str(second, sep, first) };
        emit_tag(out, keys, options, tags, group, name, 0, value, false);
    } else if id == 0x130 && data.len > 0 && data.len <= 32 {
        if data.len == 1 { emit_tag(out, keys, options, tags, group, "FujiLayout", data[0], "", true); }
        else {
            var list: u8[>..] = [];
            for value, index in data {
                if index > 0 { list.push(' '); }
                list.append(str(value));
            }
            emit_tag(out, keys, options, tags, group, "FujiLayout", 0, list, false);
        }
    } else if id == 0x131 && data.len == 36 {
        var pattern: u8[>..] = [];
        for value, index in data {
            if value > 2 { return; }
            if index > 0 && (options.numeric || index % 6 == 0) { pattern.push(' '); }
            pattern.push(if options.numeric { '0' + value } else { "RGB"[value as i64] });
        }
        emit_tag(out, keys, options, tags, group, "XTransLayout", 0, pattern, false);
    } else if data.len >= 8 && (id == 0x2000 || id == 0x2100 || id == 0x2200) {
        let name = if id == 0x2000 { "WB_GRGBLevelsAuto" }
                   else if id == 0x2100 { "WB_GRGBLevelsDaylight" } else { "WB_GRGBLevelsCloudy" };
        let value = str(uint16(data, 0, false), " ", uint16(data, 2, false), " ",
                        uint16(data, 4, false), " ", uint16(data, 6, false));
        emit_tag(out, keys, options, tags, group, name, 0, value, false);
    }
}

fn read_raf_directory(reader: Reader, start: i64, length: i64, group: const u8[:],
                      out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    var payload: u8[>..] = [];
    if length < 4 || !read_packet(reader, start, length, payload) { return false; }
    let count = uint32(payload, 0, false);
    if count > 4096 || count > (payload.len - 4) / 4 { return false; }
    var cursor = 4;
    for index in count {
        if !within(payload.len, cursor, 4) { return false; }
        let id = uint16(payload, cursor, false);
        let size = uint16(payload, cursor + 2, false);
        cursor += 4;
        if !within(payload.len, cursor, size) { return false; }
        emit_raf_entry(payload[cursor..cursor + size], id, group, out, keys, options, tags);
        cursor += size;
    }
    return true;
}

fn read_raf(reader: Reader, out: u8[>..]&, keys: EmittedTag[>..]&,
            options: Options, tags: u8[:][:]) -> bool {
    var header: u8[>..] = [];
    if reader.size < 92 || !read_at(reader, 0, min(reader.size, 128), header) { return false; }
    let preview_at = uint32(header, 84, false);
    let preview_size = uint32(header, 88, false);
    var header_limit = header.len;
    plain_bytes(out, keys, options, tags, "File", "RAFVersion", header[60..64]);
    if preview_at != 0 || preview_size != 0 {
        if preview_at < 92 || preview_size < 3 || !within(reader.size, preview_at, preview_size) { return false; }
        var signature: u8[>..] = [];
        if !read_at(reader, preview_at, 3, signature) || probe(signature) != "JPEG" { return false; }
        var orientation = no_orientation();
        let jpeg = Reader { fd: reader.fd, start: reader.start + preview_at, size: preview_size };
        if !read_jpeg(jpeg, out, keys, options, tags, orientation, true) ||
           !emit_file_packet(jpeg, 0, jpeg.size, out, keys, options, tags, "File", "PreviewImage") { return false; }
        header_limit = min(header_limit, preview_at);
    }
    var directory_count = 0;
    for pair in [92, 120] {
        if pair + 8 > header_limit { break; }
        let start = uint32(header, pair, false);
        let length = uint32(header, pair + 4, false);
        if start == 0 && length == 0 { continue; }
        if start < pair + 8 || !within(reader.size, start, length) ||
           (preview_at > 0 && start < preview_at + preview_size && preview_at < start + length) {
            return false;
        }
        let group = if directory_count == 0 { "RAF" } else { "RAF2" };
        if !read_raf_directory(reader, start, length, group, out, keys, options, tags) { return false; }
        directory_count += 1;
        header_limit = min(header_limit, start);
    }
    return true;
}
