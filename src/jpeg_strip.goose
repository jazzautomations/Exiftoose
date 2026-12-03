import .reader;
import .jpeg;
import .jpeg_blocks;
import .output;
import .file_edit;

fn jpeg_entropy_end(reader: Reader, start: i64) -> i64 {
    var pos = start;
    var marker_prefix = false;
    while pos < reader.size {
        var bytes: u8[>..] = [];
        let count = min(65536, reader.size - pos);
        if !read_at(reader, pos, count, bytes) { return -1; }
        for byte, index in bytes {
            if byte == 0xff {
                marker_prefix = true;
            } else if marker_prefix {
                // Stuffed 0xff bytes, restart markers and TEM remain part of the scan.
                if byte != 0 && byte != 1 && !(byte >= 0xd0 && byte <= 0xd7) {
                    return pos + index - 1;
                }
                marker_prefix = false;
            }
        }
        pos += count;
    }
    return -1;
}

fn jpeg_image_end(reader: Reader, scan_start: i64) -> i64 {
    var pos = scan_start;
    var entropy = true;
    for index in MAX_JPEG_MARKERS {
        if entropy { pos = jpeg_entropy_end(reader, pos); }
        if pos < 0 { return -1; }
        var marker = JpegSegment { marker: 0, start: 0, body: 0, end: 0 };
        if !jpeg_segment(reader, pos, marker) { return -1; }
        if marker.marker == 0xd9 { return marker.end; }
        // DNL may appear within an active scan. SOS starts the next scan.
        entropy = marker.marker == 0xda || (entropy && marker.marker == 0xdc);
        pos = marker.end;
    }
    return -1;
}

fn strip_jpeg(path: const u8[:], reader: Reader, wanted: i64, overwrite: bool, keep_time: bool) -> i32 {
    var blocks: JpegBlock[>..] = [];
    var layout = JpegLayout { insertion: 0, scan_start: 0 };
    if !find_jpeg_blocks(reader, wanted, blocks, layout) { return -1; }
    let end = jpeg_image_end(reader, layout.scan_start);
    if end < 0 {
        diagnostic("Error: JPEG EOI marker not found - ", path);
        return -3;
    }

    var ranges: DeleteRange[>..] = [];
    var removed_icc = false;
    for item in blocks {
        ranges.push(DeleteRange { start: item.start, end: item.end });
        removed_icc = removed_icc || item.kind == JPEG_ICC_BLOCK;
    }
    if (wanted & JPEG_TRAILER_BLOCK) != 0 && end < reader.size {
        ranges.push(DeleteRange { start: end, end: reader.size });
    }
    if ranges.len == 0 { return 2; }
    let status = exiftoose_delete_ranges(path, reader.fd, ranges[..], overwrite, keep_time);
    if status >= 0 && removed_icc {
        diagnostic("Warning: ICC_Profile deleted. Image colors may be affected - ", path);
    }
    return status;
}
