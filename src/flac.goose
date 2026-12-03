import json;
import .reader;
import .output;

let FLAC_TAGS = ["BlockSizeMin", "BlockSizeMax", "FrameSizeMin", "FrameSizeMax",
                 "SampleRate", "Channels", "BitsPerSample", "TotalSamples", "MD5Signature",
                 "Vendor", "PictureType", "PictureMIMEType", "PictureDescription", "PictureWidth",
                 "PictureHeight", "PictureBitsPerPixel", "PictureIndexedColors", "PictureLength", "Picture"];

struct CommentField {
    key: const u8[:],
    name: const u8[:],
}

let VORBIS_FIELDS = [
    CommentField { key: "TITLE", name: "Title" },
    CommentField { key: "ARTIST", name: "Artist" },
    CommentField { key: "ALBUM", name: "Album" },
    CommentField { key: "ALBUMARTIST", name: "AlbumArtist" },
    CommentField { key: "TRACKNUMBER", name: "TrackNumber" },
    CommentField { key: "DISCNUMBER", name: "DiscNumber" },
    CommentField { key: "DATE", name: "Date" },
    CommentField { key: "GENRE", name: "Genre" },
    CommentField { key: "DESCRIPTION", name: "Description" },
    CommentField { key: "COMMENT", name: "Comment" },
    CommentField { key: "ENCODER", name: "Encoder" },
    CommentField { key: "COPYRIGHT", name: "Copyright" },
    CommentField { key: "COMPOSER", name: "Composer" },
    CommentField { key: "PERFORMER", name: "Performer" },
    CommentField { key: "ISRC", name: "ISRC" },
    CommentField { key: "ORGANIZATION", name: "Organization" },
];

struct VorbisEntry {
    field: i64,
    offset: i64,
    length: i64,
}

fn vorbis_custom_name(key: const u8[:], out: u8[>..]&) -> bool {
    if key.len == 0 || key.len > 128 { return false; }
    var capitalize = true;
    for c in key {
        if c >= 'A' && c <= 'Z' {
            out.push(if capitalize { c } else { c + 32 });
            capitalize = false;
        } else if c >= 'a' && c <= 'z' {
            out.push(if capitalize { c - 32 } else { c });
            capitalize = false;
        } else if c >= '0' && c <= '9' {
            out.push(c);
            capitalize = false;
        } else if c == '-' {
            out.push(c);
            capitalize = false;
        } else if c == '_' || c == ' ' || c == '.' {
            capitalize = true;
        } else { return false; }
    }
    return out.len > 0;
}

struct VorbisCustomEntry {
    name_start: i64,
    name_end: i64,
    value_start: i64,
    value_end: i64,
    numeric: bool,
    number: i64,
}

fn emit_vorbis_custom(data: const u8[:], out: u8[>..]&, keys: EmittedTag[>..]&,
                      options: Options, tags: u8[:][:]) -> bool {
    if data.len < 8 { return false; }
    let vendor_len = uint32(data, 0, true);
    if !within(data.len, 4, vendor_len + 4) { return false; }
    let count_offset = 4 + vendor_len;
    if !within(data.len, count_offset, 4) { return false; }
    let count = uint32(data, count_offset, true);
    if count > 4096 { return false; }
    var pos = count_offset + 4;
    var entries: VorbisCustomEntry[>..] = [];
    var names: u8[>..] = [];
    var values: u8[>..] = [];
    var valid = true;
    for index in count {
        if !within(data.len, pos, 4) { valid = false; break; }
        let length = uint32(data, pos, true);
        pos += 4;
        if !within(data.len, pos, length) { valid = false; break; }
        let field = data[pos..pos + length];
        let equals = byte_index(field, '=');
        if equals > 0 {
            var known = false;
            for descriptor in VORBIS_FIELDS {
                if same_tag(field[..equals], descriptor.key) { known = true; break; }
            }
            if !known {
                var name: u8[>..] = [];
                if vorbis_custom_name(field[..equals], name) {
                    let name_start = names.len;
                    names.append(name);
                    let value_start = values.len;
                    append_utf8(values, field[equals + 1..]);
                    let value_end = values.len;
                    var number = 0;
                    var numeric = same_tag(field[..equals], "BPM") && value_end - value_start > 0 && value_end - value_start <= 9;
                    for c in values[value_start..value_end] {
                        if c < '0' || c > '9' { numeric = false; break; }
                        number = number * 10 + c - '0';
                    }
                    entries.push(VorbisCustomEntry { name_start: name_start, name_end: names.len,
                        value_start: value_start, value_end: value_end, numeric: numeric, number: number });
                }
            }
        }
        pos += length;
    }
    for entry, index in entries {
        let name = names[entry.name_start..entry.name_end];
        if !options.duplicates || options.json {
            var shadowed = false;
            for later in entries[index + 1..] {
                if same_tag(name, names[later.name_start..later.name_end]) { shadowed = true; break; }
            }
            if shadowed { continue; }
        }
        let value = values[entry.value_start..entry.value_end];
        if entry.numeric { emit_tag(out, keys, options, tags, "Vorbis", name, entry.number, "", true); }
        else { emit_tag(out, keys, options, tags, "Vorbis", name, 0, value, false); }
    }
    return valid && pos == data.len;
}

fn vorbis_value(out: u8[>..]&, options: Options, value: const u8[:]) {
    var text: u8[>..] = [];
    append_utf8(text, value);
    if options.json && !number_text(text) { json::format_string(out, text); }
    else { out.append(text); }
}

fn read_vorbis(data: const u8[:], out: u8[>..]&, keys: EmittedTag[>..]&,
               options: Options, tags: u8[:][:], trailing: bool = false) -> bool {
    if data.len < 8 { return false; }
    let vendor_len = uint32(data, 0, true);
    if !within(data.len, 4, vendor_len + 4) { return false; }
    plain_bytes(out, keys, options, tags, "Vorbis", "Vendor", data[4..4 + vendor_len]);
    let count = uint32(data, 4 + vendor_len, true);
    if count > 4096 { return false; }
    var pos = 8 + vendor_len;
    var entries: VorbisEntry[>..] = [];
    var malformed = false;
    for i in count {
        if !within(data.len, pos, 4) { malformed = true; break; }
        let length = uint32(data, pos, true);
        pos += 4;
        if !within(data.len, pos, length) { malformed = true; break; }
        let field = data[pos..pos + length];
        let sep = byte_index(field, '=');
        if sep > 0 {
            for desc, j in VORBIS_FIELDS {
                if same_tag(field[..sep], desc.key) {
                    entries.push(VorbisEntry { field: j, offset: pos + sep + 1, length: length - sep - 1 });
                    break;
                }
            }
        }
        pos += length;
    }
    for field, index in VORBIS_FIELDS {
        if !selected(tags, "Vorbis", field.name) { continue; }
        var matches = 0;
        for entry in entries { if entry.field == index { matches += 1; } }
        if matches == 0 || !start_tag(out, keys, options, tags, "Vorbis", field.name) { continue; }
        var joined: u8[>..] = [];
        if matches > 1 && writes_list_array(options) { out.push('['); }
        var emitted = false;
        for entry in entries {
            if entry.field != index { continue; }
            let value = data[entry.offset..entry.offset + entry.length];
            if matches == 1 { vorbis_value(out, options, value); }
            else {
                var text: u8[>..] = [];
                append_utf8(text, value);
                append_list_item(out, joined, options, text, !emitted);
            }
            emitted = true;
        }
        if matches > 1 { finish_list(out, joined, options); }
    }
    if !emit_vorbis_custom(data, out, keys, options, tags) { malformed = true; }
    if malformed {
        emit_tag(out, keys, options, tags, "ExifTool", "Warning", 0,
                 "Format error in Vorbis comments", false);
        return true;
    }
    return trailing || pos == data.len;
}

fn flac_stream(data: const u8[:], out: u8[>..]&, keys: EmittedTag[>..]&,
               options: Options, tags: u8[:][:]) -> bool {
    let rate = be_integer(data, 10, 3) >> 4;
    let channels = ((data[12] >> 1) & 7) + 1;
    let depth = (((data[12] & 1) << 4) | (data[13] >> 4)) + 1;
    let samples = be_integer(data, 13, 5) & 0xfffffffff;
    if rate == 0 { return false; }
    let group = "FLAC";
    emit_tag(out, keys, options, tags, group, "BlockSizeMin", uint16(data, 0, false), "", true);
    emit_tag(out, keys, options, tags, group, "BlockSizeMax", uint16(data, 2, false), "", true);
    emit_tag(out, keys, options, tags, group, "FrameSizeMin", be_integer(data, 4, 3), "", true);
    emit_tag(out, keys, options, tags, group, "FrameSizeMax", be_integer(data, 7, 3), "", true);
    emit_tag(out, keys, options, tags, group, "SampleRate", rate, "", true);
    emit_tag(out, keys, options, tags, group, "Channels", channels, "", true);
    emit_tag(out, keys, options, tags, group, "BitsPerSample", depth, "", true);
    emit_tag(out, keys, options, tags, group, "TotalSamples", samples, "", true);
    let hex = "0123456789abcdef";
    var md5: u8[>..] = [];
    for c in data[18..34] {
        md5.push(hex[c >> 4]);
        md5.push(hex[c & 15]);
    }
    emit_tag(out, keys, options, tags, group, "MD5Signature", 0, md5, false);
    if options.composites && samples > 0 {
        emit_scaled_duration(out, keys, options, tags, "Composite", "Duration", samples, rate);
    }
    return true;
}

fn flac_picture(box: Reader, out: u8[>..]&, keys: EmittedTag[>..]&,
                options: Options, tags: u8[:][:]) -> bool {
    var header: u8[>..] = [];
    if !read_at(box, 0, 8, header) { return false; }
    let kind = uint32(header, 0, false);
    let mime_size = uint32(header, 4, false);
    if mime_size > 256 { return false; }
    var mime: u8[>..] = [];
    if !read_at(box, 8, mime_size, mime) { return false; }
    var size: u8[>..] = [];
    if !read_at(box, 8 + mime_size, 4, size) { return false; }
    let text_size = uint32(size, 0, false);
    let text_start = 12 + mime_size;
    var text: u8[>..] = [];
    if !read_packet(box, text_start, text_size, text) { return false; }
    var fields: u8[>..] = [];
    if !read_at(box, text_start + text_size, 20, fields) { return false; }
    let length = uint32(fields, 16, false);
    if length != box.size - text_start - text_size - 20 { return false; }
    let labels = ["Other", "32x32 PNG Icon", "Other Icon", "Front Cover", "Back Cover", "Leaflet",
                  "Media", "Lead Artist", "Artist", "Conductor", "Band", "Composer", "Lyricist",
                  "Recording Location", "During Recording", "During Performance", "Movie Capture",
                  "Bright Colored Fish", "Illustration", "Band Logo", "Publisher Logo"];
    let label = if kind < labels.len { labels[kind] } else { "" };
    let group = "FLAC";
    emit_tag(out, keys, options, tags, group, "PictureType", kind, label, options.numeric || label.len == 0);
    plain_bytes(out, keys, options, tags, group, "PictureMIMEType", mime);
    plain_bytes(out, keys, options, tags, group, "PictureDescription", text);
    emit_tag(out, keys, options, tags, group, "PictureWidth", uint32(fields, 0, false), "", true);
    emit_tag(out, keys, options, tags, group, "PictureHeight", uint32(fields, 4, false), "", true);
    emit_tag(out, keys, options, tags, group, "PictureBitsPerPixel", uint32(fields, 8, false), "", true);
    emit_tag(out, keys, options, tags, group, "PictureIndexedColors", uint32(fields, 12, false), "", true);
    emit_tag(out, keys, options, tags, group, "PictureLength", length, "", true);
    let image_start = text_start + text_size + 20;
    if mime[..] == "-->" && packet_requested(tags, group, "Picture") {
        var url: u8[>..] = [];
        if !read_packet(box, image_start, length, url) { return false; }
        emit_packet(out, keys, options, tags, group, "Picture", url);
        return true;
    }
    return emit_file_packet(box, image_start, length, out, keys, options, tags, group, "Picture");
}

fn read_flac(reader: Reader, out: u8[>..]&, keys: EmittedTag[>..]&,
              options: Options, tags: u8[:][:]) -> bool {
    var pos = 4;
    for index in 4096 {
        var bytes: u8[>..] = [];
        if !read_at(reader, pos, 4, bytes) { return false; }
        let kind = bytes[0] & 0x7f;
        let length = be_integer(bytes, 1, 3);
        let start = pos + 4;
        if kind == 127 || !within(reader.size, start, length) || (index == 0 && kind != 0) { return false; }
        if kind == 0 {
            var info: u8[>..] = [];
            if index != 0 || length != 34 || !read_at(reader, start, 34, info) ||
               !flac_stream(info, out, keys, options, tags) { return false; }
        } else if kind == 4 {
            var comment: u8[>..] = [];
            if !read_packet(reader, start, length, comment) ||
               !read_vorbis(comment, out, keys, options, tags) { return false; }
        } else if kind == 6 {
            let picture = Reader { fd: reader.fd, start: reader.start + start, size: length };
            if !flac_picture(picture, out, keys, options, tags) { return false; }
        }
        if (bytes[0] & 0x80) != 0 { return true; }
        pos = start + length;
    }
    return false;
}
