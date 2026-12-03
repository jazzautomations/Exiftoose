import .reader;
import .output;
import .png;
import .png_write;
import .jpeg;
import .jpeg_blocks;
import .tiff;
import .riff;
import .file_edit;
import .xmp;

extern fn exiftoose_deflate_metadata(input: const u8[:], output: u8[>..]&) -> bool;

struct MetadataPacket {
    kind: i64,
    start: i64,
    end: i64,
}

struct PacketCopy {
    jpeg_groups: i64,
    png_groups: i64,
    webp_groups: i64,
    jpeg: const u8[:],
    png: const u8[:],
    webp: const u8[:],
}

fn collect_copy_packets(reader: Reader, format: const u8[:], wanted: i64,
                        content: u8[>..]&, packets: MetadataPacket[>..]&) -> i64 {
    if format == "ICC" {
        if (wanted & JPEG_ICC_BLOCK) == 0 || reader.size < 132 { return 0; }
        var header: u8[>..] = [];
        if !read_at(reader, 0, 132, header) { return 0; }
        let size = uint32(header, 0, false);
        let count = uint32(header, 128, false);
        if size != reader.size || size > MAX_METADATA_PACKET || count > 4096 { return 0; }
        let table_end = 132 + count * 12;
        var profile: u8[>..] = [];
        if table_end > size || !read_packet(reader, 0, size, profile) { return 0; }
        for index in count {
            let entry = 132 + index * 12;
            let offset = uint32(profile, entry + 4, false);
            let length = uint32(profile, entry + 8, false);
            if offset < table_end || !within(size, offset, length) { return 0; }
        }
        let start = content.len;
        content.append(profile);
        packets.push(MetadataPacket { kind: JPEG_ICC_BLOCK, start: start, end: content.len });
        return JPEG_ICC_BLOCK;
    }
    if format == "XMP" {
        if (wanted & JPEG_XMP_BLOCK) == 0 || reader.size <= 0 || reader.size > MAX_JPEG_EDIT_BYTES {
            return 0;
        }
        var packet: u8[>..] = [];
        var validation: u8[>..] = [];
        var validation_keys: EmittedTag[>..] = [];
        var selectors: u8[:][>..] = [];
        var xmp_selector = str("XMP");
        selectors.push(xmp_selector[..]);
        let options = Options { numeric: false, grouped: false, duplicates: false, composites: false,
                                json: false, binary: false, short: 0, source_path: "",
                                custom_separator: false, list_separator: "", binary_separator: "",
                                binary_terminator: "" };
        if !read_packet(reader, 0, reader.size, packet) ||
           !read_xmp(packet, validation, validation_keys, options, selectors[..]) { return 0; }
        let start = content.len;
        content.append(packet);
        packets.push(MetadataPacket { kind: JPEG_XMP_BLOCK, start: start, end: content.len });
        return JPEG_XMP_BLOCK;
    }
    var exif = str("EXIF");
    var xmp = str("XMP");
    var icc = str("ICC_Profile");
    var comment = str("Comment");
    var selectors: u8[:][>..] = [];
    if (wanted & JPEG_EXIF_BLOCK) != 0 { selectors.push(exif[..]); }
    if (wanted & JPEG_XMP_BLOCK) != 0 { selectors.push(xmp[..]); }
    if (wanted & JPEG_ICC_BLOCK) != 0 { selectors.push(icc[..]); }
    if (wanted & JPEG_COMMENT_BLOCK) != 0 { selectors.push(comment[..]); }
    var orientation = no_orientation();
    var bytes: u8[>..] = [];
    var keys: EmittedTag[>..] = [];
    let options = Options { numeric: false, grouped: false, duplicates: false, composites: false,
                            json: false, binary: true, short: 0, source_path: "",
                            custom_separator: false, list_separator: "", binary_separator: "",
                            binary_terminator: "" };
    var extended = false;
    let valid = if format == "PNG" { read_png(reader, bytes, keys, options, selectors[..], orientation) }
                else if format == "JPEG" {
                    read_jpeg(reader, bytes, keys, options, selectors[..], orientation, true)
                } else if format == "WEBP" {
                    read_riff(reader, true, bytes, keys, options, selectors[..], orientation, extended)
                } else { false };
    if !valid { return 0; }
    var present = 0;
    for record, index in keys {
        let name = tag_name(bytes, record);
        let kind = if name == "EXIF" { JPEG_EXIF_BLOCK } else if name == "XMP" { JPEG_XMP_BLOCK }
                   else if name == "ICC_Profile" { JPEG_ICC_BLOCK } else { JPEG_COMMENT_BLOCK };
        let start = content.len;
        if record.packet_offset >= 0 {
            if !read_jpeg_edit_bytes(reader, record.packet_offset, record.packet_size, content) { return -1; }
        } else {
            let end = if index + 1 < keys.len { keys[index + 1].start } else { bytes.len };
            if end - record.value > MAX_JPEG_EDIT_BYTES - content.len { return -1; }
            content.append(bytes[record.value..end]);
        }
        if content.len == start { continue; }
        packets.push(MetadataPacket { kind: kind, start: start, end: content.len });
        present |= kind;
    }
    return present;
}

fn encode_png_copy(packets: const MetadataPacket[:], data: const u8[:], output: u8[>..]&) -> bool {
    for kind in [JPEG_ICC_BLOCK, JPEG_XMP_BLOCK, JPEG_EXIF_BLOCK, JPEG_COMMENT_BLOCK] {
        for packet in packets {
            if packet.kind != kind { continue; }
            let value = data[packet.start..packet.end];
            if kind == JPEG_EXIF_BLOCK {
                append_png_chunk(output, "eXIf", value);
            } else if kind == JPEG_COMMENT_BLOCK {
                if !encode_png_text("Comment", value, output) { return false; }
            } else {
                var payload: u8[>..] = [];
                if kind == JPEG_ICC_BLOCK {
                    payload.append("icm\x00\x00");
                    if !exiftoose_deflate_metadata(value, payload) { return false; }
                    append_png_chunk(output, "iCCP", payload[..]);
                } else {
                    payload.append("XML:com.adobe.xmp\x00\x00\x00\x00\x00");
                    payload.append(value);
                    append_png_chunk(output, "iTXt", payload[..]);
                }
            }
        }
    }
    return output.len <= MAX_JPEG_EDIT_BYTES;
}

fn encode_jpeg_copy(packets: const MetadataPacket[:], data: const u8[:], output: u8[>..]&) -> bool {
    for packet in packets {
        let value = data[packet.start..packet.end];
        if packet.kind == JPEG_EXIF_BLOCK {
            if !emit_jpeg_segment(output, 0xe1, "Exif\x00\x00", value) { return false; }
        } else if packet.kind == JPEG_XMP_BLOCK {
            if !emit_jpeg_segment(output, 0xe1, "http://ns.adobe.com/xap/1.0/\x00", value) { return false; }
        } else if packet.kind == JPEG_ICC_BLOCK {
            let capacity = 65519;
            let count = (value.len + capacity - 1) / capacity;
            if count > 255 { return false; }
            var prefix: u8[14] = ['I', 'C', 'C', '_', 'P', 'R', 'O', 'F', 'I', 'L', 'E', 0, 0, count as u8];
            for index in count {
                prefix[12] = (index + 1) as u8;
                let start = index * capacity;
                if !emit_jpeg_segment(output, 0xe2, prefix[..], value[start..min(start + capacity, value.len)]) {
                    return false;
                }
            }
        } else if !emit_jpeg_segment(output, 0xfe, "", value) { return false; }
    }
    return true;
}

fn append_webp_copy_size(out: u8[>..]&, value: i64) {
    out.push((value & 255) as u8);
    out.push(((value >> 8) & 255) as u8);
    out.push(((value >> 16) & 255) as u8);
    out.push(((value >> 24) & 255) as u8);
}

fn encode_webp_copy(packets: const MetadataPacket[:], data: const u8[:], output: u8[>..]&) -> i64 {
    var present = 0;
    for kind in [JPEG_ICC_BLOCK, JPEG_XMP_BLOCK, JPEG_EXIF_BLOCK] {
        for packet in packets {
            if packet.kind != kind { continue; }
            let value = data[packet.start..packet.end];
            output.append(if kind == JPEG_ICC_BLOCK { "ICCP" } else if kind == JPEG_XMP_BLOCK { "XMP " } else { "EXIF" });
            append_webp_copy_size(output, value.len);
            output.append(value);
            if (value.len & 1) != 0 { output.push(0); }
            present |= kind;
        }
    }
    if output.len > MAX_JPEG_EDIT_BYTES { return -1; }
    return present;
}

fn invalid_xmp_copy_trailer(packet: const u8[:]) -> bool {
    // Packets with an explicit wrapper must end with its closing instruction.
    if packet.len < 9 || packet[..9] != "<?xpacket" { return false; }
    let tail = packet[max(0, packet.len - 32)..];
    for c, index in tail {
        if c != 'e' || !within(tail.len, index, 9) { continue; }
        let trailer = tail[index..index + 9];
        if trailer[..4] == "end=" && (trailer[4] == 34 || trailer[4] == 39) &&
           (trailer[5] == 'w' || trailer[5] == 'r') && trailer[6] == trailer[4] &&
           trailer[7..] == "?>" { return false; }
    }
    return true;
}

fn prepare_packet_copy(reader: Reader, wanted: i64, jpeg: u8[>..]&, png: u8[>..]&,
                       webp: u8[>..]&, jpeg_groups: i64&, png_groups: i64&, webp_groups: i64&,
                       jpeg_format_error: bool&, invalid_xmp: bool&) {
    jpeg_format_error = false;
    invalid_xmp = false;
    var head: u8[>..] = [];
    if !read_at(reader, 0, min(reader.size, 40), head) { return; }
    let format = if looks_like_xml(head) { "XMP" } else { probe(head) };
    if format == "PNG" {
        var ranges: DeleteRange[>..] = [];
        var moves: DeleteRange[>..] = [];
        var plan = new_png_edit_plan();
        if !plan_png_edit(reader, 0, ranges, moves, plan) { return; }
    }
    var data: u8[>..] = [];
    var packets: MetadataPacket[>..] = [];
    var present = collect_copy_packets(reader, format, wanted, data, packets);
    var accepted: MetadataPacket[>..] = [];
    if present > 0 {
        present = 0;
        for packet in packets {
            if format != "JPEG" && packet.kind == JPEG_XMP_BLOCK &&
               invalid_xmp_copy_trailer(data[packet.start..packet.end]) {
                invalid_xmp = true;
                continue;
            }
            accepted.push(packet);
            present |= packet.kind;
        }
    }
    if present > 0 { png_groups = if encode_png_copy(accepted[..], data[..], png) { present } else { -1 }; }
    else { png_groups = present; }
    if present > 0 { webp_groups = encode_webp_copy(accepted[..], data[..], webp); }
    else { webp_groups = present; }
    if format == "JPEG" {
        jpeg_groups = copy_jpeg_blocks(reader, wanted, jpeg);
        jpeg_format_error = jpeg_groups < 0;
    } else if present > 0 {
        jpeg_groups = if encode_jpeg_copy(accepted[..], data[..], jpeg) { present } else { -1 };
    } else { jpeg_groups = present; }
}

fn write_webp_packet_copy(path: const u8[:], reader: Reader, copy: PacketCopy,
                          overwrite: bool, keep_time: bool) -> i32 {
    if copy.webp_groups == 0 { return 2; }
    if copy.webp_groups < 0 || copy.webp.len == 0 { return -1; }
    var head: u8[>..] = [];
    if !read_at(reader, 0, 12, head) || head[..4] != "RIFF" || head[8..12] != "WEBP" { return -1; }
    let end = 8 + uint32(head, 4, true);
    if end != reader.size || end < 12 { return -1; }
    var position = 12;
    var vp8x_flags = -1;
    var ranges: DeleteRange[>..] = [];
    var insert_at = end;
    var removed = 0;
    for index in MAX_RIFF_CHUNKS {
        if position == end { break; }
        var chunk_header: u8[>..] = [];
        if !read_at(reader, position, 8, chunk_header) { return -1; }
        let size = uint32(chunk_header, 4, true);
        let padded = size + (size & 1);
        let body = position + 8;
        if size < 0 || padded < size || !within(end, body, padded) { return -1; }
        if chunk_header[..4] == "VP8X" {
            var flags: u8[>..] = [];
            if position != 12 || size != 10 || vp8x_flags >= 0 || !read_at(reader, body, 1, flags) { return -1; }
            vp8x_flags = flags[0];
        }
        let kind = chunk_header[..4];
        let selected = (kind == "EXIF" && (copy.webp_groups & JPEG_EXIF_BLOCK) != 0) ||
                       (kind == "XMP " && (copy.webp_groups & JPEG_XMP_BLOCK) != 0) ||
                       (kind == "ICCP" && (copy.webp_groups & JPEG_ICC_BLOCK) != 0);
        if selected {
            if insert_at == end { insert_at = position; }
            ranges.push(DeleteRange { start: position, end: body + padded });
            removed += 8 + padded;
        }
        position = body + padded;
    }
    if position != end || vp8x_flags < 0 { return -1; }
    let flags = (vp8x_flags & ~((if (copy.webp_groups & JPEG_EXIF_BLOCK) != 0 { 8 } else { 0 }) |
                                 (if (copy.webp_groups & JPEG_XMP_BLOCK) != 0 { 4 } else { 0 }) |
                                 (if (copy.webp_groups & JPEG_ICC_BLOCK) != 0 { 32 } else { 0 }))) |
                 (if (copy.webp_groups & JPEG_EXIF_BLOCK) != 0 { 8 } else { 0 }) |
                 (if (copy.webp_groups & JPEG_XMP_BLOCK) != 0 { 4 } else { 0 }) |
                 (if (copy.webp_groups & JPEG_ICC_BLOCK) != 0 { 32 } else { 0 });
    let new_size = end - 8 - removed + copy.webp.len;
    if new_size < 4 || new_size > 0xffffffff { return -1; }
    var before: u8[>..] = [];
    var after: u8[>..] = [];
    append_webp_copy_size(before, uint32(head, 4, true));
    before.push(vp8x_flags as u8);
    append_webp_copy_size(after, new_size);
    after.push(flags as u8);
    let patches = [FilePatch { offset: 4, start: 0, length: 4 },
                   FilePatch { offset: 20, start: 4, length: 1 }];
    return exiftoose_edit_file(path, reader.fd, insert_at, copy.webp, ranges[..], patches[..],
                               before[..], after[..], overwrite, keep_time);
}
