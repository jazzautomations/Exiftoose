import .reader;
import .output;

let PENTAX_MAKERNOTE_MAX_ENTRIES = 128;
let PENTAX_MAKERNOTE_MAX_SIZE = 512 * 1024;

struct PentaxMakerNoteField {
    id: i64,
    name: const u8[:],
    kind: i64,
    label_set: i64,
}

// Keep this table intentionally small. These root IFD entries are stable across
// Pentax DSLR, compact, and Ricoh GR MakerNotes; nested model-specific records
// are left to future decoders.
let PENTAX_MAKERNOTE_FIELDS = [
    PentaxMakerNoteField { id: 0x0008, name: "Quality", kind: 3, label_set: 1 },
    PentaxMakerNoteField { id: 0x000d, name: "FocusMode", kind: 3, label_set: 2 },
    PentaxMakerNoteField { id: 0x0019, name: "WhiteBalance", kind: 3, label_set: 3 },
    PentaxMakerNoteField { id: 0x001e, name: "DigitalZoom", kind: 3, label_set: 0 },
    PentaxMakerNoteField { id: 0x001f, name: "Saturation", kind: 3, label_set: 4 },
    PentaxMakerNoteField { id: 0x0020, name: "Contrast", kind: 3, label_set: 6 },
    PentaxMakerNoteField { id: 0x0021, name: "Sharpness", kind: 3, label_set: 5 },
];

fn pentax_makernote_label(set: i64, value: i64) -> const u8[:] {
    if set == 1 {
        let labels = ["Good", "Better", "Best", "TIFF", "RAW", "Premium", "", "RAW (pixel shift enabled)", "Dynamic Pixel Shift", "Monochrome"];
        if value >= 0 && value < labels.len && labels[value].len > 0 { return labels[value]; }
        if value == 65535 { return "n/a"; }
    } else if set == 2 {
        let labels = ["Normal", "Macro", "Infinity", "Manual", "Super Macro", "Pan Focus", "Auto-area", "", "Select", "Pinpoint", "Tracking", "Continuous", "Snap"];
        if value >= 0 && value < labels.len && labels[value].len > 0 { return labels[value]; }
        if value == 16 { return "AF-S (Focus-priority)"; }
        if value == 17 { return "AF-C (Focus-priority)"; }
        if value == 18 { return "AF-A (Focus-priority)"; }
        if value == 32 { return "Contrast-detect (Focus-priority)"; }
        if value == 33 { return "Tracking Contrast-detect (Focus-priority)"; }
        if value == 272 { return "AF-S (Release-priority)"; }
        if value == 273 { return "AF-C (Release-priority)"; }
    } else if set == 3 {
        let labels = ["Auto", "Daylight", "Shade", "Fluorescent", "Tungsten", "Manual", "Daylight Fluorescent", "Day White Fluorescent", "White Fluorescent", "Flash", "Cloudy"];
        if value >= 0 && value < labels.len { return labels[value]; }
        if value == 11 { return "Warm White Fluorescent"; }
        if value == 14 { return "Multi Auto"; }
        if value == 15 { return "Color Temperature Enhancement"; }
        if value == 17 { return "Kelvin"; }
        if value == 65534 { return "Unknown"; }
        if value == 65535 { return "User-Selected"; }
    } else if set == 4 {
        if value == 0 { return "-2 (low)"; }
        if value == 1 { return "0 (normal)"; }
        if value == 2 { return "+2 (high)"; }
        if value == 3 { return "-1 (medium low)"; }
        if value == 4 { return "+1 (medium high)"; }
        if value == 5 { return "-3 (very low)"; }
        if value == 6 { return "+3 (very high)"; }
        if value == 7 { return "-4 (minimum)"; }
        if value == 8 { return "+4 (maximum)"; }
        if value == 65535 && set == 4 { return "None"; }
    } else if set == 5 {
        if value == 0 { return "-2 (soft)"; }
        if value == 1 { return "0 (normal)"; }
        if value == 2 { return "+2 (hard)"; }
        if value == 3 { return "-1 (medium soft)"; }
        if value == 4 { return "+1 (medium hard)"; }
        if value == 5 { return "-3 (very soft)"; }
        if value == 6 { return "+3 (very hard)"; }
        if value == 7 { return "-4 (minimum)"; }
        if value == 8 { return "+4 (maximum)"; }
    } else if set == 6 {
        if value == 0 { return "-2 (low)"; }
        if value == 1 { return "0 (normal)"; }
        if value == 2 { return "+2 (high)"; }
        if value == 3 { return "-1 (medium low)"; }
        if value == 4 { return "+1 (medium high)"; }
        if value == 5 { return "-3 (very low)"; }
        if value == 6 { return "+3 (very high)"; }
        if value == 7 { return "-4 (minimum)"; }
        if value == 8 { return "+4 (maximum)"; }
        if value == 65535 { return "n/a"; }
    }
    return "";
}

fn pentax_u16(value: const u8[:], little: bool) -> i64 {
    return uint16(value, 0, little);
}

fn read_pentax_makernote(reader: Reader, offset: i64, length: i64,
                         outer_little: bool, ricoh: bool,
                         out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
                         tags: u8[:][:]) {
    if length < 14 || length > PENTAX_MAKERNOTE_MAX_SIZE || !within(reader.size, offset, length) { return; }
    var note: u8[>..] = [];
    if !read_packet(reader, offset, length, note) { return; }

    var header = 0;
    var little = outer_little;
    if ricoh {
        if note.len < 8 || note[..6] != "RICOH\x00" { return; }
        if note[6..8] == "II" { little = true; }
        else if note[6..8] == "MM" { little = false; }
        else { return; }
        header = 8;
    } else if note.len >= 10 && note[..8] == "PENTAX \x00" {
        header = 10;
    } else if note.len >= 10 && note[..4] == "AOC\x00" {
        // Older Pentax/Samsung JPEG MakerNotes include a ten-byte wrapper.
        header = 10;
    } else { return; }

    if !within(note.len, header, 2) { return; }
    let declared_count = uint16(note, header, little);
    let entries_start = header + 2;
    let available = max(0, (note.len - entries_start - 4) / 12);
    let count = min(declared_count, min(PENTAX_MAKERNOTE_MAX_ENTRIES, available));
    if count == 0 || !within(note.len, entries_start, count * 12) { return; }

    for index in count {
        let entry = note[entries_start + index * 12..entries_start + (index + 1) * 12];
        let id = uint16(entry, 0, little);
        let kind = uint16(entry, 2, little);
        let items = uint32(entry, 4, little);
        for field in PENTAX_MAKERNOTE_FIELDS {
            if id != field.id || kind != field.kind || items != 1 { continue; }
            let value = pentax_u16(entry[8..10], little);
            if field.id == 0x001e {
                emit_decimal(out, keys, options, tags, "Pentax", field.name,
                             value / 100.0, 10, false);
            } else {
                let label = pentax_makernote_label(field.label_set, value);
                emit_tag(out, keys, options, tags, "Pentax", field.name, value, label,
                         options.numeric || label.len == 0);
            }
            break;
        }
    }
}
