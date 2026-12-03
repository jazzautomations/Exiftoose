import .reader;
import .jpeg;
import .jpeg_blocks;
import .jpeg_strip;
import .raw_tiff;
import .output;
import .file_edit;


let MAX_WRITE_DIRS = 64;
let MAX_WRITE_ENTRIES = 4096;
let MAX_WRITE_TEXT = 4096;

struct WriteDirectory {
    offset: i64,
}

struct WriteRange {
    start: i64,
    end: i64,
}

struct Ifd0Field {
    entry: i64,
    offset: i64,
    count: i64,
    slot: i64,
    found: bool,
}

struct ExifEdit {
    id: i64,
    text: const u8[:],
    orientation: i64,
    requires_exif: bool,
}

fn removes_exif_field(edit: ExifEdit) -> bool {
    return if edit.id == 0x0112 { edit.orientation == 0 } else { edit.text.len == 0 };
}

fn exif_edit_kind(edit: ExifEdit) -> i64 {
    return if edit.id == 0x0112 { 3 } else { 2 };
}

fn empty_ifd0_field() -> Ifd0Field {
    return Ifd0Field { entry: -1, offset: -1, count: 0, slot: 0, found: false };
}

fn ascii_field_id(name: const u8[:]) -> i64 {
    if same_tag(name, "ImageDescription") { return 0x010e; }
    if same_tag(name, "Make") { return 0x010f; }
    if same_tag(name, "Model") { return 0x0110; }
    if same_tag(name, "Software") { return 0x0131; }
    if same_tag(name, "ModifyDate") { return 0x0132; }
    if same_tag(name, "Artist") { return 0x013b; }
    if same_tag(name, "Copyright") { return 0x8298; }
    return -1;
}

fn write_type_width(kind: i64) -> i64 {
    if kind == 1 || kind == 2 || kind == 6 || kind == 7 { return 1; }
    if kind == 3 || kind == 8 { return 2; }
    if kind == 4 || kind == 9 || kind == 11 || kind == 13 { return 4; }
    if kind == 5 || kind == 10 || kind == 12 { return 8; }
    return 0;
}

fn ranges_overlap(a: i64, alen: i64, b: i64, blen: i64) -> bool {
    return alen > 0 && blen > 0 && a < b + blen && b < a + alen;
}

fn read_tiff_integer_array(reader: Reader, entry: const u8[:], little: bool,
                           out: i64[>..]&) -> bool {
    let kind = uint16(entry, 2, little);
    let count = uint32(entry, 4, little);
    if (kind != 3 && kind != 4) || count == 0 || count > MAX_WRITE_ENTRIES { return false; }
    let width = if kind == 3 { 2 } else { 4 };
    if count > reader.size / width { return false; }
    let bytes = count * width;
    var raw: u8[>..] = [];
    if bytes <= 4 { raw.append(entry[8..8 + bytes]); }
    else {
        let offset = uint32(entry, 8, little);
        if offset < 8 || !read_at(reader, offset, bytes, raw) { return false; }
    }
    for index in count {
        out.push(if kind == 3 { uint16(raw, index * width, little) }
                 else { uint32(raw, index * width, little) });
    }
    return true;
}

fn tiff_byte_order(reader: Reader, little: bool&) -> bool {
    var header: u8[>..] = [];
    if !read_at(reader, 0, 8, header) { return false; }
    little = header[..2] == "II";
    return (little || header[..2] == "MM") && uint16(header, 2, little) == 42 && uint32(header, 4, little) >= 8;
}

fn find_ifd0_field(reader: Reader, wanted: i64, expected_kind: i64, little: bool,
                   remove: bool, allow_insert: bool, field: Ifd0Field&) -> bool {
    var header: u8[>..] = [];
    if !read_at(reader, 0, 8, header) { return false; }
    var pending: WriteDirectory[>..] = [];
    var seen: i64[>..] = [];
    var tables: WriteRange[>..] = [];
    var values: WriteRange[>..] = [];
    var media: WriteRange[>..] = [];
    let root = uint32(header, 4, little);
    pending.push(WriteDirectory { offset: root });
    var root_length = 0;
    var cursor = 0;
    var remaining = MAX_WRITE_ENTRIES;
    while cursor < pending.len {
        if cursor >= MAX_WRITE_DIRS { return false; }
        let directory = pending[cursor].offset;
        for prior in seen { if prior == directory { return false; } }
        seen.push(directory);
        cursor += 1;
        if directory < 8 { return false; }
        var count_bytes: u8[>..] = [];
        if !read_at(reader, directory, 2, count_bytes) { return false; }
        let count = uint16(count_bytes, 0, little);
        if count > remaining { return false; }
        remaining -= count;
        let table_length = 2 + count * 12 + 4;
        if !within(reader.size, directory, table_length) { return false; }
        if directory == root { root_length = table_length; }
        for previous in tables {
            if ranges_overlap(directory, table_length, previous.start, previous.end - previous.start) {
                return false;
            }
        }
        tables.push(WriteRange { start: directory, end: directory + table_length });
        var table: u8[>..] = [];
        if !read_at(reader, directory + 2, count * 12 + 4, table) { return false; }
        var strip_offsets: i64[>..] = [];
        var strip_lengths: i64[>..] = [];
        var tile_offsets: i64[>..] = [];
        var tile_lengths: i64[>..] = [];
        var jpeg_offset: i64[>..] = [];
        var jpeg_length: i64[>..] = [];
        for i in count {
            let entry = table[i * 12..i * 12 + 12];
            let id = uint16(entry, 0, little);
            let kind = uint16(entry, 2, little);
            let length = uint32(entry, 4, little);
            let value = uint32(entry, 8, little);
            if id == 273 {
                if strip_offsets.len > 0 || !read_tiff_integer_array(reader, entry, little, strip_offsets) { return false; }
            }
            if id == 279 {
                if strip_lengths.len > 0 || !read_tiff_integer_array(reader, entry, little, strip_lengths) { return false; }
            }
            if id == 324 {
                if tile_offsets.len > 0 || !read_tiff_integer_array(reader, entry, little, tile_offsets) { return false; }
            }
            if id == 325 {
                if tile_lengths.len > 0 || !read_tiff_integer_array(reader, entry, little, tile_lengths) { return false; }
            }
            if id == 513 {
                if jpeg_offset.len > 0 || !read_tiff_integer_array(reader, entry, little, jpeg_offset) { return false; }
            }
            if id == 514 {
                if jpeg_length.len > 0 || !read_tiff_integer_array(reader, entry, little, jpeg_length) { return false; }
            }
            if directory == root && id == wanted {
                if field.found || kind != expected_kind || length == 0 || length > MAX_WRITE_TEXT ||
                   (kind == 3 && length != 1) { return false; }
                let row = directory + 2 + i * 12;
                let external = kind == 2 && length > 4;
                let slot = if external { value } else { row + 8 };
                if external && value < 8 { return false; }
                let capacity = if external { length } else { 4 };
                if !within(reader.size, slot, capacity) { return false; }
                field = Ifd0Field { entry: row, offset: slot, count: length,
                                    slot: capacity, found: true };
            }
            if (id == 0x8769 || id == 0x8825 || id == 0xa005) && (kind == 4 || kind == 13) && length == 1 {
                if value < 8 || pending.len >= MAX_WRITE_DIRS { return false; }
                pending.push(WriteDirectory { offset: value });
            }
            if id == 0x014a && (kind == 4 || kind == 13) && length > 0 {
                if length > MAX_WRITE_DIRS - pending.len { return false; }
                var offsets: u8[>..] = [];
                if length == 1 { offsets.append(entry[8..12]); }
                else {
                    if value < 8 || !within(reader.size, value, length * 4) ||
                       !read_at(reader, value, length * 4, offsets) { return false; }
                }
                for child in length {
                    let offset = uint32(offsets, child * 4, little);
                    if offset < 8 || pending.len >= MAX_WRITE_DIRS { return false; }
                    pending.push(WriteDirectory { offset: offset });
                }
            }
            let width = write_type_width(kind);
            if width == 0 { return false; }
            if length > reader.size / width { return false; }
            let bytes = length * width;
            if bytes > 4 {
                if value < 8 || !within(reader.size, value, bytes) { return false; }
                values.push(WriteRange { start: value, end: value + bytes });
            }
        }
        if (strip_offsets.len > 0) != (strip_lengths.len > 0) ||
           strip_offsets.len != strip_lengths.len ||
           (tile_offsets.len > 0) != (tile_lengths.len > 0) ||
           tile_offsets.len != tile_lengths.len ||
           (jpeg_offset.len > 0) != (jpeg_length.len > 0) ||
           jpeg_offset.len != jpeg_length.len { return false; }
        for index in strip_offsets.len {
            let offset = strip_offsets[index];
            let bytes = strip_lengths[index];
            if offset < 0 || bytes < 0 || !within(reader.size, offset, bytes) { return false; }
            if bytes > 0 { media.push(WriteRange { start: offset, end: offset + bytes }); }
        }
        for index in tile_offsets.len {
            let offset = tile_offsets[index];
            let bytes = tile_lengths[index];
            if offset < 0 || bytes < 0 || !within(reader.size, offset, bytes) { return false; }
            if bytes > 0 { media.push(WriteRange { start: offset, end: offset + bytes }); }
        }
        for index in jpeg_offset.len {
            let offset = jpeg_offset[index];
            let bytes = jpeg_length[index];
            if offset < 0 || bytes < 0 || !within(reader.size, offset, bytes) { return false; }
            if bytes > 0 { media.push(WriteRange { start: offset, end: offset + bytes }); }
        }
        let next = uint32(table, count * 12, little);
        if next != 0 {
            if next < 8 || pending.len >= MAX_WRITE_DIRS { return false; }
            pending.push(WriteDirectory { offset: next });
        }
    }
    if (remove && field.found) || (!remove && !field.found && allow_insert) {
        // A relocated IFD must leave no stale inline values in the old table.
        for value in values {
            if ranges_overlap(root, root_length, value.start, value.end - value.start) { return false; }
        }
        for payload in media {
            if ranges_overlap(root, root_length, payload.start, payload.end - payload.start) ||
               ranges_overlap(4, 4, payload.start, payload.end - payload.start) { return false; }
        }
    }
    if !field.found { return true; }
    for value in values {
        if ranges_overlap(field.entry, 12, value.start, value.end - value.start) { return false; }
    }
    if field.count > 4 {
        for table in tables {
            if ranges_overlap(field.offset, field.count, table.start, table.end - table.start) { return false; }
        }
        var identical = 0;
        for value in values {
            if ranges_overlap(field.offset, field.count, value.start, value.end - value.start) {
                if value.start != field.offset || value.end != field.offset + field.count { return false; }
                identical += 1;
            }
        }
        if identical != 1 { return false; }
    }
    for payload in media {
        if ranges_overlap(field.entry, 12, payload.start, payload.end - payload.start) ||
           ranges_overlap(field.offset, field.slot, payload.start, payload.end - payload.start) {
            return false;
        }
    }
    return true;
}

fn put_tiff_int(bytes: u8[>..]&, offset: i64, width: i64, value: i64, little: bool) {
    for index in width {
        let shift = 8 * (if little { index } else { width - 1 - index });
        bytes[offset + index] = ((value >> shift) & 255) as u8;
    }
}

fn append_tiff_row(tiff: u8[>..]&, id: i64, kind: i64, count: i64, little: bool) -> i64 {
    let row = tiff.len;
    tiff.append([0; 12]);
    put_tiff_int(tiff, row, 2, id, little);
    put_tiff_int(tiff, row + 2, 2, kind, little);
    put_tiff_int(tiff, row + 4, 4, count, little);
    return row;
}

struct ExifDensity {
    x: i64,
    y: i64,
    unit: i64,
}

fn jpeg_density(reader: Reader, blocks: const JpegBlock[:]) -> ExifDensity {
    for segment in blocks {
        if segment.kind != JPEG_JFIF_BLOCK { continue; }
        var jfif: u8[>..] = [];
        if segment.end - segment.start < 18 || !read_at(reader, segment.start + 4, 14, jfif) ||
           jfif[..5] != "JFIF\x00" || jfif[7] > 2 { continue; }
        return ExifDensity { x: uint16(jfif, 8, false), y: uint16(jfif, 10, false),
                             unit: (jfif[7] as i64) + 1 };
    }
    return ExifDensity { x: 72, y: 72, unit: 2 };
}

fn seed_exif_packet(density: ExifDensity, tiff: u8[>..]&) {
    tiff.append("MM\x00\x2a\x00\x00\x00\x08\x00\x04");
    let x = append_tiff_row(tiff, 0x011a, 5, 1, false);
    let y = append_tiff_row(tiff, 0x011b, 5, 1, false);
    let units = append_tiff_row(tiff, 0x0128, 3, 1, false);
    let positioning = append_tiff_row(tiff, 0x0213, 3, 1, false);
    tiff.append([0; 20]); // Next IFD pointer and two unsigned rationals.
    let data = tiff.len - 16;
    put_tiff_int(tiff, x + 8, 4, data, false);
    put_tiff_int(tiff, y + 8, 4, data + 8, false);
    put_tiff_int(tiff, units + 8, 2, density.unit, false);
    put_tiff_int(tiff, positioning + 8, 2, 1, false);
    put_tiff_int(tiff, data, 4, density.x, false);
    put_tiff_int(tiff, data + 4, 4, 1, false);
    put_tiff_int(tiff, data + 8, 4, density.y, false);
    put_tiff_int(tiff, data + 12, 4, 1, false);
}

fn exif_ifd0_is_default(tiff: const u8[:], density: ExifDensity, little: bool) -> bool {
    let root = uint32(tiff, 4, little);
    let count = uint16(tiff, root, little);
    if count > 4 || uint32(tiff, root + 2 + count * 12, little) != 0 { return false; }
    var seen = 0;
    for index in count {
        let row = root + 2 + index * 12;
        let tag = uint16(tiff, row, little);
        let kind = uint16(tiff, row + 2, little);
        if uint32(tiff, row + 4, little) != 1 { return false; }
        let key = if tag == 0x011a { 1 } else if tag == 0x011b { 2 }
                  else if tag == 0x0128 { 4 } else if tag == 0x0213 { 8 } else { 0 };
        if key == 0 || (seen & key) != 0 { return false; }
        seen |= key;
        if key <= 2 {
            if kind != 5 { return false; }
            let offset = uint32(tiff, row + 8, little);
            let nominal = if key == 1 { density.x } else { density.y };
            let denominator = uint32(tiff, offset + 4, little);
            if denominator == 0 || uint32(tiff, offset, little) != nominal * denominator {
                return false;
            }
        } else {
            let expected = if key == 4 { density.unit } else { 1 };
            if kind != 3 || uint16(tiff, row + 8, little) != expected { return false; }
        }
    }
    return true;
}

fn align_tiff(tiff: u8[>..]&) {
    if tiff.len % 2 != 0 { tiff.push(0); }
}

fn append_ifd0(directory: const u8[:], root: i64, edits: const ExifEdit[:],
                fields: Ifd0Field[>..]&, little: bool, allow_implicit: bool, out: u8[>..]&) -> bool {
    let count = uint16(directory, 0, little);
    var additions: i64[>..] = [];
    var removals = 0;
    for edit, i in edits {
        let remove = removes_exif_field(edit);
        if remove && fields[i].found { removals += 1; }
        if !remove && !fields[i].found && (allow_implicit || !edit.requires_exif) { additions.push(i); }
    }
    let new_count = count + additions.len - removals;
    if new_count > MAX_WRITE_ENTRIES { return false; }

    let new_root = out.len;
    out.append([0; 2]);
    put_tiff_int(out, new_root, 2, new_count, little);
    var next_addition = 0;
    for index in count + 1 {
        let offset = 2 + index * 12;
        let id = if index == count { 65536 } else { uint16(directory, offset, little) };
        while next_addition < additions.len && edits[additions[next_addition]].id < id {
            let i = additions[next_addition];
            let edit = edits[i];
            let kind = exif_edit_kind(edit);
            let length = if kind == 3 { 1 } else { edit.text.len + 1 };
            let row = append_tiff_row(out, edit.id, kind, length, little);
            fields[i].entry = row;
            next_addition += 1;
        }
        if index == count { break; }
        var removed = false;
        for edit, i in edits {
            if fields[i].found && fields[i].entry == root + offset && removes_exif_field(edit) {
                removed = true;
                break;
            }
        }
        if removed { continue; }
        out.append(directory[offset..offset + 12]);
    }
    let next_at = 2 + count * 12;
    out.append(directory[next_at..next_at + 4]);
    return true;
}

fn replace_tiff_ascii(tiff: u8[>..]&, row: i64, field: Ifd0Field,
                      value: const u8[:], little: bool, base: i64) {
    let length = value.len + 1;
    let reuse = field.found && field.count > 4 && length > 4 && length <= field.slot;
    if field.found {
        for index in field.slot { tiff[field.offset + index] = 0; }
    }
    for index in 4 { tiff[row + 8 + index] = 0; }
    put_tiff_int(tiff, row + 4, 4, length, little);
    if length <= 4 {
        for byte, index in value { tiff[row + 8 + index] = byte; }
    } else if reuse {
        put_tiff_int(tiff, row + 8, 4, field.offset, little);
        for byte, index in value { tiff[field.offset + index] = byte; }
    } else {
        if (base + tiff.len) % 2 != 0 { tiff.push(0); }
        put_tiff_int(tiff, row + 8, 4, base + tiff.len, little);
        tiff.append(value);
        tiff.push(0);
    }
}

fn valid_exif_text(edits: const ExifEdit[:]) -> bool {
    for edit in edits {
        if edit.text.len >= MAX_WRITE_TEXT { return false; }
        var pos = 0;
        while pos < edit.text.len {
            let width = utf8_length(edit.text[pos..]);
            if width == 0 || edit.text[pos] == 0 { return false; }
            pos += width;
        }
    }
    return true;
}

// Returns 2 for no matching edits, 0 for a new packet, or -1 for an unsafe input.
fn prepare_exif_packet(packet: Reader, existing: bool, density: ExifDensity,
                       edits: const ExifEdit[:], tiff: u8[>..]&) -> i32 {
    if !valid_exif_text(edits) { return -1; }
    var little = false;
    if existing {
        if !tiff_byte_order(packet, little) || !read_packet(packet, 0, packet.size, tiff) {
            return -1;
        }
    } else {
        seed_exif_packet(density, tiff);
    }

    var allow_implicit = existing;
    for edit in edits {
        allow_implicit = allow_implicit || (!edit.requires_exif && !removes_exif_field(edit));
    }
    var fields: Ifd0Field[>..] = [];
    var changed = false;
    var relayout = false;
    var only_deletes = true;
    for edit in edits {
        var field = empty_ifd0_field();
        let remove = removes_exif_field(edit);
        let allow_insert = allow_implicit || !edit.requires_exif;
        if existing && !find_ifd0_field(packet, edit.id, exif_edit_kind(edit), little,
                                        remove, allow_insert, field) {
            return -1;
        }
        fields.push(field);
        let insert = !remove && !field.found && allow_insert;
        changed = changed || insert || field.found;
        relayout = relayout || insert || (field.found && remove);
        only_deletes = only_deletes && remove;
    }
    if !changed { return 2; }

    for edit, i in edits {
        let field = fields[i];
        if !field.found { continue; }
        if removes_exif_field(edit) {
            for index in field.slot { tiff[field.offset + index] = 0; }
        } else if edit.id == 0x0112 {
            put_tiff_int(tiff, field.entry + 8, 2, edit.orientation, little);
        } else {
            replace_tiff_ascii(tiff, field.entry, field, edit.text, little, 0);
        }
    }
    if relayout {
        let root = uint32(tiff, 4, little);
        let end = root + 6 + 12 * uint16(tiff, root, little);
        var directory: u8[>..] = [];
        directory.append(tiff[root..end]);
        align_tiff(tiff);
        let new_root = tiff.len;
        if !append_ifd0(directory[..], root, edits, fields, little, allow_implicit, tiff) { return -1; }
        for offset in end - root { tiff[root + offset] = 0; }
        put_tiff_int(tiff, 4, 4, new_root, little);
        for edit, i in edits {
            let field = fields[i];
            if field.found || field.entry < 0 { continue; }
            if edit.id == 0x0112 {
                put_tiff_int(tiff, field.entry + 8, 2, edit.orientation, little);
            } else {
                replace_tiff_ascii(tiff, field.entry, field, edit.text, little, 0);
            }
        }
    }
    if only_deletes && exif_ifd0_is_default(tiff[..], density, little) { tiff = []; }
    return if tiff.len <= MAX_METADATA_PACKET { 0 } else { -1 };
}

fn write_jpeg_ifd0(path: const u8[:], reader: Reader, edits: const ExifEdit[:],
                   overwrite: bool, keep_time: bool) -> i32 {
    var blocks: JpegBlock[>..] = [];
    var layout = JpegLayout { insertion: 0, scan_start: 0 };
    if !find_jpeg_blocks(reader, JPEG_EXIF_BLOCK | JPEG_JFIF_BLOCK, blocks, layout) ||
       jpeg_image_end(reader, layout.scan_start) < 0 { return -1; }
    var start = layout.insertion;
    var end = start;
    for segment in blocks {
        if segment.kind != JPEG_EXIF_BLOCK { continue; }
        if end != start { return -1; }
        start = segment.start;
        end = segment.end;
    }

    var before: u8[>..] = [];
    var tiff: u8[>..] = [];
    let existing = start != end;
    if existing && !read_jpeg_edit_bytes(reader, start, end - start, before) { return -1; }
    let packet = Reader { fd: reader.fd, start: reader.start + start + 10, size: end - start - 10 };
    let status = prepare_exif_packet(packet, existing, jpeg_density(reader, blocks[..]), edits, tiff);
    if status != 0 { return status; }
    var after: u8[>..] = [];
    if tiff.len > 0 && !emit_jpeg_segment(after, 0xe1, "Exif\x00\x00", tiff[..]) { return -1; }
    return exiftoose_splice(path, reader.fd, start, before, after, overwrite, keep_time);
}

fn add_tiff_patch(patches: FilePatch[>..]&, before: u8[>..]&, after: u8[>..]&,
                  offset: i64, expected: const u8[:], replacement: const u8[:]) {
    let patch = FilePatch { offset: offset, start: before.len, length: expected.len };
    before.append(expected);
    after.append(replacement);
    var index = patches.len;
    patches.push(patch);
    while index > 0 && patches[index - 1].offset > offset {
        patches[index] = patches[index - 1];
        index -= 1;
    }
    patches[index] = patch;
}

fn update_tiff_row(reader: Reader, directory: u8[>..]&, root: i64, suffix: u8[>..]&,
                   edit: ExifEdit, field: Ifd0Field, little: bool,
                   patches: FilePatch[>..]&, before: u8[>..]&, after: u8[>..]&) -> bool {
    let row = field.entry - root;
    let remove = removes_exif_field(edit);
    if edit.id == 0x0112 {
        if !remove { put_tiff_int(directory, row + 8, 2, edit.orientation, little); }
        return true;
    }

    let length = edit.text.len + 1;
    let reuse = !remove && length <= field.count;
    if field.count > 4 {
        var expected: u8[>..] = [];
        if !read_at(reader, field.offset, field.slot, expected) { return false; }
        var replacement: u8[>..] = [];
        if reuse { replacement.append(edit.text); }
        while replacement.len < field.slot { replacement.push(0); }
        if expected != replacement {
            add_tiff_patch(patches, before, after, field.offset, expected[..], replacement[..]);
        }
        if reuse || remove { return true; }
    } else if reuse {
        for index in 4 { directory[row + 8 + index] = 0; }
        for byte, index in edit.text { directory[row + 8 + index] = byte; }
        return true;
    } else if remove { return true; }

    put_tiff_int(directory, row + 4, 4, length, little);
    if length <= 4 {
        for index in 4 { directory[row + 8 + index] = 0; }
        for byte, index in edit.text { directory[row + 8 + index] = byte; }
    } else {
        if (reader.size + suffix.len) % 2 != 0 { suffix.push(0); }
        put_tiff_int(directory, row + 8, 4, reader.size + suffix.len, little);
        suffix.append(edit.text);
        suffix.push(0);
    }
    return true;
}

fn write_tiff_ifd0(path: const u8[:], reader: Reader, edits: const ExifEdit[:],
                    overwrite: bool, keep_time: bool) -> i32 {
    if !valid_exif_text(edits) { return -1; }
    var little = false;
    if !tiff_byte_order(reader, little) { return -1; }
    var header: u8[>..] = [];
    if !read_at(reader, 0, 8, header) { return -1; }
    let root = uint32(header, 4, little);
    var count: u8[>..] = [];
    if !read_at(reader, root, 2, count) { return -1; }
    let dir_length = 6 + 12 * uint16(count, 0, little);

    var fields: Ifd0Field[>..] = [];
    var relayout = false;
    for edit in edits {
        var field = empty_ifd0_field();
        let remove = removes_exif_field(edit);
        if !find_ifd0_field(reader, edit.id, exif_edit_kind(edit), little, remove, !edit.requires_exif, field) {
            return -1;
        }
        fields.push(field);
        relayout = relayout || remove == field.found;
    }

    var original: u8[>..] = [];
    var directory: u8[>..] = [];
    if !read_at(reader, root, dir_length, original) { return -1; }
    directory.append(original);
    var patches: FilePatch[>..] = [];
    var before: u8[>..] = [];
    var after: u8[>..] = [];
    var suffix: u8[>..] = [];
    for edit, i in edits {
        let field = fields[i];
        if field.found && !update_tiff_row(reader, directory, root, suffix, edit, field, little,
                                          patches, before, after) { return -1; }
    }

    if relayout {
        if (reader.size + suffix.len) % 2 != 0 { suffix.push(0); }
        let new_root = reader.size + suffix.len;
        if !append_ifd0(directory[..], root, edits, fields, little, true, suffix) { return -1; }
        for edit, i in edits {
            let field = fields[i];
            if field.found || field.entry < 0 { continue; }
            if edit.id == 0x0112 {
                put_tiff_int(suffix, field.entry + 8, 2, edit.orientation, little);
            } else {
                replace_tiff_ascii(suffix, field.entry, field, edit.text, little, reader.size);
            }
        }
        var new_pointer: u8[>..] = [];
        new_pointer.append([0; 4]);
        put_tiff_int(new_pointer, 0, 4, new_root, little);
        add_tiff_patch(patches, before, after, 4, header[4..8], new_pointer[..]);
        for i in directory.len { directory[i] = 0; }
    }

    if suffix.len > 0 && reader.size + suffix.len > 0xffffffff { return -1; }
    if directory != original {
        add_tiff_patch(patches, before, after, root, original[..], directory[..]);
    }
    if patches.len == 0 && suffix.len == 0 { return 2; }
    return exiftoose_patch_and_append(path, reader.fd, reader.size, patches[..], before[..],
                                     after[..], suffix[..], overwrite, keep_time);
}
