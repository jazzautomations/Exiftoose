import .reader;
import .output;
import .xmp;

extern fn exiftoose_inflate_metadata(input: const u8[:], out: u8[>..]&) -> bool;

let PNG_TEXT_TAGS = ["Title", "Author", "Description", "Copyright", "CreationTime",
                     "Software", "Disclaimer", "Warning", "Source", "Comment",
                     "Make", "Model", "Artist"];

fn read_png_text(kind: const u8[:], data: const u8[:], out: u8[>..]&, keys: EmittedTag[>..]&,
                 options: Options, tags: u8[:][:]) -> bool {
    let sep = byte_index(data, 0);
    if sep < 1 || sep > 79 { return false; }
    let keyword = data[..sep];
    let rest = data[sep + 1..];
    let utf8 = kind == "iTXt";
    var compressed = kind == "zTXt";
    var text_offset = 0;
    var lang_begin = 0;
    var lang_end = 0;
    if utf8 {
        if rest.len < 4 || rest[0] > 1 || rest[1] != 0 { return false; }
        compressed = rest[0] == 1;
        let language = byte_index(rest[2..], 0);
        if language < 0 { return false; }
        lang_begin = 2;
        lang_end = lang_begin + language;
        let translated = byte_index(rest[lang_end + 1..], 0);
        if translated < 0 { return false; }
        text_offset = lang_end + 2 + translated;
    } else if compressed {
        if rest.len == 0 || rest[0] != 0 { return false; }
        text_offset = 1;
    }
    let lang = rest[lang_begin..lang_end];
    let raw = rest[text_offset..];

    let xmp = utf8 && keyword == "XML:com.adobe.xmp";
    if xmp {
        var packet: u8[>..] = [];
        if compressed {
            if !exiftoose_inflate_metadata(raw, packet) { return false; }
        } else { packet.append(raw); }
        return read_xmp(packet, out, keys, options, tags);
    }
    var tag: const u8[:] = "";
    for name in PNG_TEXT_TAGS {
        if same_tag(keyword, name) { tag = name; break; }
    }
    if keyword == "Creation Time" { tag = "CreationTime"; }
    if !xmp && tag.len == 0 { return true; }

    var decoded: u8[>..] = [];
    if compressed {
        if !exiftoose_inflate_metadata(raw, decoded) { return false; }
    } else {
        decoded.append(raw);
    }
    var text: u8[>..] = [];
    if utf8 { append_utf8(text, decoded); }
    else {
        for byte in decoded { push_utf8(text, byte); }
    }
    let output_name = if valid_language(lang) { str(tag, "-", lang) } else { str(tag) };
    emit_tag(out, keys, options, tags, "PNG", output_name, 0, text, false);
    return true;
}

fn two_digits(value: i64) -> u8[>..] {
    return str(if value < 10 { "0" } else { "" }, value);
}

fn png_time(data: const u8[:]) -> u8[>..] {
    let year = uint16(data, 0, false);
    let padding = if year < 10 { "000" } else if year < 100 { "00" } else if year < 1000 { "0" } else { "" };
    return str(padding, year, ":", two_digits(data[2]), ":", two_digits(data[3]), " ",
               two_digits(data[4]), ":", two_digits(data[5]), ":", two_digits(data[6]));
}
