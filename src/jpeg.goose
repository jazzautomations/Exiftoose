import .reader;
import .output;
import .tiff;
import .xmp;
import .iptc;
import .icc;

let MAX_JPEG_MARKERS = 4096;

fn is_frame(marker: i64) -> bool {
    return marker >= 0xc0 && marker <= 0xcf &&
           marker != 0xc4 && marker != 0xc8 && marker != 0xcc;
}

let JPEG_TAGS = ["JFIFVersion", "ResolutionUnit", "XResolution", "YResolution",
                 "EncodingProcess", "ColorComponents", "BitsPerSample"];

fn read_jfif(data: const u8[:], out: u8[>..]&, keys: EmittedTag[>..]&,
             options: Options, tags: u8[:][:]) -> bool {
    if data.len < 5 || data[..5] != "JFIF\x00" { return true; }
    if data.len < 14 || !within(data.len, 14, 3 * (data[12] as i64) * data[13]) { return false; }
    let group = "JFIF";
    let major = data[5] as i64;
    let minor = data[6] as i64;
    if options.numeric {
        emit_tag(out, keys, options, tags, group, "JFIFVersion", 0, str(major, " ", minor), false);
    } else {
        emit_decimal(out, keys, options, tags, group, "JFIFVersion", major + minor / 100.0, 2, true);
    }
    let unit = data[7] as i64;
    let units = ["None", "inches", "cm"];
    let label: u8[>..] = if unit < units.len { units[unit] } else { str("Unknown (", unit, ")") };
    emit_tag(out, keys, options, tags, group, "ResolutionUnit", unit, label, options.numeric);
    emit_tag(out, keys, options, tags, group, "XResolution", uint16(data, 8, false), "", true);
    emit_tag(out, keys, options, tags, group, "YResolution", uint16(data, 10, false), "", true);
    return true;
}

fn emit_jpeg_frame(frame: const u8[:], marker: i64, out: u8[>..]&, keys: EmittedTag[>..]&,
                   options: Options, tags: u8[:][:]) {
    let group = "File";
    let process = marker - 0xc0;
    let processes = ["Baseline DCT, Huffman coding", "Extended sequential DCT, Huffman coding",
                     "Progressive DCT, Huffman coding", "Lossless, Huffman coding", "",
                     "Differential sequential DCT, Huffman coding", "Differential progressive DCT, Huffman coding",
                     "Differential lossless, Huffman coding", "", "Extended sequential DCT, arithmetic coding",
                     "Progressive DCT, arithmetic coding", "Lossless, arithmetic coding", "",
                     "Differential sequential DCT, arithmetic coding", "Differential progressive DCT, arithmetic coding",
                     "Differential lossless, arithmetic coding"];
    emit_tag(out, keys, options, tags, group, "ImageWidth", uint16(frame, 3, false), "", true);
    emit_tag(out, keys, options, tags, group, "ImageHeight", uint16(frame, 1, false), "", true);
    emit_tag(out, keys, options, tags, group, "EncodingProcess", process, processes[process], options.numeric);
    emit_tag(out, keys, options, tags, group, "BitsPerSample", frame[0], "", true);
    emit_tag(out, keys, options, tags, group, "ColorComponents", frame[5], "", true);
}

struct JpegSegment {
    marker: i64,
    start: i64,
    body: i64,
    end: i64,
}

fn jpeg_segment(reader: Reader, position: i64, segment: JpegSegment&) -> bool {
    var offset = position;
    for fill in MAX_JPEG_MARKERS {
        var prefix: u8[>..] = [];
        if !read_at(reader, offset, 2, prefix) || prefix[0] != 0xff { return false; }
        let marker = prefix[1] as i64;
        if marker == 0xff { offset += 1; continue; }
        if marker == 0 || (marker >= 0xd0 && marker <= 0xd8) { return false; }
        if marker == 0xd9 || marker == 1 {
            segment = JpegSegment { marker: marker, start: offset, body: offset + 2, end: offset + 2 };
        } else {
            var length: u8[>..] = [];
            if !read_at(reader, offset + 2, 2, length) { return false; }
            let size = uint16(length, 0, false);
            if size < 2 || !within(reader.size, offset + 2, size) { return false; }
            segment = JpegSegment { marker: marker, start: offset, body: offset + 4, end: offset + 2 + size };
        }
        return true;
    }
    return false;
}

fn read_jpeg(reader: Reader, out: u8[>..]&, keys: EmittedTag[>..]&,
             options: Options, tags: u8[:][:], orientation: OrientationField&, exif_packet: bool) -> bool {
    var pos = 2;
    var saw_frame = false;
    var icc_count = 0;
    var icc_parts: IccPart[>..] = [];
    for marker_count in MAX_JPEG_MARKERS {
        var segment = JpegSegment { marker: 0, start: 0, body: 0, end: 0 };
        if !jpeg_segment(reader, pos, segment) { return false; }
        let marker = segment.marker;
        let body = segment.body;
        let body_size = segment.end - body;
        if marker == 0xd9 || marker == 0xda {
            return saw_frame && (marker == 0xd9 || body_size >= 4) &&
                   read_icc_parts(reader, icc_count, icc_parts, out, keys, options, tags);
        }
        if marker == 0xe2 && body_size >= 14 {
            var header: u8[>..] = [];
            if !read_at(reader, body, 14, header) { return false; }
            if header[..12] == "ICC_PROFILE\x00" {
                let number = header[12] as i64;
                let count = header[13] as i64;
                if number < 1 || number > count || (icc_count > 0 && icc_count != count) ||
                   icc_parts.len >= count { return false; }
                icc_count = count;
                icc_parts.push(IccPart { number: number, offset: body + 14, length: body_size - 14 });
            }
        }
        if marker == 0xe1 && body_size >= 6 {
            var identifier: u8[>..] = [];
            if !read_at(reader, body, 6, identifier) { return false; }
            if identifier == "Exif\x00\x00" {
                let tiff = Reader { fd: reader.fd, start: reader.start + body + 6, size: body_size - 6 };
                if exif_packet && !emit_file_packet(tiff, 0, tiff.size, out, keys, options, tags, "EXIF", "EXIF") {
                    return false;
                }
                if !read_tiff(tiff, out, keys, options, tags, orientation, "File") { return false; }
            }
        }
        if marker == 0xe1 && body_size > 29 {
            var identifier: u8[>..] = [];
            if !read_at(reader, body, 29, identifier) { return false; }
            if identifier == "http://ns.adobe.com/xap/1.0/\x00" {
                var packet: u8[>..] = [];
                if !read_packet(reader, body + 29, body_size - 29, packet) ||
                   !read_xmp(packet, out, keys, options, tags) { return false; }
            }
        }
        if marker == 0xe0 || marker == 0xed || marker == 0xfe {
            var data: u8[>..] = [];
            if !read_packet(reader, body, body_size, data) { return false; }
            if marker == 0xe0 {
                if !read_jfif(data, out, keys, options, tags) { return false; }
            } else if marker == 0xed {
                if data.len >= 14 && data[..14] == "Photoshop 3.0\x00" &&
                   !read_photoshop(data[14..], out, keys, options, tags) { return false; }
            } else {
                var comment: u8[>..] = [];
                append_utf8(comment, data);
                emit_tag(out, keys, options, tags, "File", "Comment", 0, comment, false);
            }
        }
        if is_frame(marker) && !saw_frame {
            var frame: u8[>..] = [];
            if body_size < 6 || !read_at(reader, body, 6, frame) { return false; }
            let components = frame[5] as i64;
            if components == 0 || body_size != 6 + 3 * components { return false; }
            emit_jpeg_frame(frame, marker, out, keys, options, tags);
            saw_frame = true;
        }
        pos = segment.end;
    }
    return false;
}
