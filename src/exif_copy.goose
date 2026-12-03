import .reader;
import .output;
import .tiff;
import .jpeg_blocks;
import .raw_tiff;
import .exif_write;

struct ExifCopySelector {
    source: i64,
    destination: i64,
    source_numeric: bool,
    destination_numeric: bool,
}

struct ExifCopyValue {
    id: i64,
    start: i64,
    end: i64,
    orientation: i64,
}

fn trim_exif_selector(name: const u8[:]) -> const u8[:] {
    var start = 0;
    var end = name.len;
    while start < end && (name[start] == ' ' || name[start] == '\t') { start += 1; }
    while start < end && (name[end - 1] == ' ' || name[end - 1] == '\t') { end -= 1; }
    return name[start..end];
}

fn exif_copy_tag(selector: const u8[:]) -> i64 {
    var tag = selector;
    let group_end = byte_index(tag, ':');
    if group_end >= 0 {
        let group = tag[..group_end];
        if !same_tag(group, "EXIF") && !same_tag(group, "IFD0") && !same_tag(group, "All") { return -1; }
        tag = tag[group_end + 1..];
    }
    if tag.len > 0 && tag[tag.len - 1] == '#' { tag = tag[..tag.len - 1]; }
    if same_tag(tag, "Orientation") { return 0x0112; }
    return ascii_field_id(tag);
}

fn parse_exif_copy_selector(arg: const u8[:]) -> ExifCopySelector {
    let invalid = ExifCopySelector { source: -1, destination: -1,
                                     source_numeric: false, destination_numeric: false };
    if arg.len < 2 || arg[0] != '-' { return invalid; }
    let spec = arg[1..];
    let left = byte_index(spec, '<');
    let right = byte_index(spec, '>');
    if left >= 0 && right >= 0 { return invalid; }
    let from = if left >= 0 { trim_exif_selector(spec[left + 1..]) }
               else if right >= 0 { trim_exif_selector(spec[..right]) } else { spec };
    let into = if left >= 0 { trim_exif_selector(spec[..left]) }
               else if right >= 0 { trim_exif_selector(spec[right + 1..]) } else { spec };
    let source = exif_copy_tag(from);
    let destination = exif_copy_tag(into);
    if source < 0 || destination < 0 { return invalid; }
    return ExifCopySelector { source: source, destination: destination,
                              source_numeric: from[from.len - 1] == '#',
                              destination_numeric: into[into.len - 1] == '#' };
}

fn exif_copy_orientation(text: const u8[:], numeric: bool) -> i64 {
    if numeric {
        if text.len == 0 || text.len > 5 { return -1; }
        var number = 0;
        for c in text {
            if c < '0' || c > '9' { return -1; }
            number = number * 10 + c - '0';
        }
        return if number <= 65535 { number } else { -1 };
    }
    for label, index in ORIENTATIONS {
        if same_tag(text, label) { return index + 1; }
    }
    return -1;
}

// Collect the copied values before opening any destination for modification.
fn collect_exif_copy(reader: Reader, path: const u8[:], selectors: const ExifCopySelector[:],
                     numeric: bool, data: u8[>..]&, values: ExifCopyValue[>..]&) -> const u8[:] {
    var head: u8[>..] = [];
    if !read_at(reader, 0, min(reader.size, 40), head) { return ""; }
    let format = probe(head);
    var packet = reader;
    if format == "JPEG" {
        var blocks: JpegBlock[>..] = [];
        var layout = JpegLayout { insertion: 0, scan_start: 0 };
        if !find_jpeg_blocks(reader, JPEG_EXIF_BLOCK, blocks, layout) || blocks.len > 1 {
            return "Warning: JPEG format error - ";
        }
        if blocks.len == 0 { return ""; }
        let start = blocks[0].start + 10;
        packet.start += start;
        packet.size = blocks[0].end - start;
    } else if format != "TIFF" || tiff_file_type(reader, head, path) != "TIFF" { return ""; }

    var little = false;
    if !tiff_byte_order(packet, little) {
        return if format == "JPEG" { "Warning: Malformed APP1 EXIF segment - " }
               else { "Warning: Bad IFD0 directory - " };
    }
    var header: u8[>..] = [];
    var count: u8[>..] = [];
    if !read_at(packet, 0, 8, header) { return "Warning: Bad IFD0 directory - "; }
    let root = uint32(header, 4, little);
    if !read_at(packet, root, 2, count) || !within(packet.size, root, 6 + 12 * uint16(count, 0, little)) {
        return "Warning: Bad IFD0 directory - ";
    }
    for selector in selectors {
        let kind = if selector.source == 0x0112 { 3 } else { 2 };
        var field = empty_ifd0_field();
        if !find_ifd0_field(packet, selector.source, kind, little, false, false, field) || !field.found {
            continue;
        }
        var raw: u8[>..] = [];
        let start = data.len;
        var orientation = 0;
        let source_numeric = numeric || selector.source_numeric;
        let destination_numeric = numeric || selector.destination_numeric;
        if kind == 3 {
            if !read_at(packet, field.offset, 2, raw) { continue; }
            orientation = uint16(raw, 0, little);
            if selector.destination != 0x0112 {
                if source_numeric { data.append(str(orientation)); }
                else if orientation >= 1 && orientation <= ORIENTATIONS.len {
                    data.append(ORIENTATIONS[orientation - 1]);
                } else { data.append(str("Unknown (", orientation, ")")); }
                orientation = 0;
            } else if source_numeric != destination_numeric {
                diagnostic(if destination_numeric { "Warning: Not an integer for IFD0:Orientation - " }
                           else { "Warning: Can't convert IFD0:Orientation (not in PrintConv) - " }, path);
                continue;
            }
        } else {
            if !read_at(packet, field.offset, field.count, raw) { continue; }
            let tag = tag_definition(selector.source, false);
            let decoded = tiff_text_value(tag.name, raw);
            if decoded.len >= MAX_WRITE_TEXT { continue; }
            if selector.destination == 0x0112 {
                orientation = exif_copy_orientation(decoded, destination_numeric);
                if orientation < 0 {
                    diagnostic(if destination_numeric { "Warning: Not an integer for IFD0:Orientation - " }
                               else { "Warning: Can't convert IFD0:Orientation (not in PrintConv) - " }, path);
                    continue;
                }
            } else { data.append(decoded); }
        }
        values.push(ExifCopyValue { id: selector.destination, start: start, end: data.len,
                                   orientation: orientation });
    }
    return "";
}
