import .reader;
import .iptc;
import .jpeg;
import .jpeg_blocks;
import .file_edit;

let IPTC_WRITE_MAX_DATASETS = 4096;

struct IptcEdit {
    record: i64,
    id: i64,
    value: const u8[:],
    delete: bool,
}

struct IptcWriteDataset {
    record: i64,
    id: i64,
    encoded_start: i64,
    encoded_end: i64,
    start: i64,
    end: i64,
}

struct PhotoshopResource {
    id: i64,
    start: i64,
    end: i64,
    data_start: i64,
    data_end: i64,
}

// Keep this registry aligned with the native IPTC reader. Dataset bytes are IIM
// bytes; text is emitted as UTF-8 after adding the IPTC coded-character-set marker.
fn iptc_write_tag(name: const u8[:]) -> IptcTag {
    if same_tag(name, "all") { return IptcTag { record: 0, id: 0, name: "all", form: IPTC_TEXT }; }
    if same_tag(name, "CodedCharacterSet") {
        let tag = IptcTag { record: 1, id: 90, name: "CodedCharacterSet", form: IPTC_TEXT };
        return if iptc_write_supported(tag) { tag }
               else { IptcTag { record: -1, id: -1, name: "", form: -1 } };
    }
    for tag in IPTC_TAGS {
        if same_tag(name, tag.name) {
            return if iptc_write_supported(tag) { tag }
                   else { IptcTag { record: -1, id: -1, name: "", form: -1 } };
        }
    }
    return IptcTag { record: -1, id: -1, name: "", form: -1 };
}

fn parse_iptc_assignment(arg: const u8[:]) -> IptcEdit {
    let invalid = IptcEdit { record: -1, id: -1, value: "", delete: false };
    if arg.len < 7 || arg[0] != '-' || arg[..6] != "-IPTC:" { return invalid; }
    let equals = byte_index(arg[6..], '=');
    if equals < 0 { return invalid; }
    let tag = iptc_write_tag(arg[6..6 + equals]);
    if tag.record < 0 { return invalid; }
    let value = arg[7 + equals..];
    return IptcEdit { record: tag.record, id: tag.id, value: value, delete: value.len == 0 };
}

fn iptc_append_dataset(out: u8[>..]&, record: i64, id: i64, value: const u8[:]) -> bool {
    if value.len > 32767 { return false; }
    out.push(0x1c);
    out.push(record as u8);
    out.push(id as u8);
    out.push((value.len >> 8) as u8);
    out.push(value.len as u8);
    out.append(value);
    return true;
}

fn iptc_cp1252_byte(codepoint: i64) -> i64 {
    if codepoint <= 0x7f || (codepoint >= 0xa0 && codepoint <= 0xff) { return codepoint; }
    for byte in 0x80..0xa0 {
        let mapped = [0x20ac, 0x81, 0x201a, 0x192, 0x201e, 0x2026, 0x2020, 0x2021,
                      0x2c6, 0x2030, 0x160, 0x2039, 0x152, 0x8d, 0x17d, 0x8f,
                      0x90, 0x2018, 0x2019, 0x201c, 0x201d, 0x2022, 0x2013, 0x2014,
                      0x2dc, 0x2122, 0x161, 0x203a, 0x153, 0x9d, 0x17e, 0x178];
        if mapped[byte - 0x80] == codepoint { return byte; }
    }
    return -1;
}

fn iptc_append_legacy_text(out: u8[>..]&, value: const u8[:], lossy: bool&) {
    var pos = 0;
    while pos < value.len {
        let width = utf8_length(value[pos..]);
        if width == 0 { out.push('?'); lossy = true; pos += 1; continue; }
        let first = value[pos] as i64;
        var codepoint = first;
        if width == 2 {
            codepoint = ((first & 0x1f) << 6) | ((value[pos + 1] as i64) & 0x3f);
        } else if width == 3 {
            codepoint = ((first & 0x0f) << 12) | (((value[pos + 1] as i64) & 0x3f) << 6) |
                        ((value[pos + 2] as i64) & 0x3f);
        } else if width == 4 {
            codepoint = ((first & 0x07) << 18) | (((value[pos + 1] as i64) & 0x3f) << 12) |
                        (((value[pos + 2] as i64) & 0x3f) << 6) | ((value[pos + 3] as i64) & 0x3f);
        }
        let byte = iptc_cp1252_byte(codepoint);
        if byte < 0 { out.push('?'); lossy = true; }
        else { out.push(byte as u8); }
        pos += width;
    }
}

fn iptc_format_value(tag: IptcTag, value: const u8[:], utf8: bool, out: u8[>..]&, lossy: bool&) -> bool {
    if tag.form == IPTC_DATE {
        if value.len == 10 && value[4] == ':' && value[7] == ':' {
            out.append(value[..4]); out.append(value[5..7]); out.append(value[8..10]);
        } else if value.len == 8 {
            out.append(value);
        } else { return false; }
    } else if tag.form == IPTC_TIME {
        if value.len == 8 && value[2] == ':' && value[5] == ':' {
            out.append(value[..2]); out.append(value[3..5]); out.append(value[6..8]);
        } else if value.len == 14 && value[2] == ':' && value[5] == ':' &&
                  (value[8] == '+' || value[8] == '-') && value[11] == ':' {
            out.append(value[..2]); out.append(value[3..5]); out.append(value[6..8]);
            out.push(value[8]); out.append(value[9..11]); out.append(value[12..14]);
        } else if value.len == 6 || value.len == 11 {
            out.append(value);
        } else { return false; }
    } else if tag.form == IPTC_NUMBER {
        if value.len == 0 || value.len > 2 { return false; }
        var number: i64 = 0;
        for c in value { if c < '0' || c > '9' { return false; } number = number * 10 + c - '0'; }
        out.push((number >> 8) as u8); out.push(number as u8);
    } else if tag.form == IPTC_BYTE {
        if value.len != 1 || value[0] < '0' || value[0] > '9' { return false; }
        out.push(value[0]);
    } else if tag.form == IPTC_CYCLE {
        if value.len == 1 && (value[0] == 'a' || value[0] == 'A' || value[0] == 'p' ||
                              value[0] == 'P' || value[0] == 'b' || value[0] == 'B') {
            out.append(value);
        } else if same_tag(value, "Morning") { out.push('a'); }
        else if same_tag(value, "Evening") { out.push('p'); }
        else if same_tag(value, "Both Morning and Evening") { out.push('b'); }
        else { return false; }
    } else if tag.form == IPTC_ENUM {
        if value.len == 2 && value[0] >= '0' && value[0] <= '9' && value[1] >= '0' && value[1] <= '9' {
            out.append(value);
        } else if same_tag(value, "Additional language") { out.append("01"); }
        else if same_tag(value, "Additional story") { out.append("02"); }
        else if same_tag(value, "Additional background") { out.append("03"); }
        else if same_tag(value, "Poisoned") { out.append("04"); }
        else if same_tag(value, "Object Kill") { out.append("01"); }
        else if same_tag(value, "Object Replace") { out.append("02"); }
        else if same_tag(value, "Object Append") { out.append("03"); }
        else if same_tag(value, "Object Reference") { out.append("04"); }
        else { return false; }
    } else {
        if tag.record == 1 && tag.id == 90 {
            if same_tag(value, "UTF8") || same_tag(value, "UTF-8") { out.append("\x1b%G"); }
            else if value.len == 0 { }
            else { return false; }
        } else {
            if utf8 { out.append(value); }
            else { iptc_append_legacy_text(out, value, lossy); }
        }
    }
    return true;
}

fn iptc_read_packet(data: const u8[:], datasets: IptcWriteDataset[>..]&) -> bool {
    var pos = 0;
    while pos < data.len {
        if datasets.len >= IPTC_WRITE_MAX_DATASETS || !within(data.len, pos, 5) || data[pos] != 0x1c {
            return false;
        }
        let encoded_start = pos;
        let record = data[pos + 1] as i64;
        let id = data[pos + 2] as i64;
        var size = uint16(data, pos + 3, false);
        pos += 5;
        if (size & 0x8000) != 0 {
            let n = size & 0x7fff;
            if n < 1 || n > 4 || !within(data.len, pos, n) { return false; }
            size = 0;
            for b in data[pos..pos + n] { size = (size << 8) | b; }
            pos += n;
        }
        if !within(data.len, pos, size) { return false; }
        datasets.push(IptcWriteDataset { record: record, id: id, encoded_start: encoded_start,
                                         encoded_end: pos + size, start: pos, end: pos + size });
        pos += size;
    }
    return true;
}

fn iptc_edit_tag(edit: IptcEdit) -> IptcTag {
    if edit.record == 1 && edit.id == 90 {
        return IptcTag { record: 1, id: 90, name: "CodedCharacterSet", form: IPTC_TEXT };
    }
    for tag in IPTC_TAGS { if tag.record == edit.record && tag.id == edit.id { return tag; } }
    return IptcTag { record: -1, id: -1, name: "", form: -1 };
}

fn append_iptc_edit_values(packet: u8[>..]&, edits: const IptcEdit[:], applied: bool[>..]&,
                           record: i64, id: i64, utf8: bool, lossy: bool&) -> bool {
    for index in edits.len {
        let edit = edits[index];
        if edit.record != record || edit.id != id || applied[index] { continue; }
        applied[index] = true;
        if edit.delete { continue; }
        let tag = iptc_edit_tag(edit);
        if tag.record < 0 { return false; }
        var encoded: u8[>..] = [];
        if !iptc_format_value(tag, edit.value, utf8, encoded, lossy) ||
           !iptc_append_dataset(packet, record, id, encoded[..]) { return false; }
    }
    return true;
}

fn has_unapplied_iptc_edit(edits: const IptcEdit[:], applied: const bool[:], record: i64, id: i64) -> bool {
    for index in edits.len { if edits[index].record == record && edits[index].id == id && !applied[index] { return true; } }
    return false;
}

fn charset_exists(datasets: const IptcWriteDataset[:]) -> bool {
    for dataset in datasets { if dataset.record == 1 && dataset.id == 90 { return true; } }
    return false;
}

fn append_iptc_edit(packet: u8[>..]&, datasets: const IptcWriteDataset[:], old_data: const u8[:],
                    edits: const IptcEdit[:], lossy: bool&) -> bool {
    var utf8 = false;
    var charset_touched = false;
    var record_version_touched = false;
    var old_version: u8[>..] = [];
    var has_envelope_version = false;
    for dataset in datasets { has_envelope_version = has_envelope_version || (dataset.record == 1 && dataset.id == 0); }
    for edit in edits { record_version_touched = record_version_touched || (edit.record == 2 && edit.id == 0); }
    for edit in edits {
        if edit.record == 1 && edit.id == 90 {
            charset_touched = true;
            utf8 = !edit.delete && (same_tag(edit.value, "UTF8") || same_tag(edit.value, "UTF-8"));
        }
    }
    if !charset_touched {
        for dataset in datasets {
            if dataset.record == 1 && dataset.id == 90 && old_data[dataset.start..dataset.end] == "\x1b%G" { utf8 = true; }
        }
    }
    var applied: bool[>..] = [];
    for edit in edits { applied.push(false); }
    if charset_touched && !charset_exists(datasets) {
        if !append_iptc_edit_values(packet, edits, applied, 1, 90, utf8, lossy) { return false; }
        if utf8 && !has_envelope_version {
            if !iptc_append_dataset(packet, 1, 0, "\x00\x04") { return false; }
            has_envelope_version = true;
        }
    }
    for dataset in datasets {
        let target = dataset.record == 1 && dataset.id == 90;
        if dataset.record == 2 && dataset.id == 0 {
            if !record_version_touched { old_version.append(old_data[dataset.encoded_start..dataset.encoded_end]); }
            continue;
        }
        if dataset.record == 1 && dataset.id == 0 {
            packet.append(old_data[dataset.encoded_start..dataset.encoded_end]);
            has_envelope_version = true;
            continue;
        }
        if target {
            if charset_touched {
                if !has_unapplied_iptc_edit(edits, applied[..], 1, 90) { continue; }
                if !append_iptc_edit_values(packet, edits, applied, 1, 90, utf8, lossy) { return false; }
            } else {
                packet.append(old_data[dataset.encoded_start..dataset.encoded_end]);
            }
            if utf8 && !has_envelope_version {
                if !iptc_append_dataset(packet, 1, 0, "\x00\x04") { return false; }
                has_envelope_version = true;
            }
            continue;
        }
        if has_unapplied_iptc_edit(edits, applied[..], dataset.record, dataset.id) {
            if !append_iptc_edit_values(packet, edits, applied, dataset.record, dataset.id, utf8, lossy) { return false; }
            continue;
        }
        var replaced = false;
        for edit in edits { replaced = replaced || (edit.record == dataset.record && edit.id == dataset.id); }
        if replaced { continue; }
        packet.append(old_data[dataset.encoded_start..dataset.encoded_end]);
    }
    for record in [1, 2] {
        for id in 1..256 {
            if (record == 1 && id == 90) ||
               has_unapplied_iptc_edit(edits, applied[..], record, id) {
                if !append_iptc_edit_values(packet, edits, applied, record, id, utf8, lossy) { return false; }
            }
        }
    }
    var version_edit: IptcEdit = IptcEdit { record: 2, id: 0, value: "", delete: false };
    for edit in edits { if edit.record == 2 && edit.id == 0 { version_edit = edit; } }
    if record_version_touched {
        if !version_edit.delete {
            var encoded: u8[>..] = [];
            if !iptc_format_value(IPTC_TAGS[0], version_edit.value, utf8, encoded, lossy) ||
               !iptc_append_dataset(packet, 2, 0, encoded[..]) { return false; }
        }
    } else if packet.len > 0 {
        if old_version.len > 0 { packet.append(old_version); }
        else if !iptc_append_dataset(packet, 2, 0, "\x00\x04") { return false; }
    }
    return true;
}

fn append_photoshop_resource(out: u8[>..]&, id: i64, name: const u8[:], value: const u8[:]) -> bool {
    if name.len > 255 || value.len > 0xffffffff { return false; }
    out.append("8BIM"); out.push(((id >> 8) & 255) as u8); out.push((id & 255) as u8);
    out.push(name.len as u8); out.append(name);
    if ((name.len + 1) & 1) != 0 { out.push(0); }
    out.push(((value.len >> 24) & 255) as u8); out.push(((value.len >> 16) & 255) as u8);
    out.push(((value.len >> 8) & 255) as u8); out.push((value.len & 255) as u8);
    out.append(value);
    if (value.len & 1) != 0 { out.push(0); }
    return true;
}

fn parse_photoshop_resources(data: const u8[:], resources: PhotoshopResource[>..]&) -> bool {
    if data.len < 14 || data[..14] != "Photoshop 3.0\x00" { return false; }
    var pos = 14;
    while pos < data.len {
        if resources.len >= 1024 || !within(data.len, pos, 7) || data[pos..pos + 4] != "8BIM" { return false; }
        let id = uint16(data, pos + 4, false);
        let name_length = data[pos + 6] as i64;
        let name_field = 1 + name_length;
        pos += 6 + name_field + (name_field & 1);
        if !within(data.len, pos, 4) { return false; }
        let size = uint32(data, pos, false);
        pos += 4;
        if size > data.len || !within(data.len, pos, size + (size & 1)) { return false; }
        resources.push(PhotoshopResource { id: id, start: pos - 10 - name_field - (name_field & 1),
                            end: pos + size + (size & 1), data_start: pos, data_end: pos + size });
        pos += size + (size & 1);
    }
    return pos == data.len;
}

fn emit_iptc_segment(out: u8[>..]&, photoshop: const u8[:]) -> bool {
    return emit_jpeg_segment(out, 0xed, "", photoshop);
}

fn write_jpeg_iptc_fields(path: const u8[:], reader: Reader, edits: const IptcEdit[:],
                          overwrite: bool, keep_time: bool) -> i32 {
    if edits.len == 0 { return 2; }
    var position = 2;
    var scan_start = -1;
    var app13: JpegSegment[>..] = [];
    var insertion = 2;
    var app0 = true;
    var saw_frame = false;
    for count in MAX_JPEG_MARKERS {
        var segment = JpegSegment { marker: 0, start: 0, body: 0, end: 0 };
        if !jpeg_segment(reader, position, segment) { return -1; }
        if segment.marker == 0xda {
            if !saw_frame || segment.end - segment.body < 4 { return -1; }
            scan_start = segment.start;
            break;
        }
        if segment.marker == 0xd9 { return -1; }
        if app0 && segment.marker == 0xe0 { insertion = segment.end; } else { app0 = false; }
        if segment.marker == 0xed { app13.push(segment); }
        if is_frame(segment.marker) { saw_frame = true; }
        position = segment.end;
    }
    if scan_start < 0 { return -1; }

    var packets: u8[>..] = [];
    var datasets: IptcWriteDataset[>..] = [];
    var resources: PhotoshopResource[>..] = [];
    var photoshop_count = 0;
    var first_target_segment = -1;
    var first_target_resource = -1;
    var segment_index = 0;
    for segment in app13 {
        var payload: u8[>..] = [];
        if !read_packet(reader, segment.body, segment.end - segment.body, payload) { return -1; }
        if payload.len < 14 || payload[..14] != "Photoshop 3.0\x00" { segment_index += 1; continue; }
        var local: PhotoshopResource[>..] = [];
        if !parse_photoshop_resources(payload[..], local) { return -1; }
        photoshop_count += 1;
        for resource in local {
            if resource.id == 0x0404 {
                if first_target_segment < 0 { first_target_segment = segment_index; first_target_resource = resource.start; }
                let data_start = resource.data_start;
                let amount = resource.data_end - data_start;
                if amount > MAX_JPEG_EDIT_BYTES - packets.len { return -1; }
                let dataset_start = datasets.len;
                if !iptc_read_packet(payload[data_start..resource.data_end], datasets) { return -1; }
                for i in dataset_start..datasets.len {
                    let current = datasets[i];
                    datasets[i] = IptcWriteDataset { record: current.record, id: current.id,
                        encoded_start: current.encoded_start + packets.len,
                        encoded_end: current.encoded_end + packets.len,
                        start: current.start + packets.len,
                        end: current.end + packets.len };
                }
                packets.append(payload[data_start..resource.data_end]);
            }
        }
        segment_index += 1;
    }
    var clear_iptc = false;
    for edit in edits { clear_iptc = clear_iptc || (edit.record == 0 && edit.id == 0 && edit.delete); }
    if clear_iptc { datasets = []; packets = []; }
    if photoshop_count > 0 && first_target_segment >= 0 {
        // Packet offsets above are absolute into a single concatenation; normalize by copying
        // each original IIM packet as a record sequence below through the combined packet buffer.
    }
    var new_iptc: u8[>..] = [];
    var lossy = false;
    if !append_iptc_edit(new_iptc, datasets[..], packets[..], edits, lossy) { return -1; }
    if new_iptc.len == 0 && first_target_segment < 0 { return 2; }

    var replacement: u8[>..] = [];
    var cursor = -1;
    var segment_index = 0;
    for segment in app13 {
        if segment_index == first_target_segment { cursor = segment.start; }
        if first_target_segment < 0 && segment_index == 0 { cursor = segment.start; }
        if cursor >= 0 && segment.start >= cursor { break; }
        segment_index += 1;
    }
    if cursor < 0 && first_target_segment < 0 { cursor = insertion; }
    if first_target_segment < 0 {
        var photoshop: u8[>..] = []; photoshop.append("Photoshop 3.0\x00");
        if new_iptc.len > 0 && !append_photoshop_resource(photoshop, 0x0404, "", new_iptc[..]) { return -1; }
        if !emit_iptc_segment(replacement, photoshop[..]) { return -1; }
    } else {
        // Rebuild every Photoshop APP13 in the contiguous edited span; all unrelated resources
        // are copied byte-for-byte, and exactly one IPTC resource is emitted.
        var first_start = app13[first_target_segment].start;
        var last_end = app13[first_target_segment].end;
        for segment in app13 { if segment.start >= first_start && segment.end > last_end { last_end = segment.end; } }
        var span: u8[>..] = [];
        if last_end - first_start > MAX_JPEG_EDIT_BYTES ||
           !read_jpeg_edit_bytes(reader, first_start, last_end - first_start, span) { return -1; }
        var emitted_iptc = false;
        // Iterate actual APP13 segments in order; gaps remain original byte-for-byte.
        var source_cursor = first_start;
        for segment in app13 {
            if segment.start < first_start || segment.end > last_end { continue; }
            replacement.append(span[source_cursor - first_start..segment.start - first_start]);
            var payload: u8[>..] = [];
            if !read_packet(reader, segment.body, segment.end - segment.body, payload) { return -1; }
            if payload.len >= 14 && payload[..14] == "Photoshop 3.0\x00" {
                var local: PhotoshopResource[>..] = [];
                if !parse_photoshop_resources(payload[..], local) { return -1; }
                var rebuilt: u8[>..] = []; rebuilt.append(payload[..14]);
                for resource in local {
                    if resource.id == 0x0404 {
                        if !emitted_iptc && new_iptc.len > 0 {
                            if !append_photoshop_resource(rebuilt, 0x0404, "", new_iptc[..]) { return -1; }
                            emitted_iptc = true;
                        }
                    } else { rebuilt.append(payload[resource.start..resource.end]); }
                }
                if !emitted_iptc && new_iptc.len > 0 && segment.start == first_start {
                    if !append_photoshop_resource(rebuilt, 0x0404, "", new_iptc[..]) { return -1; }
                    emitted_iptc = true;
                }
                if rebuilt.len == 14 && segment.start == first_start && new_iptc.len > 0 { return -1; }
                if rebuilt.len > 14 {
                    if !emit_iptc_segment(replacement, rebuilt[..]) { return -1; }
                }
            } else {
                replacement.append(span[segment.start - first_start..segment.end - first_start]);
            }
            source_cursor = segment.end;
        }
        replacement.append(span[source_cursor - first_start..]);
        cursor = first_start;
    }
    if first_target_segment < 0 {
        let status = exiftoose_splice(path, reader.fd, cursor, "", replacement[..], overwrite, keep_time);
        if status >= 0 && lossy { diagnostic("Warning: Some character(s) could not be encoded in Latin - ", path); }
        return status;
    }
    let remove = DeleteRange { start: cursor, end: app13[app13.len - 1].end };
    let status = exiftoose_edit_file(path, reader.fd, cursor, replacement[..], [remove], [], "", "", overwrite, keep_time);
    if status >= 0 && lossy { diagnostic("Warning: Some character(s) could not be encoded in Latin - ", path); }
    return status;
}
