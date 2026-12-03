import json;
import .reader;
import .output;

let MP3_TAGS = ["MPEGAudioVersion", "AudioLayer", "AudioBitrate", "SampleRate", "ChannelMode",
                "Title", "Artist", "Album", "Track", "RecordingTime", "Year",
                "EncoderSettings", "UserDefinedText", "Comment", "Genre", "Composer", "Band",
                "Picture", "PictureType", "PictureMIMEType", "PictureDescription"];

fn synchsafe(data: const u8[:], at: i64) -> i64 {
    if !within(data.len, at, 4) { return -1; }
    var size = 0;
    for c in data[at..at + 4] {
        if c >= 128 { return -1; }
        size = (size << 7) | c;
    }
    return size;
}

fn strip_unsync(out: u8[>..]&, data: const u8[:]) {
    var skip = false;
    for c in data {
        if !(skip && c == 0) { out.push(c); }
        skip = c == 0xff;
    }
}

fn frame_name(code: const u8[:]) -> const u8[:] {
    if code == "TIT2" || code == "TT2" { return "Title"; }
    if code == "TPE1" || code == "TP1" { return "Artist"; }
    if code == "TPE2" || code == "TP2" { return "Band"; }
    if code == "TALB" || code == "TAL" { return "Album"; }
    if code == "TRCK" || code == "TRK" { return "Track"; }
    if code == "TDRC" { return "RecordingTime"; }
    if code == "TYER" || code == "TYE" { return "Year"; }
    if code == "TSSE" || code == "TSS" { return "EncoderSettings"; }
    if code == "TXXX" || code == "TXX" { return "UserDefinedText"; }
    if code == "COMM" || code == "COM" { return "Comment"; }
    if code == "TCON" || code == "TCO" { return "Genre"; }
    if code == "TCOM" || code == "TCM" { return "Composer"; }
    return "";
}

fn id3_text_end(data: const u8[:], enc: u8) -> i64 {
    if enc == 0 || enc == 3 {
        let nul = byte_index(data, 0);
        return if nul >= 0 { nul } else { data.len };
    }
    for index in data.len / 2 {
        if data[index * 2] == 0 && data[index * 2 + 1] == 0 { return index * 2; }
    }
    return data.len;
}

fn append_id3_text(out: u8[>..]&, data: const u8[:], enc: u8, default_little: bool) -> bool {
    let end = id3_text_end(data, enc);
    let value = data[..end];
    if enc == 0 {
        for c in value { push_utf8(out, c); }
    } else if enc == 3 {
        append_utf8(out, value);
    } else if enc == 1 || enc == 2 {
        if enc == 1 && value.len >= 2 {
            if value[..2] == "\xff\xfe" { return append_utf16(value[2..], true, out); }
            if value[..2] == "\xfe\xff" { return append_utf16(value[2..], false, out); }
        }
        return append_utf16(value, enc == 1 && default_little, out);
    } else {
        return false;
    }
    return true;
}

fn emit_id3_text(data: const u8[:], group: const u8[:], name: const u8[:],
                  out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    if data.len == 0 { return true; }
    let enc = data[0];
    var text: u8[>..] = [];
    if name == "UserDefinedText" || name == "Comment" {
        let offset = if name == "Comment" { 4 } else { 1 };
        if offset > data.len { return false; }
        let value = data[offset..];
        let end = id3_text_end(value, enc);
        let sep_width = if enc == 1 || enc == 2 { 2 } else { 1 };
        if !within(value.len, end, sep_width) { return false; }
        let little = enc == 1 && value.len >= 2 && value[..2] == "\xff\xfe";
        var description: u8[>..] = [];
        if !append_id3_text(description, value[..end], enc, little) { return false; }
        if description.len > 0 { text.append(str("(", description, ") ")); }
        if !append_id3_text(text, value[end + sep_width..], enc, little) { return false; }
    } else if !append_id3_text(text, data[1..], enc, false) {
        return false;
    }
    if start_tag(out, keys, options, tags, group, name) {
        if options.json && !number_text(text) { json::format_string(out, text); }
        else { out.append(text); }
    }
    return true;
}

fn emit_id3_picture(data: const u8[:], version: u8, group: const u8[:], out: u8[>..]&,
                    keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    if data.len < 5 { return false; }
    let enc = data[0];
    if enc > 3 { return false; }
    var pos = 1;
    var mime: u8[>..] = [];
    if version == 2 {
        if !within(data.len, pos, 4) { return false; }
        let format = data[pos..pos + 3];
        if format == "JPG" { mime.append("image/jpeg"); }
        else if format == "PNG" { mime.append("image/png"); }
        else { mime.append(str("image/", format)); }
        pos += 3;
    } else {
        let end = byte_index(data[pos..], 0);
        if end < 0 || end == 0 { return false; }
        mime.append(data[pos..pos + end]);
        pos += end + 1;
    }
    if !within(data.len, pos, 1) { return false; }
    let kind = data[pos];
    pos += 1;
    let description = data[pos..];
    let end = id3_text_end(description, enc);
    let width = if enc == 1 || enc == 2 { 2 } else { 1 };
    if !within(description.len, end, width) { return false; }
    let little = enc == 1 && description.len >= 2 && description[..2] == "\xff\xfe";
    var text: u8[>..] = [];
    if !append_id3_text(text, description[..end], enc, little) { return false; }
    let labels = ["Other", "32x32 PNG Icon", "Other Icon", "Front Cover", "Back Cover", "Leaflet",
                  "Media", "Lead Artist", "Artist", "Conductor", "Band", "Composer", "Lyricist",
                  "Recording Location", "During Recording", "During Performance", "Movie Capture",
                  "Bright Colored Fish", "Illustration", "Band Logo", "Publisher Logo"];
    let label = if kind < labels.len { labels[kind] } else { "" };
    if options.numeric {
        emit_tag(out, keys, options, tags, group, "PictureType", kind, label, true);
    } else {
        let display: u8[>..] = if label.len == 0 { str("Unknown (", kind, ")") } else { label };
        emit_tag(out, keys, options, tags, group, "PictureType", kind, display, false);
    }
    if version != 2 { plain_bytes(out, keys, options, tags, group, "PictureMIMEType", mime); }
    plain_bytes(out, keys, options, tags, group, "PictureDescription", text);
    let image = description[end + width..];
    emit_packet(out, keys, options, tags, group, "Picture", image);
    return true;
}

fn read_id3_frames(bytes: const u8[:], version: u8, flags: u8, out: u8[>..]&,
                   keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    let group = if version == 2 { "ID3v2_2" } else if version == 3 { "ID3v2_3" } else { "ID3v2_4" };
    var pos = 0;
    if (flags & 0x40) != 0 {
        if version == 2 { return false; }
        if bytes.len < 4 { return false; }
        pos = if version == 3 { 4 + uint32(bytes, 0, false) } else { synchsafe(bytes, 0) };
        if pos < 4 || pos > bytes.len { return false; }
    }
    for index in 4096 {
        if pos == bytes.len || bytes[pos] == 0 { return true; }
        let header_size = if version == 2 { 6 } else { 10 };
        let id_size = if version == 2 { 3 } else { 4 };
        if !within(bytes.len, pos, header_size) { return false; }
        let code = bytes[pos..pos + id_size];
        let is_picture = code == "APIC" || code == "PIC";
        let name = frame_name(code);
        let size = if version == 2 {
                        ((bytes[pos + 3] as i64) << 16) | ((bytes[pos + 4] as i64) << 8) | bytes[pos + 5]
                    } else if version == 3 { uint32(bytes, pos + 4, false) }
                    else { synchsafe(bytes, pos + 4) };
        let settings = if version == 2 { 0 } else { bytes[pos + 9] };
        pos += header_size;
        if !within(bytes.len, pos, size) { return true; }
        let unsupported = if version == 2 { false } else if version == 3 { settings != 0 } else { (settings & 0xfd) != 0 };
        if (name.len > 0 || is_picture) && !unsupported {
            let frame = bytes[pos..pos + size];
            if is_picture {
                if !emit_id3_picture(frame, version, group, out, keys, options, tags) { return false; }
                pos += size;
                continue;
            }
            if version == 4 && ((flags & 0x80) != 0 || (settings & 2) != 0) {
                var data: u8[>..] = [];
                strip_unsync(data, frame);
                if !emit_id3_text(data, group, name, out, keys, options, tags) { return false; }
            } else if !emit_id3_text(frame, group, name, out, keys, options, tags) {
                return false;
            }
        }
        pos += size;
    }
    return false;
}

fn read_mp3(reader: Reader, out: u8[>..]&, keys: EmittedTag[>..]&,
             options: Options, tags: u8[:][:]) -> bool {
    var head: u8[>..] = [];
    if !read_at(reader, 0, min(reader.size, 10), head) { return false; }
    var audio = 0;
    if head.len >= 10 && head[..3] == "ID3" {
        let version = head[3];
        let flags = head[5];
        if version != 2 && version != 3 && version != 4 { return false; }
        let size = synchsafe(head, 6);
        var packet: u8[>..] = [];
        if !read_packet(reader, 10, size, packet) { return false; }
        if version <= 3 && (flags & 0x80) != 0 {
            var clean: u8[>..] = [];
            strip_unsync(clean, packet);
            if !read_id3_frames(clean, version, flags, out, keys, options, tags) { return false; }
        } else if !read_id3_frames(packet, version, flags, out, keys, options, tags) {
            return false;
        }
        audio = 10 + size;
        if version == 4 && (flags & 0x10) != 0 { audio += 10; }
    }
    if !within(reader.size, audio, 4) { return false; }
    var frame: u8[>..] = [];
    if !read_at(reader, audio, min(4096, reader.size - audio), frame) { return false; }
    var pos = 0;
    while pos < frame.len - 3 && !mpeg_layer_three(frame, pos) { pos += 1; }
    if !mpeg_layer_three(frame, pos) { return false; }
    let version = (frame[pos + 1] >> 3) & 3;
    let rate_index = (frame[pos + 2] >> 2) & 3;
    let rate_divisor = if version == 3 { 1 } else if version == 2 { 2 } else { 4 };
    let rate = [44100, 48000, 32000][rate_index] / rate_divisor;
    let index = frame[pos + 2] >> 4;
    let bitrate_v1 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320];
    let bitrate_other = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160];
    let kbps = if version == 3 { bitrate_v1[index] } else { bitrate_other[index] };
    let padding = (frame[pos + 2] >> 1) & 1;
    let samples = if version == 3 { 144 } else { 72 };
    let frame_size = samples * kbps * 1000 / rate + padding;
    if !within(reader.size, audio + pos, frame_size) { return false; }
    let mode = frame[pos + 3] >> 6;
    let modes = ["Stereo", "Joint Stereo", "Dual Channel", "Single Channel"];
    let group = "MPEG";
    if !options.numeric && version == 0 {
        emit_decimal(out, keys, options, tags, group, "MPEGAudioVersion", 2.5, 1, true);
    } else {
        emit_tag(out, keys, options, tags, group, "MPEGAudioVersion",
                 if options.numeric || version == 2 { version } else { 1 }, "", true);
    }
    emit_tag(out, keys, options, tags, group, "AudioLayer", if options.numeric { 1 } else { 3 }, "", true);
    emit_tag(out, keys, options, tags, group, "SampleRate", if options.numeric { rate_index } else { rate }, "", true);
    emit_tag(out, keys, options, tags, group, "AudioBitrate", kbps * 1000, str(kbps, " kbps"), options.numeric);
    emit_tag(out, keys, options, tags, group, "ChannelMode", mode, modes[mode], options.numeric);
    emit_approx_duration(out, keys, options, tags, reader.size - audio - pos, kbps * 1000);
    return true;
}
