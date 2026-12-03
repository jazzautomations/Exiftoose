import .reader;
import .output;
import .fuji_makernote;
import .camera_notes;
import .canon_makernote;
import .sony_makernote;
import .pentax_makernote;

let MAX_MAKERNOTE_SIZE = 512 * 1024;
let MAX_MAKERNOTE_ENTRIES = 128;

fn maker_note_text(data: const u8[:]) -> const u8[:] {
    var length = 0;
    for c in data { if c == 0 { break; } length += 1; }
    return data[..length];
}

fn maker_note_number(data: const u8[:]) -> i64 {
    if data.len == 0 { return -1; }
    var value = 0;
    for c in data {
        if c < '0' || c > '9' { return -1; }
        let digit = (c - '0') as i64;
        if value > (2147483647 - digit) / 10 { return -1; }
        value = value * 10 + digit;
    }
    return value;
}

fn maker_note_ascii(data: const u8[:], offset: i64, count: i64,
                    inline: const u8[:], out: u8[>..]&) -> bool {
    if count <= 4 { out.append(inline[..count]); return true; }
    if count > 256 || !within(data.len, offset, count) { return false; }
    out.append(data[offset..offset + count]);
    return true;
}

// Nikon type 3 stores a TIFF header after the eight-byte Nikon signature/version
// and uses that embedded TIFF header as the base for every directory/data offset.
fn read_nikon_type3(reader: Reader, offset: i64, length: i64,
                    out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
                    tags: u8[:][:]) {
    if length < 18 || length > MAX_MAKERNOTE_SIZE || !within(reader.size, offset, length) { return; }
    var note: u8[>..] = [];
    if !read_packet(reader, offset, length, note) || note[..6] != "Nikon\x00" ||
       note[6] != 2 || note[7] != 16 { return; }
    let base = 10;
    let little = note[base..base + 2] == "II";
    if !little && note[base..base + 2] != "MM" { return; }
    if uint16(note, base + 2, little) != 42 { return; }
    let ifd = base + uint32(note, base + 4, little);
    if !within(note.len, ifd, 2) { return; }
    let count = uint16(note, ifd, little);
    if count > MAX_MAKERNOTE_ENTRIES || !within(note.len, ifd + 2, count * 12 + 4) { return; }

    for i in count {
        let entry = note[ifd + 2 + i * 12..ifd + 14 + i * 12];
        let id = uint16(entry, 0, little);
        let kind = uint16(entry, 2, little);
        let item_count = uint32(entry, 4, little);
        var field = "";
        var is_version = false;
        if id == 1 { field = "MakerNoteVersion"; is_version = true; }
        else if id == 4 { field = "Quality"; }
        else if id == 5 { field = "WhiteBalance"; }
        else if id == 7 { field = "FocusMode"; }
        else if id == 0x001d { field = "SerialNumber"; }
        else { continue; }

        var value: u8[>..] = [];
        if is_version {
            if kind != 7 || item_count != 4 { continue; }
            let major = entry[8] as i64;
            let minor = entry[9] as i64;
            emit_decimal(out, keys, options, tags, "Nikon", field,
                         major * 10.0 + minor / 10.0, 3, true);
        } else {
            if kind != 2 || item_count == 0 || item_count > 256 { continue; }
            let data_offset = uint32(entry, 8, little);
            if !maker_note_ascii(note, base + data_offset, item_count, entry[8..12], value) { continue; }
            let raw = maker_note_text(value);
            if raw.len == 0 { continue; }
            var text: u8[>..] = [];
            append_utf8(text, raw);
            if field == "SerialNumber" {
                let number = maker_note_number(text);
                if number >= 0 { emit_tag(out, keys, options, tags, "Nikon", field, number, "", true); }
                else { emit_tag(out, keys, options, tags, "Nikon", field, 0, text, false); }
            } else if field == "Quality" && text == "FINE" {
                emit_tag(out, keys, options, tags, "Nikon", field, 0, "Fine", false);
            } else if field == "WhiteBalance" && text == "AUTO" {
                emit_tag(out, keys, options, tags, "Nikon", field, 0, "Auto", false);
            } else {
                emit_tag(out, keys, options, tags, "Nikon", field, 0, text, false);
            }
        }
    }
}

fn read_makernote(reader: Reader, offset: i64, length: i64, little: bool,
                  out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
                  tags: u8[:][:]) {
    if length < 6 || length > MAX_MAKERNOTE_SIZE || !within(reader.size, offset, length) { return; }
    var signature: u8[>..] = [];
    if !read_at(reader, offset, min(length, 12), signature) { return; }
    if signature.len >= 8 && signature[..6] == "Nikon\x00" &&
       signature[6] == 2 && signature[7] == 16 {
        read_nikon_type3(reader, offset, length, out, keys, options, tags);
    } else if signature.len >= 8 && signature[..8] == "FUJIFILM" {
        var note: u8[>..] = [];
        if read_packet(reader, offset, length, note) { read_fuji_note(note, out, keys, options, tags); }
    } else if signature.len >= 10 && signature[..8] == "OLYMPUS\x00" {
        let note_little = signature[8..10] == "II";
        if note_little || signature[8..10] == "MM" {
            read_camera_ifd(reader, offset, length, 12, note_little, true, true, out, keys, options, tags);
        }
    } else if signature[..6] == "OLYMP\x00" {
        read_camera_ifd(reader, offset, length, 8, little, false, true, out, keys, options, tags);
    } else if signature.len >= 12 && signature[..10] == "Panasonic\x00" {
        read_camera_ifd(reader, offset, length, 12, little, false, false, out, keys, options, tags);
    } else if signature.len >= 12 && signature[..9] == "SONY DSC " && signature[9..12] == "\0\0\0" {
        read_sony_makernote(reader, offset, length, little, out, keys, options, tags);
    } else if signature.len >= 8 && signature[..8] == "PENTAX \x00" {
        read_pentax_makernote(reader, offset, length, little, false, out, keys, options, tags);
    } else if signature.len >= 4 && signature[..4] == "AOC\x00" {
        read_pentax_makernote(reader, offset, length, little, false, out, keys, options, tags);
    } else if signature.len >= 8 && signature[..6] == "RICOH\x00" {
        read_pentax_makernote(reader, offset, length, little, true, out, keys, options, tags);
    } else {
        read_canon_makernote(reader, offset, length, little, out, keys, options, tags);
    }
}
