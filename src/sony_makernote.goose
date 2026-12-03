import .reader;
import .output;

let MAX_SONY_MAKERNOTE_ENTRIES = 128;

fn sony_signed32(value: i64) -> i64 {
    return if (value & 0x80000000) != 0 { value - 0x100000000 } else { value };
}

fn sony_quality_label(value: i64) -> const u8[:] {
    let labels = ["RAW", "Super Fine", "Fine", "Standard", "Economy", "Extra Fine",
                  "RAW + JPEG/HEIF", "Compressed RAW", "Compressed RAW + JPEG", "Light"];
    if value >= 0 && value < labels.len { return labels[value]; }
    if value == 0xffffffff { return "n/a"; }
    return "";
}

fn read_sony_makernote(reader: Reader, offset: i64, length: i64, little: bool,
                       out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
                       tags: u8[:][:]) {
    if length < 14 || length > 512 * 1024 || !within(reader.size, offset, length) { return; }
    var head: u8[>..] = [];
    if !read_at(reader, offset, 14, head) || head[..9] != "SONY DSC " ||
       head[9..12] != "\0\0\0" { return; }
    let declared_count = uint16(head, 12, little);
    let entries_start = 14;
    let available = max(0, (length - entries_start - 4) / 12);
    let count = min(declared_count, min(MAX_SONY_MAKERNOTE_ENTRIES, available));
    if count == 0 || !within(length, entries_start, count * 12) { return; }
    var entries: u8[>..] = [];
    if !read_at(reader, offset + entries_start, count * 12, entries) { return; }
    for index in count {
        let entry = entries[index * 12..index * 12 + 12];
        let id = uint16(entry, 0, little);
        let kind = uint16(entry, 2, little);
        let items = uint32(entry, 4, little);
        if id == 0x0102 && kind == 4 && items == 1 {
            let value = uint32(entry, 8, little);
            let label = sony_quality_label(value);
            emit_tag(out, keys, options, tags, "Sony", "Quality", value, label,
                     options.numeric || label.len == 0);
        } else if id == 0x0112 && kind == 9 && items == 1 {
            let value = sony_signed32(uint32(entry, 8, little));
            emit_tag(out, keys, options, tags, "Sony", "WhiteBalanceFineTune", value, "", true);
        }
    }
}
