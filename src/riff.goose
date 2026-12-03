import .reader;
import .output;
import .tiff;
import .xmp;
import .icc;

let MAX_RIFF_CHUNKS = 32768;
let RIFF_TAGS = ["VP8Version", "HorizontalScale", "VerticalScale", "WebP_Flags",
                 "Encoding", "NumChannels", "SampleRate", "AvgBytesPerSec", "BitsPerSample",
                 "Duration"];

struct RiffState {
    extended: bool,
    image: bool,
    audio: bool,
    data: bool,
    bytes_per_sec: i64,
}

fn uint24_le(bytes: const u8[:], offset: i64) -> i64 {
    return uint16(bytes, offset, true) | ((bytes[offset + 2] as i64) << 16);
}

fn webp_flags(flags: i64) -> u8[>..] {
    var result: u8[>..] = [];
    let names = ["", "Animation", "XMP", "EXIF", "Alpha", "ICC Profile"];
    for name, bit in names {
        if name.len > 0 && (flags & (1 << bit)) != 0 {
            if result.len > 0 { result.append(", "); }
            result.append(name);
        }
    }
    if result.len == 0 { result.append("(none)"); }
    return result;
}

fn emit_webp_size(out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:],
                  width: i64, height: i64) {
    emit_tag(out, keys, options, tags, "RIFF", "ImageWidth", width, "", true);
    emit_tag(out, keys, options, tags, "RIFF", "ImageHeight", height, "", true);
}

fn read_webp_chunk(kind: const u8[:], chunk: Reader, state: RiffState&,
                   out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:],
                   orientation: OrientationField&) -> bool {
    if kind == "VP8X" {
        var header: u8[>..] = [];
        if state.extended || chunk.size != 10 || !read_at(chunk, 0, 10, header) { return false; }
        state.extended = true;
        let flags = header[0] as i64;
        emit_tag(out, keys, options, tags, "RIFF", "WebP_Flags", flags, webp_flags(flags), options.numeric);
        emit_webp_size(out, keys, options, tags, 1 + uint24_le(header, 4), 1 + uint24_le(header, 7));
    } else if kind == "VP8 " {
        var header: u8[>..] = [];
        if !read_at(chunk, 0, 10, header) || (header[0] & 1) != 0 ||
           header[3..6] != "\x9d\x01\x2a" { return false; }
        state.image = true;
        if !state.extended {
            let width = uint16(header, 6, true);
            let height = uint16(header, 8, true);
            let version = (header[0] >> 1) & 7;
            let names = ["0 (bicubic reconstruction, normal loop)", "1 (bilinear reconstruction, simple loop)",
                         "2 (bilinear reconstruction, no loop)", "3 (no reconstruction, no loop)"];
            let name = if version < names.len { names[version] } else { "" };
            emit_tag(out, keys, options, tags, "RIFF", "VP8Version", version, name,
                     options.numeric || name.len == 0);
            emit_webp_size(out, keys, options, tags, width & 0x3fff, height & 0x3fff);
            emit_tag(out, keys, options, tags, "RIFF", "HorizontalScale", width >> 14, "", true);
            emit_tag(out, keys, options, tags, "RIFF", "VerticalScale", height >> 14, "", true);
        }
    } else if kind == "VP8L" {
        var header: u8[>..] = [];
        if !read_at(chunk, 0, 5, header) || header[0] != 0x2f { return false; }
        let flags = uint32(header, 1, true);
        if flags >> 29 != 0 { return false; }
        state.image = true;
        if !state.extended {
            emit_webp_size(out, keys, options, tags, 1 + (flags & 0x3fff), 1 + ((flags >> 14) & 0x3fff));
        }
    } else if kind == "ANMF" {
        if !state.extended || chunk.size < 16 { return false; }
        state.image = true;
    } else if kind == "EXIF" {
        var head: u8[>..] = [];
        if !read_at(chunk, 0, min(chunk.size, 6), head) { return false; }
        let prefix = if head == "Exif\x00\x00" { 6 } else { 0 };
        let tiff = Reader { fd: chunk.fd, start: chunk.start + prefix, size: chunk.size - prefix };
        return emit_file_packet(tiff, 0, tiff.size, out, keys, options, tags, "EXIF", "EXIF") &&
               read_tiff(tiff, out, keys, options, tags, orientation, "RIFF");
    } else if kind == "ICCP" {
        var profile: u8[>..] = [];
        return read_packet(chunk, 0, chunk.size, profile) && read_icc(profile, out, keys, options, tags);
    } else if kind == "XMP " {
        var packet: u8[>..] = [];
        return read_packet(chunk, 0, chunk.size, packet) && read_xmp(packet, out, keys, options, tags);
    }
    return true;
}

struct RiffInfoTag {
    id: const u8[:],
    name: const u8[:],
}

let RIFF_INFO = [
    RiffInfoTag { id: "INAM", name: "Title" },
    RiffInfoTag { id: "IART", name: "Artist" },
    RiffInfoTag { id: "ICMT", name: "Comment" },
    RiffInfoTag { id: "ISFT", name: "Software" },
    RiffInfoTag { id: "ICOP", name: "Copyright" },
    RiffInfoTag { id: "ICRD", name: "DateCreated" },
    RiffInfoTag { id: "IPRD", name: "Product" },
    RiffInfoTag { id: "IGNR", name: "Genre" },
    RiffInfoTag { id: "ITRK", name: "TrackNumber" },
];

fn read_riff_info(reader: Reader, out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    var position = 4;
    for index in MAX_RIFF_CHUNKS {
        if position == reader.size { return true; }
        var header: u8[>..] = [];
        if !read_at(reader, position, 8, header) { return false; }
        let size = uint32(header, 4, true);
        let padded = size + (size & 1);
        if !within(reader.size, position + 8, padded) { return false; }
        for field in RIFF_INFO {
            if field.id != header[..4] { continue; }
            var bytes: u8[>..] = [];
            if !read_packet(reader, position + 8, size, bytes) { return false; }
            let nul = byte_index(bytes, 0);
            var text: u8[>..] = [];
            append_utf8(text, bytes[..if nul < 0 { bytes.len } else { nul }]);
            emit_tag(out, keys, options, tags, "RIFF", field.name, 0, text, false);
            break;
        }
        position += 8 + padded;
    }
    return false;
}

fn read_wave_chunk(kind: const u8[:], chunk: Reader, state: RiffState&,
                   out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    if kind == "fmt " {
        var header: u8[>..] = [];
        if state.audio || !read_at(chunk, 0, 16, header) { return false; }
        let encoding = uint16(header, 0, true);
        let channels = uint16(header, 2, true);
        let rate = uint32(header, 4, true);
        let byte_rate = uint32(header, 8, true);
        let bits = uint16(header, 14, true);
        if channels == 0 || rate == 0 { return false; }
        state.audio = true;
        state.bytes_per_sec = byte_rate;
        let label = if encoding == 1 { "Microsoft PCM" }
                    else if encoding == 3 { "Microsoft IEEE Float" } else { "" };
        emit_tag(out, keys, options, tags, "RIFF", "Encoding", encoding, label, options.numeric || label.len == 0);
        emit_tag(out, keys, options, tags, "RIFF", "NumChannels", channels, "", true);
        emit_tag(out, keys, options, tags, "RIFF", "SampleRate", rate, "", true);
        emit_tag(out, keys, options, tags, "RIFF", "AvgBytesPerSec", byte_rate, "", true);
        emit_tag(out, keys, options, tags, "RIFF", "BitsPerSample", bits, "", true);
    } else if kind == "data" {
        state.data = true;
    } else if kind == "LIST" {
        var head: u8[>..] = [];
        if !read_at(chunk, 0, 4, head) { return false; }
        if head == "INFO" { return read_riff_info(chunk, out, keys, options, tags); }
    } else if kind == "_PMX" {
        var packet: u8[>..] = [];
        return read_packet(chunk, 0, chunk.size, packet) && read_xmp(packet, out, keys, options, tags);
    }
    return true;
}

fn read_riff(reader: Reader, webp: bool, out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
             tags: u8[:][:], orientation: OrientationField&, extended: bool&) -> bool {
    var head: u8[>..] = [];
    if !read_at(reader, 0, 12, head) { return false; }
    let end = 8 + uint32(head, 4, true);
    if end < 12 || end > reader.size { return false; }
    let stream = Reader { fd: reader.fd, start: reader.start, size: end };
    var position = 12;
    var state = RiffState { extended: false, image: false, audio: false, data: false, bytes_per_sec: 0 };
    for index in MAX_RIFF_CHUNKS {
        if position == end { break; }
        var header: u8[>..] = [];
        if !read_at(stream, position, 8, header) { return false; }
        let size = uint32(header, 4, true);
        let padded = size + (size & 1);
        let start = position + 8;
        if !within(end, start, padded) { return false; }
        let chunk = Reader { fd: stream.fd, start: stream.start + start, size: size };
        let kind = header[..4];
        let ok = if webp { read_webp_chunk(kind, chunk, state, out, keys, options, tags, orientation) }
                 else { read_wave_chunk(kind, chunk, state, out, keys, options, tags) };
        if !ok { return false; }
        position = start + padded;
    }
    if position != end { return false; }
    if webp {
        extended = state.extended;
        return state.image;
    }
    if !state.audio || !state.data { return false; }
    if options.composites && state.bytes_per_sec > 0 {
        let duration = (reader.size as f64) / state.bytes_per_sec;
        if options.numeric {
            emit_decimal(out, keys, options, tags, "Composite", "Duration", duration, 15, false);
        } else {
            let formatted = if duration < 30.0 { str(decimal(duration, 2, true), " s") }
                            else { clock_duration(duration) };
            emit_tag(out, keys, options, tags, "Composite", "Duration", 0, formatted, false);
        }
    }
    return true;
}
