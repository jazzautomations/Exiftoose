import .reader;
import .png;
import .jpeg_blocks;
import .file_edit;
import .output;
import .png_text;
import .exif_write;

extern fn exiftoose_crc32(data: const u8[:]) -> i64;
extern fn exiftoose_crc32_region(fd: i32, offset: i64, count: i64, expected: i64) -> bool;

let PNG_WRITE_FIELDS = ["Artist", "Author", "Comment", "Copyright", "CreationTime",
                        "Description", "Disclaimer", "Make", "Model", "Software",
                        "Source", "Title", "ModifyDate"];

struct PngTextEdit {
    field: i64,
    value: const u8[:],
}

struct PngTextMatch {
    offset: i64,
    edit: i64,
}

fn png_text_field(name: const u8[:]) -> i64 {
    if same_tag(name, "Creation Time") { return 4; }
    for tag, i in PNG_WRITE_FIELDS { if same_tag(name, tag) { return i; } }
    return -1;
}

fn matching_png_edit(field: i64, edits: const PngTextEdit[:]) -> i64 {
    for edit, i in edits { if field == edit.field { return i; } }
    return -1;
}

struct PngEditPlan {
    insertion: i64,
    palette: i64,
    end: i64,
    removed_icc: bool,
    changed: bool,
    late_text: bool,
    legacy_exif: bool,
    exif_count: i64,
    exif_offset: i64,
    exif_size: i64,
    bad_crc_at: i64,
}

fn new_png_edit_plan() -> PngEditPlan {
    return PngEditPlan { insertion: -1, palette: -1, end: 0, removed_icc: false,
                         changed: false, late_text: false, legacy_exif: false,
                         exif_count: 0, exif_offset: 0, exif_size: 0, bad_crc_at: -1 };
}

fn png_write_chunk_crc(reader: Reader, pos: i64, size: i64) -> bool {
    var stored: u8[>..] = [];
    return read_at(reader, pos + 8 + size, 4, stored) &&
           exiftoose_crc32_region(reader.fd, reader.start + pos + 4, size + 4, uint32(stored, 0, false));
}

fn legacy_app1_xmp(reader: Reader, kind: const u8[:], offset: i64, size: i64) -> bool {
    var text: u8[>..] = [];
    if !read_packet(reader, offset, size, text) { return false; }
    var decoded: u8[>..] = [];
    if kind == "zTXt" {
        if text.len == 0 || text[0] != 0 || !exiftoose_inflate_metadata(text[1..], decoded) { return false; }
    } else if kind == "tEXt" {
        decoded.append(text);
    } else { return false; }
    if decoded.len == 0 || decoded[0] != '\n' { return false; }
    var lines = 0;
    var prefix: u8[>..] = [];
    let xmp = "687474703a2f2f6e732e61646f62652e636f6d2f7861702f312e302f00";
    for byte in decoded {
        if lines < 3 {
            if byte == '\n' { lines += 1; }
        } else if byte != ' ' && byte != '\r' && byte != '\n' && byte != '\t' {
            prefix.push(byte);
            if prefix.len == xmp.len { return same_tag(prefix[..], xmp); }
        }
    }
    return false;
}

fn png_write_metadata_kind(reader: Reader, kind: const u8[:], offset: i64, size: i64,
                           wanted: i64, plan: PngEditPlan&, edits: const PngTextEdit[:],
                           matched: i64&) -> i64 {
    if kind == "eXIf" {
        plan.exif_count += 1;
        plan.exif_offset = offset;
        plan.exif_size = size;
        return JPEG_EXIF_BLOCK;
    }
    if kind == "zxIf" {
        plan.legacy_exif = true;
        return JPEG_EXIF_BLOCK;
    }
    if kind == "iCCP" { return JPEG_ICC_BLOCK; }
    if kind == "tEXt" || kind == "zTXt" || kind == "iTXt" {
        var prefix: u8[>..] = [];
        if !read_at(reader, offset, min(size, 80), prefix) { return -1; }
        let end = byte_index(prefix, 0);
        if end < 1 || end > 79 { return -1; }
        let keyword = prefix[..end];
        if keyword == "XML:com.adobe.xmp" || keyword == "Raw profile type xmp" { return JPEG_XMP_BLOCK; }
        if keyword == "Raw profile type exif" || keyword == "Raw profile type APP1" {
            plan.legacy_exif = true;
            let legacy_groups = JPEG_OTHER_APP_BLOCK | JPEG_EXIF_BLOCK | JPEG_XMP_BLOCK;
            if (wanted & legacy_groups) == legacy_groups { return JPEG_EXIF_BLOCK; }
            let xmp_requested = (wanted & JPEG_XMP_BLOCK) != 0;
            let value_at = end + 1;
            if keyword == "Raw profile type APP1" && xmp_requested &&
               legacy_app1_xmp(reader, kind, offset + value_at, size - value_at) {
                return JPEG_XMP_BLOCK;
            }
            return 0;
        }
        if keyword == "Raw profile type icc" || keyword == "Raw profile type icm" { return JPEG_ICC_BLOCK; }
        if edits.len > 0 && (kind != "iTXt" ||
           (prefix.len > end + 3 && prefix[end + 3] == 0)) {
            let field = png_text_field(keyword);
            if field != PNG_WRITE_FIELDS.len - 1 { matched = matching_png_edit(field, edits); }
        }
        if same_tag(keyword, "Comment") { return JPEG_COMMENT_BLOCK; }
        return JPEG_OTHER_APP_BLOCK;
    }
    if kind == "tIME" {
        if edits.len > 0 && size != 7 { return -1; }
        matched = matching_png_edit(PNG_WRITE_FIELDS.len - 1, edits);
    }
    if kind == "pHYs" || kind == "tIME" || kind == "gAMA" || kind == "sRGB" {
        return JPEG_OTHER_APP_BLOCK;
    }
    return 0;
}

fn plan_png_edit(reader: Reader, wanted: i64, ranges: DeleteRange[>..]&,
                 moves: DeleteRange[>..]&, plan: PngEditPlan&) -> bool {
    var matches: PngTextMatch[>..] = [];
    return plan_png_fields(reader, wanted, ranges, moves, plan, [], matches);
}

fn plan_png_fields(reader: Reader, wanted: i64, ranges: DeleteRange[>..]&,
                   moves: DeleteRange[>..]&, plan: PngEditPlan&,
                   edits: const PngTextEdit[:], matches: PngTextMatch[>..]&) -> bool {
    var ihdr: u8[>..] = [];
    if !read_at(reader, 8, 25, ihdr) || uint32(ihdr, 0, false) != 13 ||
       ihdr[4..8] != "IHDR" || !valid_png_header(ihdr) {
        return false;
    }
    if !png_write_chunk_crc(reader, 8, 13) {
        plan.bad_crc_at = 8;
        return false;
    }
    var saw_palette = false;
    var pos = 33;
    for index in MAX_PNG_CHUNKS {
        var header: u8[>..] = [];
        if !read_at(reader, pos, 8, header) { return false; }
        let size = uint32(header, 0, false);
        if size > 0x7fffffff || !within(reader.size, pos, 12 + size) { return false; }
        if !png_write_chunk_crc(reader, pos, size) {
            plan.bad_crc_at = pos;
            return false;
        }
        let kind = header[4..8];
        let next = pos + 12 + size;
        if kind == "IEND" {
            plan.end = next;
            return size == 0 && plan.insertion >= 0 && (ihdr[17] != 3 || saw_palette);
        }
        if kind == "IDAT" {
            if plan.insertion < 0 { plan.insertion = pos; }
        } else if kind == "PLTE" {
            if saw_palette || plan.insertion >= 0 || size == 0 || size > 768 || size % 3 != 0 { return false; }
            saw_palette = true;
            plan.palette = pos;
        } else if kind[0] < 'a' || kind[0] > 'z' {
            return false;
        }
        var matched = -1;
        let metadata = png_write_metadata_kind(reader, kind, pos + 8, size, wanted, plan, edits, matched);
        if matched >= 0 { matches.push(PngTextMatch { offset: pos, edit: matched }); }
        if metadata < 0 { return false; }
        let late = plan.insertion >= 0 &&
                   (kind == "tEXt" || kind == "iTXt" || kind == "zTXt" || kind == "eXIf");
        plan.late_text = plan.late_text || late;
        let range = DeleteRange { start: pos, end: next };
        if (metadata & wanted) != 0 || matched >= 0 {
            ranges.push(range);
            plan.changed = true;
            plan.removed_icc = plan.removed_icc || metadata == JPEG_ICC_BLOCK;
        } else if late {
            ranges.push(range);
            moves.push(range);
        }
        pos = next;
    }
    return false;
}

fn append_png_region(reader: Reader, start: i64, end: i64, out: u8[>..]&) -> bool {
    if end < start || end - start > 8 * 1024 * 1024 - out.len { return false; }
    var position = start;
    while position < end {
        let count = min(end - position, 65536);
        if !read_at(reader, position, count, out) { return false; }
        position += count;
    }
    return true;
}

fn prepare_png_relocation(reader: Reader, position: i64, idat: i64, ranges: const DeleteRange[:],
                          moves: const DeleteRange[:], replacement: u8[>..]&,
                          deletions: DeleteRange[>..]&) -> bool {
    var cursor = position;
    for range in ranges {
        if range.start >= idat { break; }
        if !append_png_region(reader, cursor, range.start, replacement) { return false; }
        cursor = range.end;
    }
    if !append_png_region(reader, cursor, idat, replacement) { return false; }
    for range in moves {
        if !append_png_region(reader, range.start, range.end, replacement) { return false; }
    }
    if position < idat { deletions.push(DeleteRange { start: position, end: idat }); }
    for range in ranges { if range.start >= idat { deletions.push(range); } }
    return true;
}

fn append_png_uint32(out: u8[>..]&, value: i64) {
    out.push(((value >> 24) & 255) as u8);
    out.push(((value >> 16) & 255) as u8);
    out.push(((value >> 8) & 255) as u8);
    out.push((value & 255) as u8);
}

fn append_png_chunk(out: u8[>..]&, kind: const u8[:], payload: const u8[:]) {
    let start = out.len;
    append_png_uint32(out, payload.len);
    out.append(kind);
    out.append(payload);
    let crc = exiftoose_crc32(out[start + 4..]);
    append_png_uint32(out, crc);
}

fn encode_png_text(keyword: const u8[:], value: const u8[:], out: u8[>..]&) -> bool {
    var offset = 0;
    var ascii = true;
    while offset < value.len {
        let width = utf8_length(value[offset..]);
        if width == 0 || value[offset] == 0 { return false; }
        ascii = ascii && width == 1;
        offset += width;
    }
    var payload: u8[>..] = [];
    payload.append(keyword);
    payload.push(0);
    if !ascii { payload.append([0; 4]); }
    payload.append(value);
    append_png_chunk(out, if ascii { "tEXt" } else { "iTXt" }, payload[..]);
    return true;
}

fn write_png_chunks(path: const u8[:], reader: Reader, wanted: i64, chunks: const u8[:],
                    overwrite: bool, keep_time: bool) -> i32 {
    var ranges: DeleteRange[>..] = [];
    var moves: DeleteRange[>..] = [];
    var plan = new_png_edit_plan();
    if !plan_png_edit(reader, wanted, ranges, moves, plan) { return -1; }
    if (wanted & JPEG_TRAILER_BLOCK) != 0 && plan.end < reader.size {
        ranges.push(DeleteRange { start: plan.end, end: reader.size });
        plan.changed = true;
    }
    return apply_png_plan(path, reader, wanted, chunks, ranges[..], moves[..], plan, overwrite, keep_time);
}

fn valid_png_chunk_name(name: const u8[:]) -> bool {
    for byte in name {
        if !((byte >= 'A' && byte <= 'Z') || (byte >= 'a' && byte <= 'z')) { return false; }
    }
    return true;
}

fn warn_late_png_metadata(path: const u8[:]) {
    diagnostic("Warning: [minor] Text/EXIF chunk(s) found after PNG IDAT (fixed) - ", path);
}

fn apply_png_plan(path: const u8[:], reader: Reader, wanted: i64, chunks: const u8[:],
                   ranges: const DeleteRange[:], moves: const DeleteRange[:], plan: PngEditPlan,
                   overwrite: bool, keep_time: bool) -> i32 {
    let warn_icc = plan.removed_icc && chunks.len == 0;
    if !warn_icc && plan.late_text {
        warn_late_png_metadata(path);
    }
    if !plan.changed && chunks.len == 0 { return 2; }
    var replacement: u8[>..] = [];
    replacement.append(chunks);
    let color = chunks.len > 0 && (wanted & JPEG_ICC_BLOCK) != 0 && plan.palette >= 0;
    let insertion = if color { plan.palette } else { plan.insertion };
    let position = if ranges.len > 0 { min(insertion, ranges[0].start) } else { insertion };
    var status: i32 = -1;
    if moves.len == 0 {
        status = exiftoose_insert_and_delete(path, reader.fd, position, replacement, ranges,
                                            overwrite, keep_time);
    } else {
        var deletions: DeleteRange[>..] = [];
        if !prepare_png_relocation(reader, position, plan.insertion, ranges, moves,
                                    replacement, deletions) { return -1; }
        status = exiftoose_insert_and_delete(path, reader.fd, position, replacement, deletions[..],
                                            overwrite, keep_time);
    }
    if status >= 0 && warn_icc {
        diagnostic("Warning: ICC_Profile deleted. Image colors may be affected - ", path);
    }
    return status;
}

fn write_png_metadata(path: const u8[:], reader: Reader, wanted: i64, comment: const u8[:],
                      overwrite: bool, keep_time: bool) -> i32 {
    var chunks: u8[>..] = [];
    if comment.len > 0 && !encode_png_text("Comment", comment, chunks) { return -1; }
    return write_png_chunks(path, reader, wanted, chunks[..], overwrite, keep_time);
}


fn write_png_fields(path: const u8[:], reader: Reader, edits: const ExifEdit[:],
                     text: const PngTextEdit[:], overwrite: bool, keep_time: bool) -> i32 {
    var ranges: DeleteRange[>..] = [];
    var moves: DeleteRange[>..] = [];
    var plan = new_png_edit_plan();
    var matches: PngTextMatch[>..] = [];
    let wanted = if edits.len > 0 { JPEG_EXIF_BLOCK } else { 0 };
    if !plan_png_fields(reader, wanted, ranges, moves, plan, text, matches) {
        var kind: u8[>..] = [];
        if plan.bad_crc_at >= 0 && read_at(reader, plan.bad_crc_at + 4, 4, kind) &&
           valid_png_chunk_name(kind[..]) {
            diagnostic(str("Error: [minor] Bad CRC for ", kind[..], " chunk - "), path);
            return -3;
        }
        return -1;
    }
    if wanted != 0 && plan.exif_count > 1 {
        diagnostic("Error: [minor] IFD0 pointer references previous IFD0 directory - ", path);
        return -3;
    }
    if wanted != 0 && plan.legacy_exif { return -1; }
    let packet = Reader { fd: reader.fd, start: reader.start + plan.exif_offset,
                          size: plan.exif_size };
    var tiff: u8[>..] = [];
    let density = ExifDensity { x: 72, y: 72, unit: 2 };
    let status = if edits.len == 0 { 2 }
                 else { prepare_exif_packet(packet, plan.exif_count == 1, density, edits, tiff) };
    if status < 0 { return status; }
    if text.len > 0 {
        return apply_png_field_edits(path, reader, ranges[..], matches[..], plan, text,
                                     status == 0, tiff[..], overwrite, keep_time);
    }
    if status != 0 {
        if status == 2 && plan.late_text { warn_late_png_metadata(path); }
        return status;
    }
    var chunks: u8[>..] = [];
    if tiff.len > 0 { append_png_chunk(chunks, "eXIf", tiff[..]); }
    return apply_png_plan(path, reader, JPEG_EXIF_BLOCK, chunks[..], ranges[..], moves[..],
                          plan, overwrite, keep_time);
}


fn png_date_number(value: const u8[:]) -> i64 {
    var number = 0;
    for byte in value {
        if byte < '0' || byte > '9' { return -1; }
        number = number * 10 + (byte - '0');
    }
    return number;
}

fn encode_png_field(edit: PngTextEdit, keyword: const u8[:], chunks: u8[>..]&) -> bool {
    if edit.value.len == 0 { return true; }
    if edit.value.len > 65533 { return false; }
    let name = PNG_WRITE_FIELDS[edit.field];
    if name != "CreationTime" && name != "ModifyDate" {
        return encode_png_text(keyword, edit.value, chunks);
    }
    let value = edit.value;
    if value.len < 19 || (value[4] != ':' && value[4] != '-') || value[7] != value[4] ||
       (value[10] != ' ' && value[10] != 'T') || value[13] != ':' || value[16] != ':' {
        return false;
    }
    let year = png_date_number(value[..4]);
    let month = png_date_number(value[5..7]);
    let day = png_date_number(value[8..10]);
    let hour = png_date_number(value[11..13]);
    let minute = png_date_number(value[14..16]);
    let second = png_date_number(value[17..19]);
    if year < 0 || month < 1 || month > 12 || day < 1 || day > 31 ||
       hour < 0 || hour > 23 || minute < 0 || minute > 59 || second < 0 || second > 60 {
        return false;
    }
    var suffix = 19;
    if suffix < value.len && value[suffix] == '.' {
        suffix += 1;
        let start = suffix;
        while suffix < value.len && value[suffix] >= '0' && value[suffix] <= '9' { suffix += 1; }
        if suffix == start { return false; }
    }
    if suffix < value.len {
        let zone = value[suffix..];
        if zone != "Z" {
            if zone.len != 6 || (zone[0] != '+' && zone[0] != '-') || zone[3] != ':' { return false; }
            let hours = png_date_number(zone[1..3]);
            let minutes = png_date_number(zone[4..6]);
            if hours < 0 || hours > 23 || minutes < 0 || minutes > 59 { return false; }
        }
    }
    let binary: u8[7] = [(year >> 8) as u8, (year & 255) as u8, month as u8, day as u8,
                         hour as u8, minute as u8, second as u8];
    if name == "ModifyDate" {
        append_png_chunk(chunks, "tIME", binary[..]);
        return true;
    }
    let text = str(png_time(binary[..]), value[19..]);
    return encode_png_text(keyword, text, chunks);
}

fn append_png_text_edit(reader: Reader, range: DeleteRange, edit: PngTextEdit, out: u8[>..]&) -> bool {
    if edit.value.len == 0 { return true; }
    if edit.field == PNG_WRITE_FIELDS.len - 1 { return encode_png_field(edit, "", out); }
    var prefix: u8[>..] = [];
    if !read_at(reader, range.start + 8, min(range.end - range.start - 12, 80), prefix) { return false; }
    let sep = byte_index(prefix, 0);
    return sep > 0 && encode_png_field(edit, prefix[..sep], out);
}

fn apply_png_field_edits(path: const u8[:], reader: Reader, ranges: const DeleteRange[:],
                         matches: const PngTextMatch[:], plan: PngEditPlan, edits: const PngTextEdit[:],
                         exif_changed: bool, exif: const u8[:], overwrite: bool, keep_time: bool) -> i32 {
    var seen: bool[13] = [false; 13];
    var changed = exif_changed || matches.len > 0;
    for item in matches { seen[item.edit] = true; }
    var fresh: u8[>..] = [];
    for edit, i in edits {
        let name = PNG_WRITE_FIELDS[edit.field];
        let keyword = if name == "CreationTime" { "Creation Time" } else { name };
        if !seen[i] && !encode_png_field(edit, keyword, fresh) { return -1; }
    }
    changed = changed || fresh.len > 0;
    if plan.late_text { warn_late_png_metadata(path); }
    if !changed { return 2; }
    let position = if ranges.len > 0 { min(plan.insertion, ranges[0].start) } else { plan.insertion };
    var cursor = position;
    var next = 0;
    var replacement: u8[>..] = [];
    var late: u8[>..] = [];
    var deletions: DeleteRange[>..] = [];
    for range in ranges {
        let before_idat = range.start < plan.insertion;
        if before_idat {
            if !append_png_region(reader, cursor, range.start, replacement) { return -1; }
            cursor = range.end;
        } else {
            deletions.push(range);
        }
        let is_exif = plan.exif_count == 1 && range.start == plan.exif_offset - 8;
        if next < matches.len && matches[next].offset == range.start {
            let edit = edits[matches[next].edit];
            if before_idat {
                if !append_png_text_edit(reader, range, edit, replacement) { return -1; }
            } else if !append_png_text_edit(reader, range, edit, late) { return -1; }
            next += 1;
        } else if is_exif && exif_changed {
            if exif.len > 0 {
                if before_idat { append_png_chunk(replacement, "eXIf", exif); }
                else { append_png_chunk(late, "eXIf", exif); }
            }
        } else {
            if before_idat {
                if !append_png_region(reader, range.start, range.end, replacement) { return -1; }
            } else if !append_png_region(reader, range.start, range.end, late) { return -1; }
        }
    }
    if !append_png_region(reader, cursor, plan.insertion, replacement) { return -1; }
    replacement.append(late);
    replacement.append(fresh);
    if exif.len > 0 && plan.exif_count == 0 { append_png_chunk(replacement, "eXIf", exif); }
    if replacement.len > 8 * 1024 * 1024 { return -1; }
    var removed: DeleteRange[>..] = [];
    if position < plan.insertion { removed.push(DeleteRange { start: position, end: plan.insertion }); }
    for range in deletions { removed.push(range); }
    return exiftoose_insert_and_delete(path, reader.fd, position, replacement, removed[..],
                                       overwrite, keep_time);
}
