import json;
import .reader;
import .output;
import .pdf_syntax;
import .pdf_xref;
import .xmp;

struct PdfInfoField {
    key: const u8[:],
    name: const u8[:],
}

let PDF_INFO_FIELDS = [
    PdfInfoField { key: "/Title", name: "Title" },
    PdfInfoField { key: "/Author", name: "Author" },
    PdfInfoField { key: "/Subject", name: "Subject" },
    PdfInfoField { key: "/Keywords", name: "Keywords" },
    PdfInfoField { key: "/Creator", name: "Creator" },
    PdfInfoField { key: "/Producer", name: "Producer" },
    PdfInfoField { key: "/CreationDate", name: "CreateDate" },
    PdfInfoField { key: "/ModDate", name: "ModifyDate" },
    PdfInfoField { key: "/Trapped", name: "Trapped" },
];

fn pdf_date(text: const u8[:]) -> u8[>..] {
    let start = if text.len >= 2 && text[..2] == "D:" { 2 } else { 0 };
    let value = text[start..];
    if value.len < 4 { return str(value); }
    var pos = 0;
    while pos < value.len && pos < 14 && value[pos] >= '0' && value[pos] <= '9' { pos += 1; }
    if pos < 4 || (pos & 1) != 0 { return str(value); }
    var date: u8[>..] = [];
    date.append(value[..4]);
    for i in (pos - 4) / 2 {
        let offset = 4 + i * 2;
        date.push(if i == 2 { ' ' } else { ':' });
        date.append(value[offset..offset+2]);
    }
    let zone = value[pos..];
    if zone.len >= 6 && (zone[0] == '+' || zone[0] == '-') && zone[3] == '\'' {
        date.append(zone[..3]);
        date.push(':');
        date.append(zone[4..6]);
    } else if zone.len == 5 && (zone[0] == '+' || zone[0] == '-') {
        date.append(zone[..3]);
        date.push(':');
        date.append(zone[3..]);
    } else {
        date.append(zone);
    }
    return date;
}

fn pdf_keyword_bounds(value: const u8[:], start: i64&, end: i64&) {
    while start < end && pdf_space(value[start]) { start += 1; }
    while end > start && pdf_space(value[end - 1]) { end -= 1; }
}

fn emit_pdf_keywords(text: const u8[:], out: u8[>..]&, keys: EmittedTag[>..]&,
                     options: Options, tags: u8[:][:]) {
    if options.binary && !options.json {
        emit_tag(out, keys, options, tags, "PDF", "Keywords", 0, text, false);
        return;
    }
    var count = 0;
    var start = 0;
    for pos in text.len + 1 {
        if pos != text.len && text[pos] != ',' && text[pos] != ';' { continue; }
        var left = start;
        var right = pos;
        pdf_keyword_bounds(text, left, right);
        if left < right { count += 1; }
        start = pos + 1;
    }
    if count <= 1 {
        emit_tag(out, keys, options, tags, "PDF", "Keywords", 0, text, false);
        return;
    }
    if !start_tag(out, keys, options, tags, "PDF", "Keywords") { return; }
    var joined: u8[>..] = [];
    if writes_list_array(options) { out.push('['); }
    start = 0;
    var written = false;
    for pos in text.len + 1 {
        if pos != text.len && text[pos] != ',' && text[pos] != ';' { continue; }
        var left = start;
        var right = pos;
        start = pos + 1;
        pdf_keyword_bounds(text, left, right);
        if left == right { continue; }
        append_list_item(out, joined, options, text[left..right], !written);
        written = true;
    }
    finish_list(out, joined, options);
}

fn emit_pdf_info(bytes: const u8[:], dict: PdfToken, out: u8[>..]&, keys: EmittedTag[>..]&,
                  options: Options, tags: u8[:][:]) -> bool {
    if dict.kind != PDF_DICT { return false; }
    for field in PDF_INFO_FIELDS {
        let token = pdf_field(bytes, dict, field.key);
        if token.kind == 0 { continue; }
        if field.name == "Trapped" {
            let yes = pdf_is(bytes, token, "/True");
            let no = pdf_is(bytes, token, "/False");
            if yes || no {
                if start_tag(out, keys, options, tags, "PDF", field.name) {
                    if options.json { json::format_bool(out, yes); }
                    else { out.append(if yes { "True" } else { "False" }); }
                }
            } else if pdf_is(bytes, token, "/Unknown") {
                emit_tag(out, keys, options, tags, "PDF", field.name, 0, "Unknown", false);
            }
            continue;
        }
        var text: u8[>..] = [];
        if token.kind != PDF_LITERAL && token.kind != PDF_HEX { continue; }
        if !pdf_decode_string(bytes, token, text) { return false; }
        if field.name == "Keywords" {
            emit_pdf_keywords(text, out, keys, options, tags);
        } else if field.name == "CreateDate" || field.name == "ModifyDate" {
            let date = pdf_date(text);
            emit_tag(out, keys, options, tags, "PDF", field.name, 0, date, false);
        } else {
            if start_tag(out, keys, options, tags, "PDF", field.name) {
                if options.json && !number_text(text) { json::format_string(out, text); }
                else { out.append(text); }
            }
        }
    }
    return true;
}

fn pdf_metadata_stream(reader: Reader, entries: const PdfEntry[:], ref: PdfRef,
                        out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    var prefix: u8[>..] = [];
    var start = -1;
    if !pdf_read_object(reader, entries, ref, prefix, start) || start < 0 { return false; }
    var pos = 0;
    let dict = pdf_token(prefix, pos);
    if !pdf_is(prefix, pdf_field(prefix, dict, "/Subtype"), "/XML") { return false; }
    let token = pdf_field(prefix, dict, "/Length");
    let link = pdf_ref(prefix, token);
    var length = pdf_number(prefix, token);
    if link.id > 0 {
        var number: u8[>..] = [];
        var location = -1;
        if !pdf_read_object(reader, entries, link, number, location) { return false; }
        pos = 0;
        length = pdf_number(number, pdf_token(number, pos));
    }
    var packet: u8[>..] = [];
    return pdf_read_stream(reader, start, prefix, dict, length, packet) &&
           read_xmp(packet, out, keys, options, tags);
}

fn pdf_catalog(reader: Reader, entries: const PdfEntry[:], root: PdfRef,
                out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    var bytes: u8[>..] = [];
    var start = -1;
    if !pdf_read_object(reader, entries, root, bytes, start) { return false; }
    var pos = 0;
    let catalog = pdf_token(bytes, pos);
    if !pdf_is(bytes, pdf_field(bytes, catalog, "/Type"), "/Catalog") { return false; }
    let pages = pdf_ref(bytes, pdf_field(bytes, catalog, "/Pages"));
    if pages.id > 0 {
        var page_tree: u8[>..] = [];
        if !pdf_read_object(reader, entries, pages, page_tree, start) { return false; }
        pos = 0;
        let root = pdf_token(page_tree, pos);
        let count = pdf_int_field(page_tree, root, "/Count");
        if count >= 0 { emit_tag(out, keys, options, tags, "PDF", "PageCount", count, "", true); }
    }
    let metadata = pdf_ref(bytes, pdf_field(bytes, catalog, "/Metadata"));
    return metadata.id < 0 || pdf_metadata_stream(reader, entries, metadata, out, keys, options, tags);
}

fn read_pdf(reader: Reader, out: u8[>..]&, keys: EmittedTag[>..]&,
             options: Options, tags: u8[:][:]) -> bool {
    var head: u8[>..] = [];
    if !read_at(reader, 0, min(reader.size, 8192), head) || head.len < 8 || head[..5] != "%PDF-" ||
       head[5] < '1' || head[5] > '2' || head[6] != '.' || head[7] < '0' || head[7] > '9' {
        return false;
    }
    if start_tag(out, keys, options, tags, "PDF", "PDFVersion") { out.append(head[5..8]); }

    var pos = 0;
    let first = pdf_number(head, pdf_token(head, pos));
    let generation = pdf_number(head, pdf_token(head, pos));
    let has_object = first > 0 && generation >= 0 && pdf_is(head, pdf_token(head, pos), "obj");
    let linear = has_object && pdf_int_field(head, pdf_token(head, pos), "/Linearized") == 1;
    if start_tag(out, keys, options, tags, "PDF", "Linearized") {
        if !options.numeric {
            let value = if linear { "Yes" } else { "No" };
            if options.json { json::format_string(out, value); } else { out.append(value); }
        } else if options.json { json::format_bool(out, linear); }
        else { out.append(if linear { "1" } else { "0" }); }
    }

    var trailer = PdfTrailer { root: bad_pdf_ref(), info: bad_pdf_ref(),
                               info_set: false, encrypted: false };
    var entries: PdfEntry[>..] = [];
    if !pdf_index(reader, entries, trailer) || trailer.encrypted ||
       !pdf_catalog(reader, entries, trailer.root, out, keys, options, tags) { return false; }
    if trailer.info.id < 0 { return true; }
    var info: u8[>..] = [];
    var file_start = -1;
    if !pdf_read_object(reader, entries, trailer.info, info, file_start) { return false; }
    pos = 0;
    return emit_pdf_info(info, pdf_token(info, pos), out, keys, options, tags);
}
