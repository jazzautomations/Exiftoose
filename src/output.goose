import json;
import os;
import base64;
import .reader;

struct Options {
    numeric: bool,
    grouped: bool,
    duplicates: bool,
    composites: bool,
    json: bool,
    binary: bool,
    short: i64,
    source_path: const u8[:],
    custom_separator: bool,
    list_separator: const u8[:],
    binary_separator: const u8[:],
    binary_terminator: const u8[:],
}

fn decode_binary_separator(value: const u8[:], out: u8[>..]&) {
    var i = 0;
    while i < value.len {
        var c = value[i];
        i += 1;
        if c == 92 && i < value.len {
            c = value[i];
            i += 1;
            if c == 'n' { c = 10; }
            else if c == 'r' { c = 13; }
            else if c == 't' { c = 9; }
        }
        out.push(c);
    }
}

fn writes_list_array(options: Options) -> bool {
    return options.json && !options.custom_separator;
}

fn append_list_item(out: u8[>..]&, joined: u8[>..]&, options: Options,
                    value: const u8[:], first: bool) {
    if writes_list_array(options) {
        if !first { out.push(','); }
        format_list_json_value(out, value);
        return;
    }
    let separator = if options.binary && !options.json {
        if options.custom_separator { options.binary_separator } else { "\n" }
    } else if options.custom_separator { options.list_separator } else { ", " };
    if options.json {
        if !first { joined.append(separator); }
        joined.append(value);
    } else {
        if !first { out.append(separator); }
        out.append(value);
    }
}

fn finish_list(out: u8[>..]&, joined: const u8[:], options: Options) {
    if writes_list_array(options) { out.push(']'); }
    else if options.json { format_list_json_value(out, joined); }
}

fn scan_list_digits(value: const u8[:], begin: i64) -> i64 {
    var end = begin;
    while end < value.len && value[end] >= '0' && value[end] <= '9' { end += 1; }
    return end;
}

fn list_json_number(value: const u8[:]) -> bool {
    if value.len == 0 { return false; }
    let start = if value[0] == '-' { 1 } else { 0 };
    var end = scan_list_digits(value, start);
    let digits = end - start;
    if digits == 0 || digits > 15 || (digits > 1 && value[start] == '0') { return false; }
    if end < value.len && value[end] == '.' {
        let fraction = end + 1;
        end = scan_list_digits(value, fraction);
        if end == fraction || end - fraction > 16 { return false; }
    }
    if end < value.len && (value[end] == 'e' || value[end] == 'E') {
        end += 1;
        if end < value.len && (value[end] == '+' || value[end] == '-') { end += 1; }
        let exponent = end;
        end = scan_list_digits(value, exponent);
        if end == exponent || end - exponent > 3 { return false; }
    }
    return end == value.len;
}

fn format_list_json_value(out: u8[>..]&, value: const u8[:]) {
    if same_tag(value, "true") { out.append("true"); }
    else if same_tag(value, "false") { out.append("false"); }
    else if list_json_number(value) { out.append(value); }
    else { json::format_string(out, value); }
}

fn utf8_length(bytes: const u8[:]) -> i64 {
    let first = bytes[0];
    if first < 0x80 { return 1; }
    var length = 0;
    if first >= 0xc2 && first <= 0xdf { length = 2; }
    else if first >= 0xe0 && first <= 0xef { length = 3; }
    else if first >= 0xf0 && first <= 0xf4 { length = 4; }
    if length == 0 || bytes.len < length { return 0; }

    let second = bytes[1];
    if (first == 0xe0 && second < 0xa0) || (first == 0xed && second > 0x9f) ||
       (first == 0xf0 && second < 0x90) || (first == 0xf4 && second > 0x8f) { return 0; }
    for c in bytes[1..length] {
        if c < 0x80 || c > 0xbf { return 0; }
    }
    return length;
}

fn append_utf8(out: u8[>..]&, input: const u8[:]) {
    var i = 0;
    while i < input.len {
        let length = utf8_length(input[i..]);
        if length == 0 {
            out.push('?');
            i += 1;
        } else {
            out.append(input[i..i + length]);
            i += length;
        }
    }
}

fn same_tag(a: const u8[:], b: const u8[:]) -> bool {
    if a.len != b.len { return false; }
    for i in a.len {
        let x = a[i];
        let y = b[i];
        if x == y { continue; }
        let lx = if x >= 'A' && x <= 'Z' { x + 32 } else { x };
        let ly = if y >= 'A' && y <= 'Z' { y + 32 } else { y };
        if lx != ly { return false; }
    }
    return true;
}

fn is_list_separator_option(arg: const u8[:]) -> bool {
    return same_tag(arg, "-sep") || same_tag(arg, "-separator");
}

fn group_separator(tag: const u8[:]) -> i64 {
    for c, index in tag {
        if c == ':' { return index; }
    }
    return -1;
}

fn matches_selector(selector: const u8[:], group: const u8[:], key: const u8[:]) -> bool {
    let split = group_separator(selector);
    if split < 0 { return same_tag(selector, key); }
    let prefix = selector[..split];
    let match_group = same_tag(prefix, group) ||
                      (same_tag(prefix, "XMP") && group.len > 4 && group[..4] == "XMP-") ||
                      (same_tag(prefix, "ICC_Profile") && group == "ICC-header") ||
                      (same_tag(prefix, "RAF") && group == "RAF2");
    let field = selector[split + 1..];
    return match_group && (same_tag(field, key) || same_tag(field, "all"));
}

fn selected(tags: u8[:][:], group: const u8[:], key: const u8[:]) -> bool {
    if tags.len == 0 { return true; }
    for tag in tags {
        if matches_selector(tag, group, key) { return true; }
    }
    return false;
}

struct EmittedTag {
    start: i64,
    group: i64,
    group_length: i64,
    name: i64,
    name_length: i64,
    value: i64,
    packet_offset: i64,
    packet_size: i64,
}

fn tag_group(bytes: const u8[:], entry: EmittedTag) -> const u8[:] {
    return bytes[entry.group..entry.group + entry.group_length];
}

fn tag_name(bytes: const u8[:], entry: EmittedTag) -> const u8[:] {
    return bytes[entry.name..entry.name + entry.name_length];
}

fn start_tag(out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
             tags: u8[:][:], group: const u8[:], name: const u8[:]) -> bool {
    if !options.composites && group == "Composite" { return false; }
    if !selected(tags, group, name) { return false; }
    if options.json || !options.duplicates {
        for previous in keys {
            if tag_name(out, previous) == name &&
               (!(options.json && options.grouped) || tag_group(out, previous) == group) { return false; }
        }
    }

    let start = out.len;
    var group_start = start;
    var group_length = group.len;
    var name_offset = start + group.len;
    if options.json {
        out.append(",\n  ");
        group_start = out.len + 1;
        if options.grouped {
            name_offset = group_start + group.len + 1;
            json::format_key(out, str(group, ":", name));
        } else {
            name_offset = group_start;
            group_length = 0;
            json::format_key(out, name);
        }
        out.push(' ');
    } else {
        out.append(group);
        out.append(name);
    }
    keys.push(EmittedTag { start: start, group: group_start, group_length: group_length,
                           name: name_offset, name_length: name.len, value: out.len,
                           packet_offset: -1, packet_size: 0 });
    return true;
}

fn packet_requested(tags: u8[:][:], group: const u8[:], field: const u8[:]) -> bool {
    for tag in tags {
        let split = group_separator(tag);
        if same_tag(tag[split + 1..], field) && matches_selector(tag, group, field) { return true; }
    }
    return false;
}

fn packet_description(size: i64) -> u8[>..] {
    return str("(Binary data ", size, " bytes, use -b option to extract)");
}

fn packet_json_text(bytes: const u8[:]) -> bool {
    var index = 0;
    while index < bytes.len {
        let c = bytes[index];
        if (c < 32 && c != 9 && c != 10 && c != 13) || c == 127 { return false; }
        let width = utf8_length(bytes[index..]);
        if width == 0 { return false; }
        index += width;
    }
    return true;
}

fn emit_packet(out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:],
               group: const u8[:], name: const u8[:], packet: const u8[:]) {
    if !packet_requested(tags, group, name) { return; }
    if !options.binary {
        emit_tag(out, keys, options, tags, group, name, 0, packet_description(packet.len), false);
    } else if start_tag(out, keys, options, tags, group, name) {
        if !options.json { out.append(packet); }
        else if packet_json_text(packet) { json::format_string(out, packet); }
        else {
            out.append("\"base64:");
            base64::encode(out, packet);
            out.push('"');
        }
    }
}

// Offsets are relative to the source Reader here and absolute in the output record.
fn emit_file_packet(reader: Reader, offset: i64, size: i64,
                    out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:],
                    group: const u8[:], name: const u8[:]) -> bool {
    if !packet_requested(tags, group, name) { return true; }
    if !within(reader.size, offset, size) { return false; }
    if !options.binary {
        emit_tag(out, keys, options, tags, group, name, 0, packet_description(size), false);
    } else if options.json {
        // File-backed image and TIFF payloads use base64 in JSON.
        if size > 32 * 1024 * 1024 { return false; }
        if !start_tag(out, keys, options, tags, group, name) { return true; }
        out.append("\"base64:");
        var consumed = 0;
        while consumed < size {
            var chunk: u8[>..] = [];
            let count = min(size - consumed, 65535);
            if !read_at(reader, offset + consumed, count, chunk) { return false; }
            base64::encode(out, chunk);
            consumed += count;
        }
        out.push('"');
    } else if start_tag(out, keys, options, tags, group, name) {
        keys[keys.len - 1].packet_offset = reader.start + offset;
        keys[keys.len - 1].packet_size = size;
    }
    return true;
}

fn emit_tag(out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
            tags: u8[:][:], group: const u8[:], name: const u8[:],
            number: i64, value: const u8[:], is_number: bool) {
    if !start_tag(out, keys, options, tags, group, name) { return; }
    if is_number { json::format_int(out, number); }
    else if options.json { json::format_string(out, value); }
    else { out.append(value); }
}

extern fn exiftoose_format_decimal(out: u8[>..]&, value: f64, precision: i32, fixed: bool);

fn decimal(value: f64, precision: i32, fixed: bool) -> u8[>..] {
    var text: u8[>..] = [];
    exiftoose_format_decimal(text, value, precision, fixed);
    return text;
}

fn emit_decimal(out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
                tags: u8[:][:], group: const u8[:], name: const u8[:],
                value: f64, precision: i32, fixed: bool) {
    if !start_tag(out, keys, options, tags, group, name) { return; }
    exiftoose_format_decimal(out, value, precision, fixed);
}

fn diagnostic(prefix: const u8[:], path: const u8[:]) {
    write_stderr(prefix);
    write_stderr(path);
    write_stderr("\n");
}

fn plain_bytes(out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
               tags: u8[:][:], group: const u8[:], name: const u8[:], value: const u8[:]) {
    var text: u8[>..] = [];
    append_utf8(text, value);
    emit_tag(out, keys, options, tags, group, name, 0, text, false);
}

fn emit_scaled_duration(out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:],
                 group: const u8[:], name: const u8[:], ticks: i64, scale: i64) {
    if scale <= 0 || ticks < 0 { return; }
    let duration = (ticks as f64) / scale;
    if options.numeric {
        emit_decimal(out, keys, options, tags, group, name, duration, 15, false);
    } else {
        let text = if duration == 0.0 { str("0 s") }
                   else if duration < 30.0 { str(decimal(duration, 2, true), " s") }
                   else { clock_duration(duration) };
        emit_tag(out, keys, options, tags, group, name, 0, text, false);
    }
}

fn clock_duration(seconds: f64) -> u8[>..] {
    let rounded = (seconds + 0.5) as! i64;
    let h = rounded / 3600;
    let m = (rounded / 60) % 60;
    let s = rounded % 60;
    return str(h, ":", if m < 10 { "0" } else { "" }, m, ":", if s < 10 { "0" } else { "" }, s);
}

fn append_utf16(data: const u8[:], little: bool, out: u8[>..]&) -> bool {
    if (data.len & 1) != 0 { return false; }
    var i = 0;
    while i < data.len {
        var cp = uint16(data, i, little);
        i += 2;
        if cp >= 0xd800 && cp <= 0xdbff {
            if i + 2 > data.len { return false; }
            let low = uint16(data, i, little);
            if low < 0xdc00 || low > 0xdfff { return false; }
            cp = 0x10000 + (cp - 0xd800) * 1024 + low - 0xdc00;
            i += 2;
        } else if cp >= 0xdc00 && cp <= 0xdfff {
            return false;
        }
        if cp != 0 { push_utf8(out, cp); }
    }
    return true;
}


fn number_text(text: const u8[:]) -> bool {
    let width = text.len;
    if width == 0 || width > 15 { return false; }
    let start = if text[0] == '-' { 1 } else { 0 };
    if width <= start || (width > start + 1 && text[start] == '0') { return false; }
    for c in text[start..] { if c < '0' || c > '9' { return false; } }
    return true;
}

fn emit_approx_duration(out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:],
                 bytes: i64, nominal: i64) {
    if nominal <= 0 || !options.composites { return; }
    let duration = ((bytes as f64) * 8.0) / nominal;
    if options.numeric {
        emit_decimal(out, keys, options, tags, "Composite", "Duration", duration, 15, false);
    } else {
        let description = if duration < 30.0 { str(decimal(duration, 2, true), " s (approx)") }
                          else { str(clock_duration(duration), " (approx)") };
        emit_tag(out, keys, options, tags, "Composite", "Duration", 0, description, false);
    }
}
