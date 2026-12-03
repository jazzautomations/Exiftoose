import os;
import .output;
import .reader;

fn upper(byte: u8) -> bool {
    return byte >= 'A' && byte <= 'Z';
}

fn lower(byte: u8) -> bool {
    return byte >= 'a' && byte <= 'z';
}

fn caption(out: u8[>..]&, name: const u8[:]) {
    if name == "GPSDateTime" { out.append("GPS Date/Time"); return; }
    if name == "DateTimeOriginal" { out.append("Date/Time Original"); return; }
    var i = 0;
    while i < name.len {
        let c = name[i];
        if c == '-' {
            out.append(" (");
            out.append(name[i + 1..]);
            out.push(')');
            return;
        }
        if c == '_' { out.push(' '); i += 1; continue; }
        if i > 0 && upper(c) && (lower(name[i - 1]) ||
            (upper(name[i - 1]) && i + 1 < name.len && lower(name[i + 1]))) {
            out.push(' ');
        }
        out.push(c);
        i += 1;
    }
}

fn spaces(out: u8[>..]&, count: i64) {
    for i in max(count, 0) { out.push(' '); }
}

fn write_text_row(reader: Reader, bytes: const u8[:], keys: const EmittedTag[:],
                  index: i64, options: Options) -> bool {
    let record = keys[index];
    let end = if index + 1 < keys.len { keys[index + 1].start } else { bytes.len };
    if options.binary {
        if record.packet_offset < 0 {
            write_stdout(bytes[record.value..end]);
        } else {
            var consumed = 0;
            while consumed < record.packet_size {
                var chunk: u8[>..] = [];
                let count = min(record.packet_size - consumed, 65536);
                if !read_at(reader, record.packet_offset + consumed, count, chunk) { return false; }
                write_stdout(chunk);
                consumed += count;
            }
        }
        write_stdout(options.binary_terminator);
        return true;
    }
    let group = tag_group(bytes, record);
    let name = tag_name(bytes, record);
    var line: u8[>..] = [];
    if options.grouped {
        if options.short == 3 {
            line.append(group);
            line.push(' ');
        } else {
            line.push('[');
            line.append(group);
            line.push(']');
            if options.short == 2 { line.push(' '); }
            else { spaces(line, max(1, 16 - line.len)); }
        }
    }
    if options.short < 3 {
        let start = line.len;
        if options.short > 0 { line.append(name); }
        else { caption(line, name); }
        if options.short == 2 { line.append(": "); }
        else {
            spaces(line, max(1, 32 - (line.len - start)));
            line.append(": ");
        }
    }
    line.append(bytes[record.value..end]);
    line.push('\n');
    write_stdout(line);
    return true;
}

fn render_text(reader: Reader, bytes: const u8[:], keys: const EmittedTag[:],
               options: Options, tags: u8[:][:]) -> bool {
    if tags.len == 0 {
        for i in keys.len { if !write_text_row(reader, bytes, keys, i, options) { return false; } }
        return true;
    }
    var used: bool[>..] = [];
    for i in keys.len { used.push(false); }
    for tag in tags {
        for record, i in keys {
            if !used[i] && matches_selector(tag, tag_group(bytes, record), tag_name(bytes, record)) {
                if !write_text_row(reader, bytes, keys, i, options) { return false; }
                used[i] = true;
            }
        }
    }
    return true;
}
