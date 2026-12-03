import .reader;
import .output;

let PDF_WORD = 1;
let PDF_NAME = 2;
let PDF_LITERAL = 3;
let PDF_HEX = 4;
let PDF_DICT = 5;
let PDF_END_DICT = 6;
let PDF_ARRAY = 7;
let PDF_END_ARRAY = 8;

struct PdfToken {
    kind: i64,
    start: i64,
    end: i64,
}

fn no_pdf_token() -> PdfToken {
    return PdfToken { kind: 0, start: -1, end: -1 };
}

fn pdf_space(c: u8) -> bool {
    return c == 0 || c == 9 || c == 10 || c == 12 || c == 13 || c == 32;
}

fn pdf_delimiter(c: u8) -> bool {
    return pdf_space(c) || byte_index("()<>[]{}/%", c) >= 0;
}

fn pdf_ws(data: const u8[:], offset: i64&) {
    while offset < data.len {
        let c = data[offset];
        if pdf_space(c) { offset += 1; }
        else if c == '%' {
            while offset < data.len && data[offset] != 10 && data[offset] != 13 { offset += 1; }
        } else { break; }
    }
}

fn pdf_token(data: const u8[:], offset: i64&) -> PdfToken {
    pdf_ws(data, offset);
    if offset >= data.len { return no_pdf_token(); }
    let start = offset;
    let c = data[offset];
    offset += 1;
    var kind = PDF_WORD;
    if c == '(' {
        kind = PDF_LITERAL;
        var depth = 1;
        while offset < data.len && depth > 0 {
            let next = data[offset];
            offset += 1;
            if next == '\\' {
                if offset == data.len { return no_pdf_token(); }
                offset += 1;
            } else if next == '(' {
                depth += 1;
                if depth > 32 { return no_pdf_token(); }
            } else if next == ')' {
                depth -= 1;
            }
        }
        if depth != 0 { return no_pdf_token(); }
    } else if c == '<' {
        if offset < data.len && data[offset] == '<' {
            offset += 1;
            kind = PDF_DICT;
        } else {
            while offset < data.len && data[offset] != '>' { offset += 1; }
            if offset == data.len { return no_pdf_token(); }
            offset += 1;
            kind = PDF_HEX;
        }
    } else if c == '>' {
        if offset == data.len || data[offset] != '>' { return no_pdf_token(); }
        offset += 1;
        kind = PDF_END_DICT;
    } else if c == '[' { kind = PDF_ARRAY; }
    else if c == ']' { kind = PDF_END_ARRAY; }
    else {
        if c == '/' { kind = PDF_NAME; }
        else if pdf_delimiter(c) { return no_pdf_token(); }
        while offset < data.len && !pdf_delimiter(data[offset]) { offset += 1; }
    }
    return PdfToken { kind: kind, start: start, end: offset };
}

fn pdf_is(data: const u8[:], token: PdfToken, value: const u8[:]) -> bool {
    return token.kind != 0 && data[token.start..token.end] == value;
}

fn pdf_number(data: const u8[:], token: PdfToken) -> i64 {
    if token.kind != PDF_WORD { return -1; }
    var value = 0;
    var start = token.start;
    if data[start] == '+' { start += 1; }
    if start == token.end { return -1; }
    for c in data[start..token.end] {
        if c < '0' || c > '9' { return -1; }
        let digit = (c - '0') as i64;
        if value > (0x7fffffffffffffff - digit) / 10 { return -1; }
        value = value * 10 + digit;
    }
    return value;
}

struct PdfRef {
    id: i64,
    generation: i64,
}

fn bad_pdf_ref() -> PdfRef {
    return PdfRef { id: -1, generation: -1 };
}

fn pdf_ref(data: const u8[:], token: PdfToken) -> PdfRef {
    let id = pdf_number(data, token);
    if id <= 0 { return bad_pdf_ref(); }
    var pos = token.end;
    let gen = pdf_number(data, pdf_token(data, pos));
    if gen < 0 || gen > 65535 || !pdf_is(data, pdf_token(data, pos), "R") { return bad_pdf_ref(); }
    return PdfRef { id: id, generation: gen };
}

fn pdf_skip(data: const u8[:], first: PdfToken, offset: i64&) -> bool {
    if first.kind == 0 || first.kind == PDF_END_DICT || first.kind == PDF_END_ARRAY { return false; }
    if first.kind == PDF_DICT || first.kind == PDF_ARRAY {
        var close: i64[32] = [0; 32];
        close[0] = if first.kind == PDF_DICT { PDF_END_DICT } else { PDF_END_ARRAY };
        var depth = 1;
        while depth > 0 {
            let token = pdf_token(data, offset);
            if token.kind == 0 { return false; }
            if token.kind == PDF_DICT || token.kind == PDF_ARRAY {
                if depth == close.len { return false; }
                close[depth] = if token.kind == PDF_DICT { PDF_END_DICT } else { PDF_END_ARRAY };
                depth += 1;
            } else if token.kind == PDF_END_DICT || token.kind == PDF_END_ARRAY {
                if close[depth - 1] != token.kind { return false; }
                depth -= 1;
            }
        }
    } else if pdf_number(data, first) > 0 {
        var look = offset;
        let gen = pdf_number(data, pdf_token(data, look));
        if gen >= 0 && gen <= 65535 && pdf_is(data, pdf_token(data, look), "R") { offset = look; }
    }
    return true;
}

fn pdf_field(data: const u8[:], dict: PdfToken, key: const u8[:]) -> PdfToken {
    if dict.kind != PDF_DICT { return no_pdf_token(); }
    var pos = dict.end;
    while pos < data.len {
        let name = pdf_token(data, pos);
        if name.kind != PDF_NAME { break; }
        let value = pdf_token(data, pos);
        if pdf_is(data, name, key) { return value; }
        if !pdf_skip(data, value, pos) { break; }
    }
    return no_pdf_token();
}

fn pdf_int_field(data: const u8[:], dict: PdfToken, key: const u8[:]) -> i64 {
    return pdf_number(data, pdf_field(data, dict, key));
}

fn pdf_hex(c: u8) -> i64 {
    if c >= '0' && c <= '9' { return c - '0'; }
    if c >= 'A' && c <= 'F' { return c - 'A' + 10; }
    if c >= 'a' && c <= 'f' { return c - 'a' + 10; }
    return -1;
}

fn pdf_decode_string(data: const u8[:], token: PdfToken, out: u8[>..]&) -> bool {
    if token.kind != PDF_LITERAL && token.kind != PDF_HEX { return false; }
    let value = data[token.start + 1..token.end - 1];
    var raw: u8[>..] = [];
    if token.kind == PDF_HEX {
        var high = -1;
        for c in value {
            if pdf_space(c) { continue; }
            let nibble = pdf_hex(c);
            if nibble < 0 { return false; }
            if high < 0 { high = nibble; }
            else { raw.push(((high << 4) | nibble) as u8); high = -1; }
        }
        if high >= 0 { raw.push((high << 4) as u8); }
    } else {
        var i = 0;
        while i < value.len {
            let c = value[i];
            i += 1;
            if c == '\\' {
                let next = value[i];
                i += 1;
                if next == 10 || next == 13 {
                    if next == 13 && i < value.len && value[i] == 10 { i += 1; }
                } else if next >= '0' && next <= '7' {
                    var octal = (next - '0') as i64;
                    for j in 2 {
                        if i >= value.len || value[i] < '0' || value[i] > '7' { break; }
                        octal = octal * 8 + (value[i] - '0');
                        i += 1;
                    }
                    raw.push((octal & 255) as u8);
                } else {
                    let expanded = if next == 'n' { 10 } else if next == 'r' { 13 }
                                   else if next == 't' { 9 } else if next == 'b' { 8 }
                                   else if next == 'f' { 12 } else { next };
                    raw.push(expanded);
                }
            } else {
                if c == 13 && i < value.len && value[i] == 10 { i += 1; }
                raw.push(if c == 13 { 10 } else { c });
            }
        }
    }
    if raw.len >= 2 && raw[..2] == "\xfe\xff" {
        return append_utf16(raw[2..], false, out);
    }
    if raw.len >= 2 && raw[..2] == "\xff\xfe" {
        return append_utf16(raw[2..], true, out);
    }
    if raw.len >= 3 && raw[..3] == "\xef\xbb\xbf" {
        append_utf8(out, raw[3..]);
        return true;
    }
    let ascii_specials = [0x02d8, 0x02c7, 0x02c6, 0x02d9, 0x02dd, 0x02db, 0x02da, 0x02dc];
    let high_specials = [0x2022, 0x2020, 0x2021, 0x2026, 0x2014, 0x2013, 0x0192, 0x2044,
                         0x2039, 0x203a, 0x2212, 0x2030, 0x201e, 0x201c, 0x201d, 0x2018,
                         0x2019, 0x201a, 0x2122, 0xfb01, 0xfb02, 0x0141, 0x0152, 0x0160,
                         0x0178, 0x017d, 0x0131, 0x0142, 0x0153, 0x0161, 0x017e, 0xfffd];
    for byte in raw {
        let code = if byte >= 0x18 && byte <= 0x1f { ascii_specials[byte - 0x18] }
                   else if byte >= 0x80 && byte <= 0x9f { high_specials[byte - 0x80] }
                   else if byte == 0xa0 { 0x20ac } else { byte };
        push_utf8(out, code);
    }
    return true;
}
