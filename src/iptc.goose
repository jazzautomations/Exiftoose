import .reader;
import .output;

let MAX_IPTC_DATASETS = 4096;
let IPTC_TEXT = 0;
let IPTC_NUMBER = 1;
let IPTC_DATE = 2;
let IPTC_TIME = 3;
let IPTC_LIST = 4;
let IPTC_BYTE = 5;
let IPTC_ENUM = 6;
let IPTC_CYCLE = 7;

struct IptcTag {
    record: i64,
    id: i64,
    name: const u8[:],
    form: i64,
}

let IPTC_TAGS = [
    IptcTag { record: 2, id: 0, name: "ApplicationRecordVersion", form: IPTC_NUMBER },
    IptcTag { record: 2, id: 3, name: "ObjectTypeReference", form: IPTC_TEXT },
    IptcTag { record: 2, id: 5, name: "ObjectName", form: IPTC_TEXT },
    IptcTag { record: 2, id: 7, name: "EditStatus", form: IPTC_TEXT },
    IptcTag { record: 2, id: 8, name: "EditorialUpdate", form: IPTC_ENUM },
    IptcTag { record: 2, id: 10, name: "Urgency", form: IPTC_BYTE },
    IptcTag { record: 2, id: 12, name: "SubjectReference", form: IPTC_LIST },
    IptcTag { record: 2, id: 15, name: "Category", form: IPTC_TEXT },
    IptcTag { record: 2, id: 20, name: "SupplementalCategories", form: IPTC_LIST },
    IptcTag { record: 2, id: 22, name: "FixtureIdentifier", form: IPTC_TEXT },
    IptcTag { record: 2, id: 25, name: "Keywords", form: IPTC_LIST },
    IptcTag { record: 2, id: 42, name: "ActionAdvised", form: IPTC_ENUM },
    IptcTag { record: 2, id: 45, name: "ReferenceService", form: IPTC_TEXT },
    IptcTag { record: 2, id: 47, name: "ReferenceDate", form: IPTC_DATE },
    IptcTag { record: 2, id: 50, name: "ReferenceNumber", form: IPTC_TEXT },
    IptcTag { record: 2, id: 26, name: "ContentLocationCode", form: IPTC_TEXT },
    IptcTag { record: 2, id: 27, name: "ContentLocationName", form: IPTC_TEXT },
    IptcTag { record: 2, id: 30, name: "ReleaseDate", form: IPTC_DATE },
    IptcTag { record: 2, id: 35, name: "ReleaseTime", form: IPTC_TIME },
    IptcTag { record: 2, id: 37, name: "ExpirationDate", form: IPTC_DATE },
    IptcTag { record: 2, id: 38, name: "ExpirationTime", form: IPTC_TIME },
    IptcTag { record: 2, id: 40, name: "SpecialInstructions", form: IPTC_TEXT },
    IptcTag { record: 2, id: 55, name: "DateCreated", form: IPTC_DATE },
    IptcTag { record: 2, id: 60, name: "TimeCreated", form: IPTC_TIME },
    IptcTag { record: 2, id: 62, name: "DigitalCreationDate", form: IPTC_DATE },
    IptcTag { record: 2, id: 63, name: "DigitalCreationTime", form: IPTC_TIME },
    IptcTag { record: 2, id: 65, name: "OriginatingProgram", form: IPTC_TEXT },
    IptcTag { record: 2, id: 75, name: "ObjectCycle", form: IPTC_CYCLE },
    IptcTag { record: 2, id: 80, name: "By-line", form: IPTC_LIST },
    IptcTag { record: 2, id: 85, name: "By-lineTitle", form: IPTC_LIST },
    IptcTag { record: 2, id: 90, name: "City", form: IPTC_TEXT },
    IptcTag { record: 2, id: 92, name: "Sub-location", form: IPTC_TEXT },
    IptcTag { record: 2, id: 95, name: "Province-State", form: IPTC_TEXT },
    IptcTag { record: 2, id: 100, name: "Country-PrimaryLocationCode", form: IPTC_TEXT },
    IptcTag { record: 2, id: 101, name: "Country-PrimaryLocationName", form: IPTC_TEXT },
    IptcTag { record: 2, id: 103, name: "OriginalTransmissionReference", form: IPTC_TEXT },
    IptcTag { record: 2, id: 105, name: "Headline", form: IPTC_TEXT },
    IptcTag { record: 2, id: 110, name: "Credit", form: IPTC_TEXT },
    IptcTag { record: 2, id: 115, name: "Source", form: IPTC_TEXT },
    IptcTag { record: 2, id: 116, name: "CopyrightNotice", form: IPTC_TEXT },
    IptcTag { record: 2, id: 118, name: "Contact", form: IPTC_TEXT },
    IptcTag { record: 2, id: 120, name: "Caption-Abstract", form: IPTC_TEXT },
    IptcTag { record: 2, id: 122, name: "Writer-Editor", form: IPTC_LIST },
    IptcTag { record: 2, id: 135, name: "LanguageIdentifier", form: IPTC_TEXT },
];

struct IptcDataset {
    record: i64,
    id: i64,
    offset: i64,
    length: i64,
}

fn iptc_text(value: const u8[:], utf8: bool) -> u8[>..] {
    var text: u8[>..] = [];
    if utf8 { append_utf8(text, value); }
    else {
        let windows = [0x20ac, 0x81, 0x201a, 0x192, 0x201e, 0x2026, 0x2020, 0x2021,
                       0x2c6, 0x2030, 0x160, 0x2039, 0x152, 0x8d, 0x17d, 0x8f,
                       0x90, 0x2018, 0x2019, 0x201c, 0x201d, 0x2022, 0x2013, 0x2014,
                       0x2dc, 0x2122, 0x161, 0x203a, 0x153, 0x9d, 0x17e, 0x178];
        for byte in value {
            let codepoint = if byte >= 0x80 && byte <= 0x9f { windows[byte - 0x80] } else { byte };
            push_utf8(text, codepoint);
        }
    }
    return text;
}

fn iptc_date(value: const u8[:]) -> u8[>..] {
    if value.len != 8 { return str(value); }
    return str(value[..4], ":", value[4..6], ":", value[6..8]);
}

fn iptc_time(value: const u8[:]) -> u8[>..] {
    if value.len == 11 && (value[6] == '+' || value[6] == '-') {
        return str(value[..2], ":", value[2..4], ":", value[4..9], ":", value[9..11]);
    }
    if value.len == 6 { return str(value[..2], ":", value[2..4], ":", value[4..6]); }
    return str(value);
}

fn iptc_enum_label(name: const u8[:], value: const u8[:]) -> const u8[:] {
    if name == "EditorialUpdate" {
        if value == "01" { return "Additional language"; }
        if value == "02" { return "Additional story"; }
        if value == "03" { return "Additional background"; }
        if value == "04" { return "Poisoned"; }
    } else if name == "ActionAdvised" {
        if value == "01" { return "Object Kill"; }
        if value == "02" { return "Object Replace"; }
        if value == "03" { return "Object Append"; }
        if value == "04" { return "Object Reference"; }
    }
    return "";
}

fn iptc_cycle_label(value: const u8[:]) -> const u8[:] {
    if value == "a" || value == "A" { return "Morning"; }
    if value == "p" || value == "P" { return "Evening"; }
    if value == "b" || value == "B" { return "Both Morning and Evening"; }
    return "";
}

fn emit_iptc(data: const u8[:], datasets: const IptcDataset[:], utf8: bool,
             out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) {
    let group = "IPTC";
    for field in IPTC_TAGS {
        if !selected(tags, group, field.name) { continue; }
        var matches = 0;
        for dataset in datasets {
            if dataset.record == field.record && dataset.id == field.id { matches += 1; }
        }
        if matches == 0 { continue; }
        let array = field.form == IPTC_LIST && matches > 1;
        var emitted = false;
        var joined: u8[>..] = [];
        for dataset in datasets {
            if dataset.record != field.record || dataset.id != field.id { continue; }
            let value = data[dataset.offset..dataset.offset + dataset.length];
            if array {
                if !emitted {
                    if !start_tag(out, keys, options, tags, group, field.name) { break; }
                    if writes_list_array(options) { out.push('['); }
                }
                let text = iptc_text(value, utf8);
                append_list_item(out, joined, options, text, !emitted);
                emitted = true;
                continue;
            }
            if field.form == IPTC_NUMBER {
                if value.len == 2 {
                    emit_tag(out, keys, options, tags, group, field.name, uint16(value, 0, false), "", true);
                }
            } else if field.form == IPTC_BYTE {
                if value.len == 1 {
                    let number = if field.name == "Urgency" && value[0] >= '0' && value[0] <= '9'
                                 { value[0] - '0' } else { value[0] };
                    emit_tag(out, keys, options, tags, group, field.name, number, "", true);
                }
            } else if field.form == IPTC_ENUM {
                let label = iptc_enum_label(field.name, value);
                let display: u8[>..] = if options.numeric || label.len == 0 { iptc_text(value, utf8) } else { label };
                emit_tag(out, keys, options, tags, group, field.name, 0, display, false);
            } else if field.form == IPTC_CYCLE {
                let label = iptc_cycle_label(value);
                let display: u8[>..] = if options.numeric || label.len == 0 { iptc_text(value, utf8) } else { label };
                emit_tag(out, keys, options, tags, group, field.name, 0, display, false);
            } else {
                let text = if field.form == IPTC_DATE { iptc_date(value) }
                           else if field.form == IPTC_TIME { iptc_time(value) }
                           else { iptc_text(value, utf8) };
                emit_tag(out, keys, options, tags, group, field.name, 0, text, false);
            }
            break;
        }
        if emitted { finish_list(out, joined, options); }
    }
}

fn read_iptc(data: const u8[:], out: u8[>..]&, keys: EmittedTag[>..]&,
             options: Options, tags: u8[:][:]) -> bool {
    var datasets: IptcDataset[>..] = [];
    var offset = 0;
    var utf8 = false;
    while offset < data.len {
        if datasets.len >= MAX_IPTC_DATASETS || !within(data.len, offset, 5) ||
           data[offset] != 0x1c { return false; }
        let record = data[offset + 1] as i64;
        let id = data[offset + 2] as i64;
        var length = uint16(data, offset + 3, false);
        offset += 5;
        if (length & 0x8000) != 0 {
            let bytes = length & 0x7fff;
            if bytes < 1 || bytes > 4 || !within(data.len, offset, bytes) { return false; }
            length = 0;
            for c in data[offset..offset + bytes] { length = (length << 8) | c; }
            offset += bytes;
        }
        if !within(data.len, offset, length) { return false; }
        if record == 1 && id == 90 {
            let value = data[offset..offset + length];
            if value == "\x1b%G" { utf8 = true; }
            var display: u8[>..] = [];
            if !options.numeric && value == "\x1b%G" { display.append("UTF8"); }
            else { append_utf8(display, value); }
            emit_tag(out, keys, options, tags, "IPTC", "CodedCharacterSet", 0, display, false);
        }
        datasets.push(IptcDataset { record: record, id: id, offset: offset, length: length });
        offset += length;
    }
    emit_iptc(data, datasets, utf8, out, keys, options, tags);
    return true;
}

fn read_photoshop(data: const u8[:], out: u8[>..]&, keys: EmittedTag[>..]&,
                  options: Options, tags: u8[:][:]) -> bool {
    var offset = 0;
    while offset < data.len {
        if !within(data.len, offset, 7) || data[offset..offset + 4] != "8BIM" { return false; }
        let id = uint16(data, offset + 4, false);
        let name_size = 1 + (data[offset + 6] as i64);
        offset += 6 + name_size + (name_size & 1);
        if !within(data.len, offset, 4) { return false; }
        let length = uint32(data, offset, false);
        offset += 4;
        let padded = length + (length & 1);
        if !within(data.len, offset, padded) { return false; }
        if id == 0x0404 && !read_iptc(data[offset..offset + length], out, keys, options, tags) {
            return false;
        }
        offset += padded;
    }
    return true;
}
