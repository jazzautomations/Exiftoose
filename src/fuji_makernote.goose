import .reader;
import .output;

let MAX_FUJI_NOTE_ENTRIES = 1024;

struct FujiNoteField {
    id: i64,
    name: const u8[:],
    kind: i64,
}

let FUJI_NOTE_FIELDS = [
    FujiNoteField { id: 0x0000, name: "Version", kind: 7 },
    FujiNoteField { id: 0x0010, name: "InternalSerialNumber", kind: 2 },
    FujiNoteField { id: 0x1000, name: "Quality", kind: 2 },
    FujiNoteField { id: 0x1001, name: "Sharpness", kind: 3 },
    FujiNoteField { id: 0x1002, name: "WhiteBalance", kind: 3 },
    FujiNoteField { id: 0x1005, name: "ColorTemperature", kind: 3 },
    FujiNoteField { id: 0x1010, name: "FujiFlashMode", kind: 3 },
    FujiNoteField { id: 0x1020, name: "Macro", kind: 3 },
    FujiNoteField { id: 0x1021, name: "FocusMode", kind: 3 },
    FujiNoteField { id: 0x1030, name: "SlowSync", kind: 3 },
    FujiNoteField { id: 0x1032, name: "ExposureCount", kind: 3 },
    FujiNoteField { id: 0x1101, name: "SequenceNumber", kind: 3 },
    FujiNoteField { id: 0x1210, name: "ColorMode", kind: 3 },
];

struct FujiLabel {
    value: i64,
    text: const u8[:],
}

let FUJI_BALANCE = [
    FujiLabel { value: 0, text: "Auto" },
    FujiLabel { value: 1, text: "Auto (white priority)" },
    FujiLabel { value: 2, text: "Auto (ambiance priority)" },
    FujiLabel { value: 0x100, text: "Daylight" },
    FujiLabel { value: 0x200, text: "Cloudy" },
    FujiLabel { value: 0x300, text: "Daylight Fluorescent" },
    FujiLabel { value: 0x301, text: "Day White Fluorescent" },
    FujiLabel { value: 0x302, text: "White Fluorescent" },
    FujiLabel { value: 0x303, text: "Warm White Fluorescent" },
    FujiLabel { value: 0x304, text: "Living Room Warm White Fluorescent" },
    FujiLabel { value: 0x400, text: "Incandescent" },
    FujiLabel { value: 0x500, text: "Flash" },
    FujiLabel { value: 0x600, text: "Underwater" },
    FujiLabel { value: 0xf00, text: "Custom" },
    FujiLabel { value: 0xf01, text: "Custom2" },
    FujiLabel { value: 0xf02, text: "Custom3" },
    FujiLabel { value: 0xf03, text: "Custom4" },
    FujiLabel { value: 0xf04, text: "Custom5" },
    FujiLabel { value: 0xff0, text: "Kelvin" },
];

fn fuji_note_label(id: i64, value: i64) -> const u8[:] {
    if id == 0x1001 {
        let levels = ["-4 (softest)", "-3 (very soft)", "-2 (soft)", "0 (normal)",
                      "+2 (hard)", "+3 (very hard)", "+4 (hardest)"];
        if value < levels.len { return levels[value]; }
        if value == 0x82 { return "-1 (medium soft)"; }
        if value == 0x84 { return "+1 (medium hard)"; }
        if value == 0x8000 { return "Film Simulation"; }
        if value == 0xffff { return "n/a"; }
    } else if id == 0x1002 {
        for label in FUJI_BALANCE { if label.value == value { return label.text; } }
    } else if id == 0x1010 {
        let modes = ["Auto", "On", "Off", "Red-eye reduction", "External"];
        if value < modes.len { return modes[value]; }
    } else if id == 0x1020 || id == 0x1030 {
        if value == 0 { return "Off"; }
        if value == 1 { return "On"; }
    } else if id == 0x1021 {
        if value == 0 { return "Auto"; }
        if value == 1 { return "Manual"; }
    } else if id == 0x1210 {
        if value == 0 { return "Standard"; }
        if value == 0x10 { return "Chrome"; }
        if value == 0x30 { return "B & W"; }
    }
    return "";
}

fn fuji_hex(byte: u8) -> i64 {
    if byte >= '0' && byte <= '9' { return (byte - '0') as i64; }
    if byte >= 'A' && byte <= 'F' { return (byte - 'A') as i64 + 10; }
    if byte >= 'a' && byte <= 'f' { return (byte - 'a') as i64 + 10; }
    return -1;
}

fn format_fuji_serial(value: const u8[:], result: u8[>..]&) -> bool {
    var end = value.len;
    while end > 0 && value[end - 1] == ' ' { end -= 1; }
    // A common body serial ends in a hex-encoded model ID, YYMMDD and a 12-byte suffix.
    if end <= 18 { return false; }
    let date_start = end - 18;
    let date = value[date_start..date_start + 6];
    for octet in date { if octet < '0' || octet > '9' { return false; } }
    let year = (date[0] - '0' as i64) * 10 + date[1] - '0';
    let month = (date[2] - '0' as i64) * 10 + date[3] - '0';
    let day = (date[4] - '0' as i64) * 10 + date[5] - '0';
    if month < 1 || month > 12 || day < 1 || day > 31 { return false; }
    var model_start = date_start;
    while model_start > 0 && fuji_hex(value[model_start - 1]) >= 0 { model_start -= 1; }
    let model_size = date_start - model_start;
    if model_size == 0 || model_size % 2 != 0 { return false; }

    result.append(value[..model_start]);
    for index in model_size / 2 {
        let offset = model_start + index * 2;
        result.push((fuji_hex(value[offset]) * 16 + fuji_hex(value[offset + 1])) as u8);
    }
    let century = if year < 70 { 2000 } else { 1900 };
    result.append(str(" ", century + year, ":", date[2..4], ":", date[4..6], " "));
    result.append(value[date_start + 6..end]);
    return true;
}

fn read_fuji_note(note: const u8[:], out: u8[>..]&, keys: EmittedTag[>..]&,
                  options: Options, tags: u8[:][:]) {
    // Fuji offsets are little-endian and relative to the start of the note.
    if note.len < 14 { return; }
    let directory = uint32(note, 8, true);
    if directory < 12 || !within(note.len, directory, 2) { return; }
    let count = uint16(note, directory, true);
    let first = directory + 2;
    let end = first + count * 12;
    if count > MAX_FUJI_NOTE_ENTRIES || !within(note.len, first, count * 12) { return; }
    for index in count {
        let start = first + index * 12;
        let id = uint16(note, start, true);
        let kind = uint16(note, start + 2, true);
        let length = uint32(note, start + 4, true);
        for field in FUJI_NOTE_FIELDS {
            if field.id != id || field.kind != kind { continue; }
            if kind == 3 {
                if length != 1 { break; }
                let value = uint16(note, start + 8, true);
                let label = fuji_note_label(id, value);
                emit_tag(out, keys, options, tags, "FujiFilm", field.name, value, label,
                         options.numeric || label.len == 0);
            } else {
                let offset = if length <= 4 { start + 8 } else { uint32(note, start + 8, true) };
                if length == 0 || length > 512 || (length > 4 && offset < end) ||
                   !within(note.len, offset, length) { break; }
                let value = note[offset..offset + length];
                let zero = byte_index(value, 0);
                let text = value[..if zero < 0 { value.len } else { zero }];
                var formatted: u8[>..] = [];
                if id == 0x10 && !options.numeric && format_fuji_serial(text, formatted) {
                    plain_bytes(out, keys, options, tags, "FujiFilm", field.name, formatted);
                } else {
                    plain_bytes(out, keys, options, tags, "FujiFilm", field.name, text);
                }
            }
            break;
        }
    }
}
