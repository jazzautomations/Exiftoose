import .reader;
import .output;

let MAX_GIF_BLOCKS = 262144;

fn gif_blocks(reader: Reader, position: i64&, budget: i64&, collect: bool, payload: u8[>..]&) -> bool {
    while budget > 0 {
        budget -= 1;
        var length: u8[>..] = [];
        if !read_at(reader, position, 1, length) { return false; }
        position += 1;
        let bytes = length[0] as i64;
        if bytes == 0 { return true; }
        if !within(reader.size, position, bytes) { return false; }
        if collect && (bytes > MAX_METADATA_PACKET - payload.len ||
                       !read_at(reader, position, bytes, payload)) { return false; }
        position += bytes;
    }
    return false;
}

fn gif_duration(value: i64) -> u8[>..] {
    let seconds = (value as f64) / 100.0;
    return str(decimal(seconds, 10, false), " s");
}

fn read_gif(reader: Reader, out: u8[>..]&, keys: EmittedTag[>..]&,
            options: Options, tags: u8[:][:]) -> bool {
    var header: u8[>..] = [];
    if !read_at(reader, 0, 13, header) { return false; }
    let width = uint16(header, 6, true);
    let height = uint16(header, 8, true);
    if width == 0 || height == 0 { return false; }
    let packed = header[10];
    let map = (packed & 0x80) != 0;
    let bits = ((packed & 7) as i64) + 1;
    var position = 13;
    if map {
        let bytes = (1 << bits) * 3;
        if !within(reader.size, position, bytes) { return false; }
        position += bytes;
    }
    emit_tag(out, keys, options, tags, "GIF", "GIFVersion", 0, header[3..6], false);
    emit_tag(out, keys, options, tags, "GIF", "ImageWidth", width, "", true);
    emit_tag(out, keys, options, tags, "GIF", "ImageHeight", height, "", true);
    emit_tag(out, keys, options, tags, "GIF", "HasColorMap", if map { 1 } else { 0 },
             if map { "Yes" } else { "No" }, options.numeric);
    emit_tag(out, keys, options, tags, "GIF", "ColorResolutionDepth", ((packed >> 4) & 7) + 1, "", true);
    emit_tag(out, keys, options, tags, "GIF", "BitsPerPixel", bits, "", true);
    emit_tag(out, keys, options, tags, "GIF", "BackgroundColor", header[11], "", true);

    var budget = MAX_GIF_BLOCKS;
    var duration = 0;
    var delay = 0;
    var saw_image = false;
    while budget > 0 {
        budget -= 1;
        var introducer: u8[>..] = [];
        if !read_at(reader, position, 1, introducer) { return false; }
        position += 1;
        if introducer[0] == 0x3b {
            if duration > 0 {
                if options.numeric {
                    emit_decimal(out, keys, options, tags, "GIF", "Duration", duration / 100.0, 10, false);
                } else {
                    emit_tag(out, keys, options, tags, "GIF", "Duration", 0, gif_duration(duration), false);
                }
            }
            return saw_image;
        }
        if introducer[0] == 0x2c {
            var image: u8[>..] = [];
            if !read_at(reader, position, 9, image) { return false; }
            position += 9;
            if (image[8] & 0x80) != 0 { position += (2 << (image[8] & 7)) * 3; }
            if !within(reader.size, position, 1) { return false; }
            position += 1;
            var skipped: u8[>..] = [];
            if !gif_blocks(reader, position, budget, false, skipped) { return false; }
            saw_image = true;
            duration += delay;
            delay = 0;
            continue;
        }
        if introducer[0] != 0x21 { return false; }
        var label: u8[>..] = [];
        if !read_at(reader, position, 1, label) { return false; }
        position += 1;

        if label[0] == 0xf9 {
            var control: u8[>..] = [];
            if !read_at(reader, position, 6, control) || control[0] != 4 || control[5] != 0 { return false; }
            delay = uint16(control, 2, true);
            position += 6;
            continue;
        }
        var payload: u8[>..] = [];
        let collect = label[0] == 0xfe || label[0] == 0xff;
        if !gif_blocks(reader, position, budget, collect, payload) { return false; }
        if label[0] == 0xfe {
            var comment: u8[>..] = [];
            append_utf8(comment, payload);
            emit_tag(out, keys, options, tags, "File", "Comment", 0, comment, false);
        } else if label[0] == 0xff && payload.len == 14 &&
                  (payload[..11] == "NETSCAPE2.0" || payload[..11] == "ANIMEXTS1.0") && payload[11] == 1 {
            let loops = uint16(payload, 12, true);
            emit_tag(out, keys, options, tags, "GIF", "AnimationIterations", loops, "Infinite",
                     options.numeric || loops > 0);
        }
    }
    return false;
}
