import .reader;
import .output;

let CANON_MAKERNOTE_MAX_ENTRIES = 128;

struct CanonMakerNoteField {
    id: i64,
    name: const u8[:],
}

let CANON_MAKERNOTE_FIELDS = [
    CanonMakerNoteField { id: 0x0006, name: "CanonImageType" },
    CanonMakerNoteField { id: 0x0007, name: "CanonFirmwareVersion" },
    CanonMakerNoteField { id: 0x0009, name: "OwnerName" },
    CanonMakerNoteField { id: 0x000c, name: "SerialNumber" },
];

struct CanonMakerNoteValue {
    field: i64,
    start: i64,
    end: i64,
}

fn read_canon_makernote(reader: Reader, offset: i64, length: i64, little: bool,
                        out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
                        tags: u8[:][:]) {
    if length < 2 || length > 512 * 1024 || !within(reader.size, offset, length) { return; }
    var count_bytes: u8[>..] = [];
    if !read_at(reader, offset, 2, count_bytes) { return; }
    let count = uint16(count_bytes, 0, little);
    if count == 0 || count > CANON_MAKERNOTE_MAX_ENTRIES || !within(length, 2, count * 12 + 4) { return; }
    var entries: u8[>..] = [];
    if !read_at(reader, offset + 2, count * 12, entries) { return; }
    var has_image_type = false;
    var has_firmware = false;
    var storage: u8[>..] = [];
    var values: CanonMakerNoteValue[>..] = [];
    var file_number = -1;
    var file_number_numeric = false;
    for index in count {
        let entry = entries[index * 12..index * 12 + 12];
        let id = uint16(entry, 0, little);
        if id == 0x0008 && uint32(entry, 4, little) == 1 {
            let kind = uint16(entry, 2, little);
            if kind == 4 { file_number = uint32(entry, 8, little); }
            else if kind == 7 { file_number = entry[8]; file_number_numeric = true; }
            continue;
        }
        for field in CANON_MAKERNOTE_FIELDS {
            if id != field.id { continue; }
            let kind = uint16(entry, 2, little);
            let size = uint32(entry, 4, little);
            if kind != 2 || size == 0 || size > 256 { break; }
            var value: u8[>..] = [];
            if size <= 4 { value.append(entry[8..8 + size]); }
            else {
                let value_offset = uint32(entry, 8, little);
                if value_offset < 8 || !within(reader.size, value_offset, size) ||
                   !read_at(reader, value_offset, size, value) { break; }
            }
            let zero = byte_index(value, 0);
            let end = if zero < 0 { value.len } else { zero };
            if end == 0 { break; }
            let raw = value[..end];
            var text: u8[>..] = [];
            append_utf8(text, raw);
            var padded_serial: u8[>..] = [];
            if field.id == 0x000c && text.len == 9 {
                var digits = true;
                for c in text { digits = digits && c >= '0' && c <= '9'; }
                if digits { padded_serial.append("0"); padded_serial.append(text); }
            }
            let value_start = storage.len;
            if padded_serial.len > 0 { storage.append(padded_serial); }
            else { storage.append(text); }
            values.push(CanonMakerNoteValue { field: field.id, start: value_start, end: storage.len });
            has_image_type = has_image_type || field.id == 0x0006;
            has_firmware = has_firmware || field.id == 0x0007;
            break;
        }
    }
    // A few recognized directory entries are required to avoid treating arbitrary
    // unsigned MakerNotes as Canon when the outer camera make is unavailable here.
    if !has_image_type || !has_firmware { return; }
    if file_number >= 0 {
        var display: u8[>..] = [];
        var digits: u8[>..] = [];
        json::format_int(digits, file_number);
        if digits.len > 4 {
            display.append(digits[..digits.len - 4]);
            display.append("-");
            display.append(digits[digits.len - 4..]);
        } else { display.append(digits); }
        emit_tag(out, keys, options, tags, "Canon", "FileNumber", file_number,
                 display, options.numeric || file_number_numeric);
    }
    for value in values {
        for field in CANON_MAKERNOTE_FIELDS {
            if value.field == field.id {
                emit_tag(out, keys, options, tags, "Canon", field.name, 0,
                         storage[value.start..value.end], false);
                break;
            }
        }
    }
}
