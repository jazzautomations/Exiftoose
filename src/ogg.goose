import math;
import .reader;
import .output;
import .flac;

let OGG_TAGS = ["OpusVersion", "AudioChannels", "SampleRate", "OutputGain", "VorbisVersion",
                "MaximumBitrate", "NominalBitrate", "MinimumBitrate"];

fn ogg_header(packet: const u8[:], opus: bool&, nominal: i64&, out: u8[>..]&,
              keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    if packet.len >= 19 && packet[..8] == "OpusHead" {
        if packet[9] == 0 || (packet[8] & 0xf0) != 0 { return false; }
        opus = true;
        let group = "Opus";
        emit_tag(out, keys, options, tags, group, "OpusVersion", packet[8], "", true);
        emit_tag(out, keys, options, tags, group, "AudioChannels", packet[9], "", true);
        emit_tag(out, keys, options, tags, group, "SampleRate", uint32(packet, 12, true), "", true);
        let raw = uint16(packet, 16, true);
        let gain = if raw >= 0x8000 { raw - 0x10000 } else { raw };
        emit_decimal(out, keys, options, tags, group, "OutputGain", pow(10.0, gain / 5120.0), 15, false);
        return true;
    }
    if packet.len < 30 || packet[..7] != "\x01vorbis" || packet[11] == 0 ||
       (packet[29] & 1) == 0 { return false; }
    let rate = uint32(packet, 12, true);
    if rate == 0 { return false; }
    let group = "Vorbis";
    emit_tag(out, keys, options, tags, group, "VorbisVersion", uint32(packet, 7, true), "", true);
    emit_tag(out, keys, options, tags, group, "AudioChannels", packet[11], "", true);
    emit_tag(out, keys, options, tags, group, "SampleRate", rate, "", true);
    for name, i in ["MaximumBitrate", "NominalBitrate", "MinimumBitrate"] {
        let bps = uint32(packet, 16 + 4 * i, true);
        if bps == 0 || bps >= 0x80000000 { continue; }
        if i == 1 { nominal = bps; }
        let rate_text = str(decimal(bps / 1000.0, 3, false), " kbps");
        emit_tag(out, keys, options, tags, group, name, bps, rate_text, options.numeric);
    }
    return true;
}

fn vorbis_comment_name(key: const u8[:], out: u8[>..]&) -> bool {
    if key.len == 0 || key.len > 128 { return false; }
    var capitalize = true;
    for c in key {
        if c >= 'A' && c <= 'Z' {
            out.push(if capitalize { c } else { c + 32 });
            capitalize = false;
        } else if c >= 'a' && c <= 'z' {
            out.push(if capitalize { c - 32 } else { c });
            capitalize = false;
        } else if c >= '0' && c <= '9' {
            out.push(c);
            capitalize = false;
        } else if c == '-' {
            out.push(c);
            capitalize = false;
        } else if c == '_' || c == ' ' || c == '.' {
            capitalize = true;
        } else { return false; }
    }
    return out.len > 0;
}

fn ogg_custom_comments(data: const u8[:], out: u8[>..]&, keys: EmittedTag[>..]&,
                       options: Options, tags: u8[:][:]) -> bool {
    if data.len < 8 { return false; }
    let vendor_len = uint32(data, 0, true);
    if !within(data.len, 4, vendor_len + 4) { return false; }
    let count_offset = 4 + vendor_len;
    if !within(data.len, count_offset, 4) { return false; }
    let count = uint32(data, count_offset, true);
    if count > 4096 { return false; }
    var pos = count_offset + 4;
    for index in count {
        if !within(data.len, pos, 4) { return false; }
        let length = uint32(data, pos, true);
        pos += 4;
        if !within(data.len, pos, length) { return false; }
        let field = data[pos..pos + length];
        let equals = byte_index(field, '=');
        if equals > 0 {
            var known = false;
            for descriptor in VORBIS_FIELDS { if same_tag(field[..equals], descriptor.key) { known = true; break; } }
            if !known {
                var name: u8[>..] = [];
                if vorbis_comment_name(field[..equals], name) {
                    var value: u8[>..] = [];
                    append_utf8(value, field[equals + 1..]);
                    emit_tag(out, keys, options, tags, "Vorbis", name, 0, value, false);
                }
            }
        }
        pos += length;
    }
    return pos == data.len;
}

fn ogg_comments(packet: const u8[:], opus: bool, out: u8[>..]&, keys: EmittedTag[>..]&,
                options: Options, tags: u8[:][:]) -> bool {
    if opus {
        return packet.len >= 8 && packet[..8] == "OpusTags" &&
               read_vorbis(packet[8..], out, keys, options, tags, true);
    }
    return packet.len >= 8 && packet[..7] == "\x03vorbis" && (packet[packet.len - 1] & 1) == 1 &&
           read_vorbis(packet[7..packet.len - 1], out, keys, options, tags, true);
}

fn read_ogg(reader: Reader, opus: bool&, out: u8[>..]&, keys: EmittedTag[>..]&,
             options: Options, tags: u8[:][:]) -> bool {
    var pos = 0;
    var serial = -1;
    var sequence = 0;
    var incomplete = false;
    var packet_index = 0;
    var start = 0;
    var nominal = 0;
    var buffer: u8[>..] = [];
    for page_index in 256 {
        var header: u8[>..] = [];
        if !read_at(reader, pos, 27, header) || header[..4] != "OggS" ||
           header[4] != 0 || (header[5] & 0xf8) != 0 { return false; }
        pos += 27;
        let page_serial = uint32(header, 14, true);
        let page_sequence = uint32(header, 18, true);
        let segments = header[26] as i64;
        var lacing: u8[>..] = [];
        if !read_at(reader, pos, segments, lacing) { return false; }
        pos += segments;
        var length = 0;
        for n in lacing { length += n; }
        if !within(reader.size, pos, length) { return false; }
        if serial < 0 {
            if (header[5] & 2) == 0 { return false; }
            serial = page_serial;
            sequence = page_sequence;
        }
        if serial != page_serial {
            pos += length;
            continue;
        }
        if page_sequence != sequence || (((header[5] & 1) != 0) != incomplete) { return false; }
        sequence = (sequence + 1) & 0xffffffff;
        for n in lacing {
            if n > MAX_METADATA_PACKET - buffer.len || !read_at(reader, pos, n, buffer) { return false; }
            pos += n;
            incomplete = n == 255;
            if incomplete { continue; }
            let packet = buffer[start..];
            if packet_index == 0 {
                if !ogg_header(packet, opus, nominal, out, keys, options, tags) { return false; }
                start = buffer.len;
                packet_index += 1;
            } else {
                if !ogg_comments(packet, opus, out, keys, options, tags) { return false; }
                emit_approx_duration(out, keys, options, tags, reader.size, nominal);
                return true;
            }
        }
    }
    return false;
}
