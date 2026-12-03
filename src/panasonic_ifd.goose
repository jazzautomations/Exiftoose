import .reader;
import .output;

struct PanasonicRawField {
    id: i64,
    name: const u8[:],
}

let PANASONIC_RAW_FIELDS = [
    PanasonicRawField { id: 0x01, name: "PanasonicRawVersion" },
    PanasonicRawField { id: 0x02, name: "SensorWidth" },
    PanasonicRawField { id: 0x03, name: "SensorHeight" },
    PanasonicRawField { id: 0x04, name: "SensorTopBorder" },
    PanasonicRawField { id: 0x05, name: "SensorLeftBorder" },
    PanasonicRawField { id: 0x06, name: "SensorBottomBorder" },
    PanasonicRawField { id: 0x07, name: "SensorRightBorder" },
    PanasonicRawField { id: 0x08, name: "SamplesPerPixel" },
    PanasonicRawField { id: 0x09, name: "CFAPattern" },
    PanasonicRawField { id: 0x0a, name: "BitsPerSample" },
    PanasonicRawField { id: 0x0b, name: "Compression" },
    PanasonicRawField { id: 0x0e, name: "LinearityLimitRed" },
    PanasonicRawField { id: 0x0f, name: "LinearityLimitGreen" },
    PanasonicRawField { id: 0x10, name: "LinearityLimitBlue" },
    PanasonicRawField { id: 0x11, name: "RedBalance" },
    PanasonicRawField { id: 0x12, name: "BlueBalance" },
    PanasonicRawField { id: 0x17, name: "ISO" },
    PanasonicRawField { id: 0x18, name: "HighISOMultiplierRed" },
    PanasonicRawField { id: 0x19, name: "HighISOMultiplierGreen" },
    PanasonicRawField { id: 0x1a, name: "HighISOMultiplierBlue" },
    PanasonicRawField { id: 0x1c, name: "BlackLevelRed" },
    PanasonicRawField { id: 0x1d, name: "BlackLevelGreen" },
    PanasonicRawField { id: 0x1e, name: "BlackLevelBlue" },
    PanasonicRawField { id: 0x24, name: "WBRedLevel" },
    PanasonicRawField { id: 0x25, name: "WBGreenLevel" },
    PanasonicRawField { id: 0x26, name: "WBBlueLevel" },
    PanasonicRawField { id: 0x2d, name: "RawFormat" },
    PanasonicRawField { id: 0x111, name: "StripOffsets" },
    PanasonicRawField { id: 0x116, name: "RowsPerStrip" },
    PanasonicRawField { id: 0x117, name: "StripByteCounts" },
    PanasonicRawField { id: 0x118, name: "RawDataOffset" },
];

fn panasonic_raw_label(id: i64, value: i64) -> const u8[:] {
    if id == 0x09 {
        let cfa = ["n/a", "[Red,Green][Green,Blue]", "[Green,Red][Blue,Green]",
                   "[Green,Blue][Red,Green]", "[Blue,Green][Green,Red]"];
        if value < cfa.len { return cfa[value]; }
    }
    if id == 0x0b {
        if value == 34316 { return "Panasonic RAW 1"; }
        if value == 34826 { return "Panasonic RAW 2"; }
        if value == 34828 { return "Panasonic RAW 3"; }
        if value == 34830 { return "Panasonic RAW 4"; }
    }
    return "";
}

fn emit_panasonic_raw(entry: const u8[:], id: i64, kind: i64, count: i64, little: bool,
                      bounds: i64[:], out: u8[>..]&, keys: EmittedTag[>..]&,
                      options: Options, tags: u8[:][:]) {
    for field in PANASONIC_RAW_FIELDS {
        if field.id != id { continue; }
        if id == 1 && kind == 7 && count == 4 {
            plain_bytes(out, keys, options, tags, "IFD0", field.name, entry[8..12]);
        } else if count == 1 && (kind == 3 || kind == 4) {
            let value = if kind == 3 { uint16(entry, 8, little) } else { uint32(entry, 8, little) };
            if id >= 4 && id <= 7 { bounds[id - 4] = value; }
            if id == 0x11 || id == 0x12 || (id >= 0x18 && id <= 0x1a) {
                emit_decimal(out, keys, options, tags, "IFD0", field.name, value / 256.0, 8, false);
            } else {
                let label = panasonic_raw_label(id, value);
                emit_tag(out, keys, options, tags, "IFD0", field.name, value, label,
                         options.numeric || label.len == 0);
            }
        }
        return;
    }
}

fn emit_panasonic_dimensions(bounds: const i64[:], out: u8[>..]&, keys: EmittedTag[>..]&,
                             options: Options, tags: u8[:][:]) {
    if bounds[0] >= 0 && bounds[2] >= bounds[0] {
        emit_tag(out, keys, options, tags, "Composite", "ImageHeight", bounds[2] - bounds[0], "", true);
    }
    if bounds[1] >= 0 && bounds[3] >= bounds[1] {
        emit_tag(out, keys, options, tags, "Composite", "ImageWidth", bounds[3] - bounds[1], "", true);
    }
}
