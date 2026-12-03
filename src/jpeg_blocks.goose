import .reader;
import .jpeg;
import .output;

let JPEG_EXIF_BLOCK = 1;
let JPEG_XMP_BLOCK = 2;
let JPEG_ICC_BLOCK = 4;
let JPEG_COMMENT_BLOCK = 8;
let JPEG_ADOBE_BLOCK = 16;
let JPEG_JFIF_BLOCK = 32;
let JPEG_OTHER_APP_BLOCK = 64;
let JPEG_TRAILER_BLOCK = 128;
let JPEG_DEFAULT_STRIP = JPEG_EXIF_BLOCK | JPEG_XMP_BLOCK | JPEG_ICC_BLOCK |
                         JPEG_COMMENT_BLOCK | JPEG_JFIF_BLOCK | JPEG_OTHER_APP_BLOCK |
                         JPEG_TRAILER_BLOCK;
let MAX_JPEG_EDIT_BYTES = 8 * 1024 * 1024;

struct JpegBlock {
    kind: i64,
    start: i64,
    end: i64,
}

struct JpegLayout {
    insertion: i64,
    scan_start: i64,
}

fn jpeg_block_kind(reader: Reader, segment: JpegSegment) -> i64 {
    if segment.marker == 0xfe { return JPEG_COMMENT_BLOCK; }
    if segment.marker < 0xe0 || segment.marker > 0xef { return 0; }
    if segment.marker != 0xe0 && segment.marker != 0xe1 &&
       segment.marker != 0xe2 && segment.marker != 0xee { return JPEG_OTHER_APP_BLOCK; }
    var prefix: u8[>..] = [];
    if !read_at(reader, segment.body, min(35, segment.end - segment.body), prefix) { return -1; }
    if segment.marker == 0xe1 {
        if prefix.len >= 6 && prefix[..6] == "Exif\x00\x00" { return JPEG_EXIF_BLOCK; }
        if prefix.len >= 29 && prefix[..29] == "http://ns.adobe.com/xap/1.0/\x00" {
            return JPEG_XMP_BLOCK;
        }
        if prefix.len >= 35 && prefix[..35] == "http://ns.adobe.com/xmp/extension/\x00" {
            return JPEG_XMP_BLOCK;
        }
    } else if segment.marker == 0xe2 && prefix.len >= 12 && prefix[..12] == "ICC_PROFILE\x00" {
        return JPEG_ICC_BLOCK;
    } else if segment.marker == 0xe0 && prefix.len >= 5 &&
              (prefix[..5] == "JFIF\x00" || prefix[..5] == "JFXX\x00") {
        return JPEG_JFIF_BLOCK;
    } else if segment.marker == 0xee && prefix.len >= 5 && prefix[..5] == "Adobe" {
        return JPEG_ADOBE_BLOCK;
    }
    return JPEG_OTHER_APP_BLOCK;
}

fn find_jpeg_blocks(reader: Reader, wanted: i64, blocks: JpegBlock[>..]&, layout: JpegLayout&) -> bool {
    var signature: u8[>..] = [];
    if !read_at(reader, 0, 3, signature) || probe(signature) != "JPEG" { return false; }
    layout.insertion = 2;
    var pos = 2;
    var frame = false;
    for index in MAX_JPEG_MARKERS {
        var segment = JpegSegment { marker: 0, start: 0, body: 0, end: 0 };
        if !jpeg_segment(reader, pos, segment) { return false; }
        if segment.marker == 0xda {
            layout.scan_start = segment.end;
            return frame && segment.end - segment.body >= 4;
        }
        if segment.marker == 0xd9 { return false; }
        if is_frame(segment.marker) {
            var frame_header: u8[>..] = [];
            if segment.end - segment.body < 6 || !read_at(reader, segment.body, 6, frame_header) ||
               frame_header[5] == 0 || segment.end - segment.body != 6 + 3 * (frame_header[5] as i64) {
                return false;
            }
            frame = true;
        }
        if segment.marker == 0xe0 && layout.insertion == pos { layout.insertion = segment.end; }
        let kind = jpeg_block_kind(reader, segment);
        if kind < 0 { return false; }
        if (wanted & kind) != 0 {
            blocks.push(JpegBlock { kind: kind, start: segment.start, end: segment.end });
        }
        pos = segment.end;
    }
    return false;
}

fn emit_jpeg_segment(out: u8[>..]&, marker: u8, prefix: const u8[:], payload: const u8[:]) -> bool {
    let size = prefix.len + payload.len + 2;
    if size > 65535 || size + 2 > MAX_JPEG_EDIT_BYTES - out.len { return false; }
    out.append([255, marker, (size >> 8) as u8, (size & 255) as u8]);
    out.append(prefix);
    out.append(payload);
    return true;
}

fn read_jpeg_edit_bytes(reader: Reader, offset: i64, length: i64, bytes: u8[>..]&) -> bool {
    if !within(reader.size, offset, length) || length > MAX_JPEG_EDIT_BYTES - bytes.len { return false; }
    var consumed = 0;
    while consumed < length {
        let count = min(65536, length - consumed);
        if !read_at(reader, offset + consumed, count, bytes) { return false; }
        consumed += count;
    }
    return true;
}

fn complete_jpeg_icc(reader: Reader, blocks: const JpegBlock[:]) -> bool {
    var seen: bool[256] = [false; 256];
    var total = 0;
    var found = 0;
    for item in blocks {
        if item.kind != JPEG_ICC_BLOCK { continue; }
        var fragment: u8[>..] = [];
        let start = item.start + 16;
        if item.end - start <= 2 || !read_at(reader, start, 2, fragment) { return false; }
        let index = fragment[0] as i64;
        let count = fragment[1] as i64;
        if index == 0 || index > count || (total != 0 && total != count) || seen[index] {
            return false;
        }
        if index == 1 {
            var header: u8[>..] = [];
            if item.end - start < 42 || !read_at(reader, start + 2, 40, header) ||
               probe(header) != "ICC" { return false; }
        }
        seen[index] = true;
        total = count;
        found += 1;
    }
    return found == total;
}

fn copy_jpeg_blocks(reader: Reader, wanted: i64, bytes: u8[>..]&) -> i64 {
    var blocks: JpegBlock[>..] = [];
    var layout = JpegLayout { insertion: 0, scan_start: 0 };
    if !find_jpeg_blocks(reader, wanted, blocks, layout) { return -1; }
    let copy_icc = (wanted & JPEG_ICC_BLOCK) != 0 && complete_jpeg_icc(reader, blocks[..]);
    var present = 0;
    for item in blocks {
        if item.kind == JPEG_ICC_BLOCK && !copy_icc { continue; }
        if (item.kind == JPEG_EXIF_BLOCK || item.kind == JPEG_COMMENT_BLOCK) &&
           (present & item.kind) != 0 { continue; }
        if item.kind == JPEG_EXIF_BLOCK {
            var tiff: u8[>..] = [];
            let body = item.start + 10;
            if item.end - body < 8 || !read_at(reader, body, 8, tiff) || probe(tiff) != "TIFF" {
                continue;
            }
            let first = uint32(tiff, 4, tiff[..2] == "II");
            var count: u8[>..] = [];
            if first < 8 || !within(item.end - body, first, 2) ||
               !read_at(reader, body + first, 2, count) ||
               !within(item.end - body, first, 6 + uint16(count, 0, tiff[..2] == "II") * 12) {
                continue;
            }
        }
        if !read_jpeg_edit_bytes(reader, item.start, item.end - item.start, bytes) { return -1; }
        present |= item.kind;
    }
    return present;
}

fn splice_jpeg_blocks(path: const u8[:], reader: Reader, wanted: i64, replacement: const u8[:],
                      overwrite: bool, keep_time: bool) -> i32 {
    var blocks: JpegBlock[>..] = [];
    var layout = JpegLayout { insertion: 0, scan_start: 0 };
    if !find_jpeg_blocks(reader, wanted, blocks, layout) { return -1; }
    if blocks.len == 0 {
        if replacement.len == 0 { return 2; }
        return exiftoose_splice(path, reader.fd, layout.insertion, "", replacement, overwrite, keep_time);
    }
    let start = blocks[0].start;
    let end = blocks[blocks.len - 1].end;
    var before: u8[>..] = [];
    if !read_jpeg_edit_bytes(reader, start, end - start, before) { return -1; }
    var after: u8[>..] = [];
    after.append(replacement);
    var cursor = start;
    var removed_icc = false;
    for item in blocks {
        removed_icc = removed_icc || (item.kind == JPEG_ICC_BLOCK && replacement.len == 0);
        let gap = item.start - cursor;
        if gap > MAX_JPEG_EDIT_BYTES - after.len { return -1; }
        after.append(before[cursor - start..item.start - start]);
        cursor = item.end;
    }
    let status = exiftoose_splice(path, reader.fd, start, before, after, overwrite, keep_time);
    if status >= 0 && removed_icc {
        diagnostic("Warning: ICC_Profile deleted. Image colors may be affected - ", path);
    }
    return status;
}
