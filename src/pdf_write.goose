import .reader;
import .output;
import .pdf_syntax;
import .pdf_xref;

let PDF_WRITE_NAMES = ["Title", "Author", "Subject", "Keywords", "Creator", "Producer"];

fn pdf_write_name(tag: const u8[:]) -> const u8[:] {
    if tag.len <= 4 || !same_tag(tag[..4], "PDF:") { return ""; }
    for name in PDF_WRITE_NAMES {
        if same_tag(tag[4..], name) { return name; }
    }
    return "";
}

fn put_hex16(out: u8[>..]&, code: i64) {
    let digits = "0123456789ABCDEF";
    for i in 4 { out.push(digits[(code >> (12 - 4 * i)) & 15]); }
}

fn put_pdf_string(value: const u8[:], out: u8[>..]&) -> bool {
    out.append("<FEFF");
    var pos = 0;
    while pos < value.len {
        let width = utf8_length(value[pos..]);
        if width == 0 { return false; }
        var code = value[pos] as i64;
        if width > 1 {
            code &= (1 << (7 - width)) - 1;
            for c in value[pos + 1..pos + width] { code = (code << 6) | (c & 63); }
        }
        if code == 0 { return false; }
        if code >= 0x10000 {
            let split = code - 0x10000;
            put_hex16(out, 0xd800 + (split >> 10));
            put_hex16(out, 0xdc00 + (split & 1023));
        } else {
            put_hex16(out, code);
        }
        pos += width;
    }
    out.push('>');
    return true;
}

fn pdf_document_id(reader: Reader, start: i64, tail: u8[>..]&, table_size: i64&) -> bool {
    var bytes: u8[>..] = [];
    if !read_packet(reader, start, min(reader.size - start, MAX_METADATA_PACKET), bytes) {
        return false;
    }
    var pos = 0;
    let first = pdf_token(bytes, pos);
    var dict = no_pdf_token();
    if pdf_is(bytes, first, "xref") {
        while pos < bytes.len {
            let token = pdf_token(bytes, pos);
            if token.kind == 0 { return false; }
            if pdf_is(bytes, token, "trailer") {
                dict = pdf_token(bytes, pos);
                break;
            }
        }
    } else {
        if pdf_number(bytes, first) < 1 || pdf_number(bytes, pdf_token(bytes, pos)) < 0 ||
           !pdf_is(bytes, pdf_token(bytes, pos), "obj") { return false; }
        dict = pdf_token(bytes, pos);
    }
    table_size = pdf_int_field(bytes, dict, "/Size");
    if table_size < 1 || table_size > 0x7fffffff { return false; }
    let id = pdf_field(bytes, dict, "/ID");
    if id.kind != 0 {
        var end = id.end;
        if id.kind != PDF_ARRAY || !pdf_skip(bytes, id, end) { return false; }
        tail.append(bytes[id.start..end]);
    }
    return true;
}

fn pdf_name_matches(data: const u8[:], start: i64, end: i64, name: const u8[:]) -> bool {
    var pos = start;
    var index = 0;
    while pos < end && index < name.len {
        var c = data[pos];
        pos += 1;
        if c == '#' && pos + 1 < end {
            let high = pdf_hex(data[pos]);
            let low = pdf_hex(data[pos + 1]);
            if high < 0 || low < 0 { return false; }
            c = ((high << 4) | low) as u8;
            pos += 2;
        }
        if c != name[index] { return false; }
        index += 1;
    }
    return index == name.len && pos == end;
}

fn put_pdf_info(bytes: const u8[:], tag: const u8[:], value: const u8[:], out: u8[>..]&) -> i64 {
    out.append("<<\n");
    var present = false;
    if bytes.len > 0 {
        var pos = 0;
        let header = pdf_token(bytes, pos);
        if header.kind != PDF_DICT { return -1; }
        for count in 4096 {
            let key = pdf_token(bytes, pos);
            if key.kind == PDF_END_DICT { break; }
            if key.kind != PDF_NAME || count == 4095 { return -1; }
            let token = pdf_token(bytes, pos);
            if !pdf_skip(bytes, token, pos) { return -1; }
            if pdf_name_matches(bytes, key.start + 1, key.end, tag) {
                present = true;
            } else {
                if !within(bytes.len, key.start, pos - key.start) { return -1; }
                out.append(bytes[key.start..pos]);
                out.push('\n');
            }
        }
    }
    if value.len == 0 {
        if !present { return 1; }
    } else {
        out.push('/');
        out.append(tag);
        out.push(' ');
        if !put_pdf_string(value, out) { return -1; }
        out.push('\n');
    }
    out.append(">>\n");
    return 0;
}

fn put_padded_decimal(out: u8[>..]&, value: i64, width: i64) {
    let number = str(value);
    for i in width - number.len { out.push('0'); }
    out.append(number);
}

fn build_pdf_edit(reader: Reader, field: const u8[:], value: const u8[:], out: u8[>..]&) -> i64 {
    let tag = pdf_write_name(field);
    if tag.len == 0 || value.len > 4096 || reader.size >= 9999900000 { return -1; }
    var head: u8[>..] = [];
    if !read_at(reader, 0, min(reader.size, 8192), head) || head.len < 8 || head[..5] != "%PDF-" {
        return -1;
    }
    var pos = 0;
    if pdf_number(head, pdf_token(head, pos)) > 0 &&
       pdf_number(head, pdf_token(head, pos)) >= 0 && pdf_is(head, pdf_token(head, pos), "obj") &&
       pdf_int_field(head, pdf_token(head, pos), "/Linearized") > 0 { return -1; }
    let last = pdf_startxref(reader);
    if last < 0 { return -1; }

    var entries: PdfEntry[>..] = [];
    var trailer = PdfTrailer { root: bad_pdf_ref(), info: bad_pdf_ref(), info_set: false, encrypted: false };
    if !pdf_index(reader, entries, trailer) || trailer.encrypted { return -1; }
    let catalog = pdf_lookup(entries, trailer.root.id);
    if catalog.kind != 1 && catalog.kind != 2 { return -1; }
    var identifier: u8[>..] = [];
    var table_size = 0;
    if !pdf_document_id(reader, last, identifier, table_size) { return -1; }

    var before: u8[>..] = [];
    var file_start = -1;
    var ref = trailer.info;
    if ref.id > 0 {
        if !pdf_read_object(reader, entries, ref, before, file_start) { return -1; }
    } else {
        if value.len == 0 { return 1; }
        var next = table_size;
        for entry in entries { if entry.id >= next { next = entry.id + 1; } }
        if next >= 0x7fffffff { return -1; }
        ref = PdfRef { id: next, generation: 0 };
    }

    var info: u8[>..] = [];
    let status = put_pdf_info(before, tag, value, info);
    if status != 0 { return status; }
    out.push('\n');
    let object_offset = reader.size + out.len;
    out.append(str(ref.id, " ", ref.generation, " obj\n"));
    out.append(info);
    out.append("endobj\n");
    let xref_offset = reader.size + out.len;
    out.append(str("xref\n", ref.id, " 1\n"));
    put_padded_decimal(out, object_offset, 10);
    out.push(' ');
    put_padded_decimal(out, ref.generation, 5);
    out.append(" n \n");
    out.append(str("trailer\n<< /Size ", max(table_size, ref.id + 1),
                   " /Root ", trailer.root.id, " ", trailer.root.generation, " R",
                   " /Info ", ref.id, " ", ref.generation, " R /Prev ", last));
    if identifier.len > 0 {
        out.append(" /ID ");
        out.append(identifier);
    }
    out.append(str(" >>\nstartxref\n", xref_offset, "\n%%EOF\n"));
    return 0;
}

fn prepare_pdf_edit(reader: Reader, field: const u8[:], value: const u8[:],
                    expected: u8[>..]&, replacement: u8[>..]&) -> i64 {
    let count = min(reader.size, 4096);
    if !read_at(reader, reader.size - count, count, expected) { return -1; }
    var revision: u8[>..] = [];
    let status = build_pdf_edit(reader, field, value, revision);
    if status != 0 { return status; }
    if revision.len > 65537 - expected.len { return -1; }
    // Bind the append to the original end-of-file bytes, including startxref.
    replacement.append(expected);
    replacement.append(revision);
    return 0;
}
