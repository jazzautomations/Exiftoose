import .reader;
import .output;
import .tiff;
import .png_text;
import .icc;

let MAX_PNG_CHUNKS = 8192;
let PNG_COLORS = ["Grayscale", "", "RGB", "Palette", "Grayscale with Alpha", "", "RGB with Alpha"];

fn valid_bit_depth(color: i64, depth: i64) -> bool {
    if depth == 8 { return true; }
    if depth == 16 { return color != 3; }
    return (color == 0 || color == 3) && (depth == 1 || depth == 2 || depth == 4);
}

fn valid_png_header(header: const u8[:]) -> bool {
    let width = uint32(header, 8, false);
    let height = uint32(header, 12, false);
    let depth = header[16] as i64;
    let color = header[17] as i64;
    return width > 0 && height > 0 && width <= 0x7fffffff && height <= 0x7fffffff &&
           color < PNG_COLORS.len && PNG_COLORS[color].len > 0 && valid_bit_depth(color, depth) &&
           header[18] == 0 && header[19] == 0 && header[20] <= 1;
}

fn read_png(reader: Reader, out: u8[>..]&, keys: EmittedTag[>..]&,
            options: Options, tags: u8[:][:], orientation: OrientationField&) -> bool {
    var header: u8[>..] = [];
    if !read_at(reader, 8, 25, header) || uint32(header, 0, false) != 13 ||
       header[4..8] != "IHDR" || !valid_png_header(header) { return false; }

    let width = uint32(header, 8, false);
    let height = uint32(header, 12, false);
    let depth = header[16] as i64;
    let color = header[17] as i64;
    emit_tag(out, keys, options, tags, "PNG", "ImageWidth", width, "", true);
    emit_tag(out, keys, options, tags, "PNG", "ImageHeight", height, "", true);
    emit_tag(out, keys, options, tags, "PNG", "BitDepth", depth, "", true);
    emit_tag(out, keys, options, tags, "PNG", "ColorType", color, PNG_COLORS[color], options.numeric);

    let interlace = if header[20] == 0 { "Noninterlaced" } else { "Adam7 Interlace" };
    emit_tag(out, keys, options, tags, "PNG", "Compression", 0, "Deflate/Inflate", options.numeric);
    emit_tag(out, keys, options, tags, "PNG", "Filter", 0, "Adaptive", options.numeric);
    emit_tag(out, keys, options, tags, "PNG", "Interlace", header[20], interlace, options.numeric);

    var pos = 33;
    var saw_data = false;
    var saw_exif = false;
    for chunk_index in MAX_PNG_CHUNKS {
        var chunk: u8[>..] = [];
        if !read_at(reader, pos, 8, chunk) { return false; }
        let size = uint32(chunk, 0, false);
        if size > 0x7fffffff || !within(reader.size, pos, 12 + size) { return false; }
        let kind = chunk[4..8];
        if kind == "IEND" { return size == 0 && saw_data; }
        if kind == "IHDR" { return false; }
        if kind == "IDAT" { saw_data = true; }
        if kind == "eXIf" {
            if saw_exif { return false; }
            saw_exif = true;
            let tiff = Reader { fd: reader.fd, start: reader.start + pos + 8, size: size };
            if !emit_file_packet(tiff, 0, size, out, keys, options, tags, "EXIF", "EXIF") { return false; }
            if !read_tiff(tiff, out, keys, options, tags, orientation, "PNG") { return false; }
        }
        if kind == "tEXt" || kind == "zTXt" || kind == "iTXt" {
            var text: u8[>..] = [];
            if !read_packet(reader, pos + 8, size, text) ||
               !read_png_text(kind, text, out, keys, options, tags) { return false; }
        } else if kind == "iCCP" {
            var chunk_data: u8[>..] = [];
            if !read_packet(reader, pos + 8, size, chunk_data) { return false; }
            let sep = byte_index(chunk_data, 0);
            if sep < 1 || sep > 79 || sep + 2 >= chunk_data.len || chunk_data[sep + 1] != 0 { return false; }
            var name: u8[>..] = [];
            for c in chunk_data[..sep] { push_utf8(name, c); }
            emit_tag(out, keys, options, tags, "PNG", "ProfileName", 0, name, false);
            var profile: u8[>..] = [];
            if !exiftoose_inflate_metadata(chunk_data[sep + 2..], profile) ||
               !read_icc(profile, out, keys, options, tags) { return false; }
        } else if kind == "pHYs" {
            var density: u8[>..] = [];
            if size != 9 || !read_at(reader, pos + 8, size, density) || density[8] > 1 { return false; }
            emit_tag(out, keys, options, tags, "PNG-pHYs", "PixelsPerUnitX", uint32(density, 0, false), "", true);
            emit_tag(out, keys, options, tags, "PNG-pHYs", "PixelsPerUnitY", uint32(density, 4, false), "", true);
            let unit = if density[8] == 1 { "meters" } else { "Unknown" };
            emit_tag(out, keys, options, tags, "PNG-pHYs", "PixelUnits", density[8], unit, options.numeric);
        } else if kind == "tIME" {
            var time: u8[>..] = [];
            if size != 7 || !read_at(reader, pos + 8, size, time) { return false; }
            emit_tag(out, keys, options, tags, "PNG", "ModifyDate", 0, png_time(time), false);
        }
        pos += 12 + size;
    }
    return false;
}
