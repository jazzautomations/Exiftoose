import .reader;
import .output;

struct CameraNoteField {
    id: i64,
    name: const u8[:],
}

let OLYMPUS_NOTE_FIELDS = [
    CameraNoteField { id: 0x0104, name: "BodyFirmwareVersion" },
    CameraNoteField { id: 0x0201, name: "Quality" },
    CameraNoteField { id: 0x0202, name: "Macro" },
    CameraNoteField { id: 0x0203, name: "BWMode" },
    CameraNoteField { id: 0x0207, name: "CameraType" },
    CameraNoteField { id: 0x0209, name: "CameraID" },
    CameraNoteField { id: 0x102e, name: "OlympusImageWidth" },
    CameraNoteField { id: 0x102f, name: "OlympusImageHeight" },
];

let PANASONIC_NOTE_FIELDS = [
    CameraNoteField { id: 1, name: "ImageQuality" },
    CameraNoteField { id: 2, name: "FirmwareVersion" },
    CameraNoteField { id: 3, name: "WhiteBalance" },
    CameraNoteField { id: 7, name: "FocusMode" },
    CameraNoteField { id: 0x1a, name: "ImageStabilization" },
    CameraNoteField { id: 0x1c, name: "MacroMode" },
    CameraNoteField { id: 0x20, name: "Audio" },
    CameraNoteField { id: 0x26, name: "PanasonicExifVersion" },
    CameraNoteField { id: 0x2b, name: "SequenceNumber" },
    CameraNoteField { id: 0x8000, name: "MakerNoteVersion" },
    CameraNoteField { id: 0x8002, name: "HighlightWarning" },
    CameraNoteField { id: 0x8003, name: "DarkFocusEnvironment" },
];

fn olympus_note_label(id: i64, value: i64, shifted_quality: bool) -> const u8[:] {
    if id == 0x201 {
        let quality = ["", "SQ (Low)", "HQ (Normal)", "SHQ (Fine)", "RAW", "Medium-Fine", "Small-Fine"];
        if shifted_quality {
            if value <= 2 { return quality[value + 1]; }
            if value == 6 { return "RAW"; }
        } else {
            if value < quality.len { return quality[value]; }
            if value == 33 { return "Uncompressed"; }
        }
    } else if id == 0x202 || id == 0x203 {
        if value == 0 { return "Off"; }
        if value == 1 { return "On"; }
        if id == 0x202 && value == 2 { return "Super Macro"; }
        if id == 0x203 && value == 6 { return "(none)"; }
    }
    return "";
}

fn olympus_camera_name(code: const u8[:]) -> const u8[:] {
    if code == "SR951" { return "C2000Z"; }
    if code == "D4040" { return "E-1"; }
    if code == "D4328" { return "u760,S760"; }
    return "";
}

fn panasonic_note_label(id: i64, value: i64) -> const u8[:] {
    if id == 1 {
        let labels = ["", "TIFF", "High", "Normal", "", "", "Very High", "RAW", "",
                      "Motion Picture", "", "Full HD Movie", "4k Movie"];
        if value < labels.len { return labels[value]; }
    } else if id == 3 {
        let labels = ["", "Auto", "Daylight", "Cloudy", "Incandescent", "Manual", "", "",
                      "Flash", "", "Black & White", "Manual 2", "Shade", "Kelvin", "Manual 3",
                      "Manual 4", "", "", "", "Auto (cool)"];
        if value < labels.len { return labels[value]; }
    } else if id == 7 {
        let labels = ["", "Auto", "Manual", "", "Auto, Focus button", "Auto, Continuous", "AF-S", "AF-C", "AF-F"];
        if value < labels.len { return labels[value]; }
    } else if id == 0x1a {
        let labels = ["", "", "On, Optical", "Off", "On, Mode 2", "On, Optical Panning",
                      "On, Body-only", "On, Body-only Panning", "", "Dual IS", "Dual IS Panning",
                      "Dual2 IS", "Dual2 IS Panning"];
        if value < labels.len { return labels[value]; }
    } else if id == 0x1c {
        if value == 1 { return "On"; }
        if value == 2 { return "Off"; }
        if value == 0x101 { return "Tele-Macro"; }
        if value == 0x201 { return "Macro Zoom"; }
    } else if id == 0x20 {
        let labels = ["", "Yes", "No", "Stereo"];
        if value < labels.len { return labels[value]; }
    } else if id == 0x8002 || id == 0x8003 {
        let labels = [if id == 0x8002 { "Disabled" } else { "" }, "No", "Yes"];
        if value < labels.len { return labels[value]; }
    }
    return "";
}

fn camera_note_text(reader: Reader, entry: const u8[:], length: i64, little: bool,
                    data_base: i64, limit: i64, value: u8[>..]&) -> bool {
    if length == 0 || length > 256 { return false; }
    if length <= 4 { value.append(entry[8..8 + length]); return true; }
    let offset = uint32(entry, 8, little);
    return offset >= 8 && within(limit, offset, length) &&
           read_at(reader, data_base + offset, length, value);
}

fn read_camera_ifd(reader: Reader, note_offset: i64, length: i64, header_size: i64,
                   little: bool, note_relative: bool, olympus: bool,
                   out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) {
    let group = if olympus { "Olympus" } else { "Panasonic" };
    let registry = if olympus { OLYMPUS_NOTE_FIELDS[..] } else { PANASONIC_NOTE_FIELDS[..] };
    let data_base = if note_relative { note_offset } else { 0 };
    let limit = if note_relative { length } else { reader.size };
    var header: u8[>..] = [];
    if !within(length, header_size, 2) || !read_at(reader, note_offset + header_size, 2, header) { return; }
    let count = uint16(header, 0, little);
    let first = header_size + 2;
    var entries: u8[>..] = [];
    if count > 1024 || !within(length, first, count * 12) ||
       !read_at(reader, note_offset + first, count * 12, entries) { return; }

    var shifted_quality = false;
    if olympus {
        for index in count {
            let entry = entries[index * 12..index * 12 + 12];
            if uint16(entry, 0, little) != 0x207 { continue; }
            var model: u8[>..] = [];
            if camera_note_text(reader, entry, uint32(entry, 4, little), little, data_base, limit, model) {
                shifted_quality = (model.len >= 2 && model[..2] == "SX" &&
                                   !(model.len >= 5 && model[..5] == "SX151")) ||
                                  (model.len >= 5 && model[..5] == "D4322");
            }
            break;
        }
    }

    for index in count {
        let entry = entries[index * 12..index * 12 + 12];
        let id = uint16(entry, 0, little);
        let kind = uint16(entry, 2, little);
        let items = uint32(entry, 4, little);
        for field in registry {
            if id != field.id { continue; }
            if (kind == 3 || kind == 4) && items == 1 {
                let value = if kind == 3 { uint16(entry, 8, little) } else { uint32(entry, 8, little) };
                let label = if olympus { olympus_note_label(id, value, shifted_quality) }
                            else { panasonic_note_label(id, value) };
                emit_tag(out, keys, options, tags, group, field.name, value, label,
                         options.numeric || label.len == 0);
            } else if kind == 2 || kind == 7 || (olympus && id == 0x209 && kind == 1) {
                var value: u8[>..] = [];
                if !camera_note_text(reader, entry, items, little, data_base, limit, value) { break; }
                var binary_version = false;
                if !olympus && id == 2 {
                    for byte in value { binary_version = binary_version || byte < '0'; }
                }
                if binary_version {
                    var version: u8[>..] = [];
                    for byte, ordinal in value {
                        if ordinal > 0 { version.push(if options.numeric { ' ' } else { '.' }); }
                        version.append(str(byte));
                    }
                    emit_tag(out, keys, options, tags, group, field.name, 0, version, false);
                } else {
                    let zero = byte_index(value, 0);
                    var end = if zero < 0 { value.len } else { zero };
                    if olympus && id == 0x207 {
                        while end > 0 && value[end - 1] == ' ' { end -= 1; }
                        if value[..end] == "NORMAL" { break; }
                        if !options.numeric {
                            let model = olympus_camera_name(value[..end]);
                            if model.len > 0 {
                                plain_bytes(out, keys, options, tags, group, field.name, model);
                            } else {
                                plain_bytes(out, keys, options, tags, group, field.name,
                                            str("Unknown (", value[..end], ")"));
                            }
                            break;
                        }
                    }
                    plain_bytes(out, keys, options, tags, group, field.name, value[..end]);
                }
            }
            break;
        }
    }
}
