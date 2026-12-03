import .reader;
import .pdf_syntax;
import .png_text;

let MAX_PDF_XREF = 65536;

struct PdfEntry {
    id: i64,
    kind: i64,
    offset: i64,
    generation: i64,
}

struct PdfTrailer {
    root: PdfRef,
    info: PdfRef,
    info_set: bool,
    encrypted: bool,
}

fn pdf_startxref(reader: Reader) -> i64 {
    var tail: u8[>..] = [];
    let length = min(reader.size, 65536);
    if !read_at(reader, reader.size - length, length, tail) { return -1; }
    var i = tail.len - 9;
    while i >= 0 {
        if tail[i..i + 9] == "startxref" {
            var pos = i + 9;
            let start = pdf_number(tail, pdf_token(tail, pos));
            while pos < tail.len && pdf_space(tail[pos]) { pos += 1; }
            if within(tail.len, pos, 5) && tail[pos..pos + 5] == "%%EOF" {
                return if start >= 0 && start < reader.size { start } else { -1 };
            }
        }
        i -= 1;
    }
    return -1;
}

fn pdf_trailer(data: const u8[:], dict: PdfToken, trailer: PdfTrailer&) -> bool {
    if dict.kind != PDF_DICT { return false; }
    let root = pdf_field(data, dict, "/Root");
    if trailer.root.id < 0 && root.kind != 0 {
        trailer.root = pdf_ref(data, root);
        if trailer.root.id < 0 { return false; }
    }
    let info = pdf_field(data, dict, "/Info");
    if !trailer.info_set && info.kind != 0 {
        trailer.info_set = true;
        trailer.info = pdf_ref(data, info);
        if trailer.info.id < 0 && !pdf_is(data, info, "null") { return false; }
    }
    if pdf_field(data, dict, "/Encrypt").kind != 0 { trailer.encrypted = true; }
    var end = dict.end;
    return pdf_skip(data, dict, end);
}

fn pdf_classic_xref(bytes: const u8[:], pos: i64&, reader: Reader,
                    entries: PdfEntry[>..]&, trailer: PdfTrailer&, previous: i64&) -> bool {
    while pos < bytes.len {
        let first = pdf_token(bytes, pos);
        if pdf_is(bytes, first, "trailer") {
            let dict = pdf_token(bytes, pos);
            if !pdf_trailer(bytes, dict, trailer) { return false; }
            previous = pdf_int_field(bytes, dict, "/Prev");
            return pdf_field(bytes, dict, "/XRefStm").kind == 0;
        }
        let start = pdf_number(bytes, first);
        let count = pdf_number(bytes, pdf_token(bytes, pos));
        if start < 0 || count < 0 || count > MAX_PDF_XREF - entries.len ||
           start > 0x7fffffff - count { return false; }
        for i in count {
            let offset = pdf_number(bytes, pdf_token(bytes, pos));
            let gen = pdf_number(bytes, pdf_token(bytes, pos));
            let tag = pdf_token(bytes, pos);
            let active = pdf_is(bytes, tag, "n");
            if offset < 0 || gen < 0 || gen > 65535 || (!active && !pdf_is(bytes, tag, "f")) ||
               (active && offset >= reader.size) { return false; }
            entries.push(PdfEntry { id: start + i, kind: if active { 1 } else { 0 },
                                    offset: offset, generation: gen });
        }
    }
    return false;
}

fn pdf_read_stream(reader: Reader, start: i64, prefix: const u8[:], dict: PdfToken,
                   length: i64, out: u8[>..]&) -> bool {
    var pos = dict.end;
    if !pdf_skip(prefix, dict, pos) || !pdf_is(prefix, pdf_token(prefix, pos), "stream") ||
       pos >= prefix.len { return false; }
    if prefix[pos] == '\r' {
        pos += 1;
        if pos < prefix.len && prefix[pos] == '\n' { pos += 1; }
    } else if prefix[pos] == '\n' { pos += 1; }
    else { return false; }
    if !within(reader.size, start, pos) || !within(reader.size, start + pos, length) { return false; }
    let filter = pdf_field(prefix, dict, "/Filter");
    if filter.kind == 0 { return read_packet(reader, start + pos, length, out); }
    var valid = pdf_is(prefix, filter, "/FlateDecode") || pdf_is(prefix, filter, "/Fl");
    if filter.kind == PDF_ARRAY {
        var at = filter.end;
        valid = pdf_is(prefix, pdf_token(prefix, at), "/FlateDecode") &&
                pdf_token(prefix, at).kind == PDF_END_ARRAY;
    }
    var compressed: u8[>..] = [];
    return valid && read_packet(reader, start + pos, length, compressed) &&
           exiftoose_inflate_metadata(compressed, out);
}

fn pdf_xref_records(data: const u8[:], pos: i64&, widths: const i64[:], first: i64, count: i64,
                    entries: PdfEntry[>..]&, reader: Reader) -> bool {
    let width = widths[0] + widths[1] + widths[2];
    if count < 0 || count > MAX_PDF_XREF - entries.len || first < 0 ||
       first > 0x7fffffff - count || !within(data.len, pos, count * width) { return false; }
    for i in count {
        let kind = if widths[0] == 0 { 1 } else { be_integer(data, pos, widths[0]) };
        let offset = be_integer(data, pos + widths[0], widths[1]);
        let other = be_integer(data, pos + widths[0] + widths[1], widths[2]);
        if kind < 0 || offset < 0 || other < 0 || (kind == 1 && offset >= reader.size) { return false; }
        entries.push(PdfEntry { id: first + i, kind: kind, offset: offset, generation: other });
        pos += width;
    }
    return true;
}

fn pdf_xref_unpredict(data: const u8[:], width: i64, params: PdfToken,
                      header: const u8[:], out: u8[>..]&) -> bool {
    let predictor = pdf_int_field(header, params, "/Predictor");
    if predictor < 2 { out.append(data); return true; }
    let columns = pdf_int_field(header, params, "/Columns");
    let bits = pdf_int_field(header, params, "/BitsPerComponent");
    let colors = pdf_int_field(header, params, "/Colors");
    if predictor < 10 || predictor > 15 || columns != width || (bits >= 0 && bits != 8) ||
       (colors >= 0 && colors != 1) || data.len % (width + 1) != 0 { return false; }
    for row in data.len / (width + 1) {
        let input = row * (width + 1);
        let filter = data[input];
        if filter > 4 { return false; }
        for column in width {
            let left = if column > 0 { out[out.len - 1] as i64 } else { 0 };
            let up = if row > 0 { out[out.len - width] as i64 } else { 0 };
            let diagonal = if column > 0 && row > 0 { out[out.len - width - 1] as i64 } else { 0 };
            var x = data[input + 1 + column] as i64;
            if filter == 1 { x += left; }
            else if filter == 2 { x += up; }
            else if filter == 3 { x += (left + up) / 2; }
            else if filter == 4 {
                let a = abs(up - diagonal);
                let b = abs(left - diagonal);
                let c = abs(left + up - 2 * diagonal);
                x += if a <= b && a <= c { left } else if b <= c { up } else { diagonal };
            }
            out.push((x & 255) as u8);
        }
    }
    return true;
}

fn pdf_stream_xref(prefix: const u8[:], first: PdfToken, pos: i64&, start: i64, reader: Reader,
                   entries: PdfEntry[>..]&, trailer: PdfTrailer&, previous: i64&) -> bool {
    let id = pdf_number(prefix, first);
    let gen = pdf_number(prefix, pdf_token(prefix, pos));
    if id <= 0 || gen < 0 || !pdf_is(prefix, pdf_token(prefix, pos), "obj") { return false; }
    let dict = pdf_token(prefix, pos);
    if !pdf_is(prefix, pdf_field(prefix, dict, "/Type"), "/XRef") || !pdf_trailer(prefix, dict, trailer) {
        return false;
    }
    previous = pdf_int_field(prefix, dict, "/Prev");
    let layout = pdf_field(prefix, dict, "/W");
    if layout.kind != PDF_ARRAY { return false; }
    var at = layout.end;
    var widths: i64[3] = [0; 3];
    for i in 3 {
        widths[i] = pdf_number(prefix, pdf_token(prefix, at));
        if widths[i] < 0 || widths[i] > 8 { return false; }
    }
    let width = widths[0] + widths[1] + widths[2];
    if width <= 0 || pdf_token(prefix, at).kind != PDF_END_ARRAY { return false; }
    var stream: u8[>..] = [];
    if !pdf_read_stream(reader, start, prefix, dict, pdf_int_field(prefix, dict, "/Length"), stream) {
        return false;
    }
    var data: u8[>..] = [];
    if !pdf_xref_unpredict(stream, width, pdf_field(prefix, dict, "/DecodeParms"), prefix, data) { return false; }
    let ranges = pdf_field(prefix, dict, "/Index");
    var offset = 0;
    if ranges.kind == 0 {
        let count = pdf_int_field(prefix, dict, "/Size");
        if !pdf_xref_records(data, offset, widths, 0, count, entries, reader) { return false; }
    } else {
        if ranges.kind != PDF_ARRAY { return false; }
        at = ranges.end;
        while true {
            let token = pdf_token(prefix, at);
            if token.kind == PDF_END_ARRAY { break; }
            let base = pdf_number(prefix, token);
            let count = pdf_number(prefix, pdf_token(prefix, at));
            if !pdf_xref_records(data, offset, widths, base, count, entries, reader) { return false; }
        }
    }
    return offset == data.len;
}

fn pdf_index(reader: Reader, entries: PdfEntry[>..]&, trailer: PdfTrailer&) -> bool {
    var start = pdf_startxref(reader);
    var visited: i64[>..] = [];
    for level in 32 {
        if start < 0 { return level > 0 && trailer.root.id > 0; }
        for previous in visited { if previous == start { return false; } }
        visited.push(start);
        var bytes: u8[>..] = [];
        if !read_packet(reader, start, min(reader.size - start, MAX_METADATA_PACKET), bytes) { return false; }
        var pos = 0;
        let first = pdf_token(bytes, pos);
        var previous = -1;
        let valid = if pdf_is(bytes, first, "xref") {
            pdf_classic_xref(bytes, pos, reader, entries, trailer, previous)
        } else {
            pdf_stream_xref(bytes, first, pos, start, reader, entries, trailer, previous)
        };
        if !valid { return false; }
        start = previous;
    }
    return start < 0 && trailer.root.id > 0;
}

fn pdf_lookup(entries: const PdfEntry[:], id: i64) -> PdfEntry {
    for entry in entries { if entry.id == id { return entry; } }
    return PdfEntry { id: id, kind: 0, offset: -1, generation: -1 };
}

fn pdf_obj_header(bytes: const u8[:], id: i64, generation: i64, at: i64&) -> bool {
    return pdf_number(bytes, pdf_token(bytes, at)) == id &&
           pdf_number(bytes, pdf_token(bytes, at)) == generation &&
           pdf_is(bytes, pdf_token(bytes, at), "obj");
}

fn pdf_read_object(reader: Reader, entries: const PdfEntry[:], ref: PdfRef,
                   out: u8[>..]&, file_start: i64&) -> bool {
    let entry = pdf_lookup(entries, ref.id);
    if entry.kind == 1 {
        if entry.generation != ref.generation { return false; }
        var bytes: u8[>..] = [];
        if !read_packet(reader, entry.offset, min(reader.size - entry.offset, 65536), bytes) { return false; }
        var pos = 0;
        if !pdf_obj_header(bytes, ref.id, ref.generation, pos) { return false; }
        out.append(bytes[pos..]);
        file_start = entry.offset + pos;
        return true;
    }
    if entry.kind != 2 || ref.generation != 0 { return false; }
    let storage = pdf_lookup(entries, entry.offset);
    if storage.kind != 1 || storage.generation != 0 { return false; }
    var prefix: u8[>..] = [];
    if !read_packet(reader, storage.offset, min(reader.size - storage.offset, 65536), prefix) { return false; }
    var start = 0;
    if !pdf_obj_header(prefix, storage.id, storage.generation, start) { return false; }
    let dict = pdf_token(prefix, start);
    if !pdf_is(prefix, pdf_field(prefix, dict, "/Type"), "/ObjStm") { return false; }
    let count = pdf_int_field(prefix, dict, "/N");
    let first = pdf_int_field(prefix, dict, "/First");
    if count < 1 || count > 4096 || entry.generation >= count || first < 0 { return false; }
    var stream: u8[>..] = [];
    if !pdf_read_stream(reader, storage.offset, prefix, dict,
                        pdf_int_field(prefix, dict, "/Length"), stream) || first > stream.len { return false; }
    let index = stream[..first];
    var pos = 0;
    var start_item = -1;
    var end_item = stream.len - first;
    for i in count {
        let id = pdf_number(index, pdf_token(index, pos));
        let offset = pdf_number(index, pdf_token(index, pos));
        if id <= 0 || !within(end_item, offset, 0) { return false; }
        if i == entry.generation {
            if id != ref.id { return false; }
            start_item = offset;
        } else if i == entry.generation + 1 {
            end_item = offset;
            break;
        }
    }
    if start_item < 0 || start_item >= end_item { return false; }
    out.append(stream[first + start_item..first + end_item]);
    file_start = -1;
    return true;
}
