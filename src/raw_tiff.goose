import .reader;
import .output;

let RAW_TAGS = ["DNGVersion", "DNGBackwardVersion", "UniqueCameraModel", "LocalizedCameraModel",
                "ActiveArea", "DefaultCropOrigin", "DefaultCropSize", "CFARepeatPatternDim",
                "CFAPattern2", "CFAPlaneColor", "CFALayout", "WhiteLevel",
                "PhotometricInterpretation", "Compression", "BitsPerSample"];

fn dng_plane_color(value: i64) -> const u8[:] {
    if value == 0 { return "Red"; }
    if value == 1 { return "Green"; }
    if value == 2 { return "Blue"; }
    if value == 3 { return "Cyan"; }
    if value == 4 { return "Magenta"; }
    if value == 5 { return "Yellow"; }
    if value == 6 { return "White"; }
    if value == 7 { return "Black"; }
    return "";
}

fn dng_cfa_layout(value: i64) -> const u8[:] {
    if value == 1 { return "Rectangular"; }
    if value == 2 { return "Even columns offset down 1/2 row"; }
    if value == 3 { return "Even columns offset up 1/2 row"; }
    if value == 4 { return "Even rows offset right 1/2 column"; }
    if value == 5 { return "Even rows offset left 1/2 column"; }
    return "";
}

fn filename_extension(path: const u8[:], ext: const u8[:]) -> bool {
    return path.len > ext.len + 1 && path[path.len - ext.len - 1] == '.' &&
           same_tag(path[path.len - ext.len..], ext);
}

fn vendor_start(name: const u8[:], vendor: const u8[:]) -> bool {
    return name.len >= vendor.len && same_tag(name[..vendor.len], vendor);
}

fn tiff_file_type(reader: Reader, head: const u8[:], path: const u8[:]) -> const u8[:] {
    // A few formats have reliable TIFF signatures which take precedence over
    // an otherwise misleading filename. GPR is the exception: ExifTool keeps
    // the GPR identity when its TIFF payload also contains DNG tags.
    if head.len >= 16 && head[8..12] == "CR\x02\x00" { return "CR2"; }
    if filename_extension(path, "GPR") { return "GPR"; }
    if head.len < 8 { return "TIFF"; }
    let little = head[..2] == "II";
    let first = uint32(head, 4, little);
    var size: u8[>..] = [];
    if first < 8 || !read_at(reader, first, 2, size) { return "TIFF"; }
    let entries = uint16(size, 0, little);
    if entries > 4096 { return "TIFF"; }
    var data: u8[>..] = [];
    if !read_at(reader, first + 2, entries * 12, data) { return "TIFF"; }
    var device: u8[>..] = [];
    for i in entries {
        let entry = data[i * 12..i * 12 + 12];
        let id = uint16(entry, 0, little);
        let kind = uint16(entry, 2, little);
        let count = uint32(entry, 4, little);
        if id == 0xc612 && kind == 1 && count == 4 { return "DNG"; }
        if id == 0x010f && kind == 2 && count > 0 && count <= 256 && device.len == 0 {
            if count <= 4 { device.append(entry[8..8 + count]); }
            else {
                let offset = uint32(entry, 8, little);
                if offset >= 8 { read_at(reader, offset, count, device); }
            }
        }
    }
    // ExifTool's TIFF-based RAW FileType is primarily selected by extension;
    // Make is not required for a recognized extension.
    let raw_extensions = ["ARW", "DCR", "DNG", "ERF", "FFF", "3FR", "IIQ", "KDC",
                          "MEF", "MOS", "NEF", "NRW", "PEF", "RW2", "SR2", "SRF", "SRW"];
    for extension in raw_extensions {
        if filename_extension(path, extension) { return extension; }
    }
    return "TIFF";
}

fn raw_tiff_mime(format: const u8[:]) -> const u8[:] {
    if format == "DNG" { return "image/x-adobe-dng"; }
    if format == "CR2" { return "image/x-canon-cr2"; }
    if format == "NEF" { return "image/x-nikon-nef"; }
    if format == "NRW" { return "image/x-nikon-nrw"; }
    if format == "ARW" { return "image/x-sony-arw"; }
    if format == "DCR" { return "image/x-kodak-dcr"; }
    if format == "ERF" { return "image/x-epson-erf"; }
    if format == "FFF" { return "image/x-hasselblad-fff"; }
    if format == "3FR" { return "image/x-hasselblad-3fr"; }
    if format == "IIQ" { return "image/x-raw"; }
    if format == "KDC" { return "image/x-kodak-kdc"; }
    if format == "MEF" { return "image/x-mamiya-mef"; }
    if format == "MOS" { return "image/x-raw"; }
    if format == "PEF" { return "image/x-pentax-pef"; }
    if format == "SR2" { return "image/x-sony-sr2"; }
    if format == "SRF" { return "image/x-sony-srf"; }
    if format == "SRW" { return "image/x-samsung-srw"; }
    if format == "GPR" { return "image/x-gopro-gpr"; }
    return "image/tiff";
}

fn tiff_number_label(id: i64, value: i64) -> const u8[:] {
    if id == 0x0103 {
        if value == 1 { return "Uncompressed"; }
        if value == 5 { return "LZW"; }
        if value == 6 { return "JPEG (old-style)"; }
        if value == 7 { return "JPEG"; }
        if value == 8 { return "Adobe Deflate"; }
        if value == 32773 { return "PackBits"; }
        if value == 34713 { return "Nikon NEF Compressed"; }
    } else if id == 0x0106 {
        if value == 0 { return "WhiteIsZero"; }
        if value == 1 { return "BlackIsZero"; }
        if value == 2 { return "RGB"; }
        if value == 3 { return "RGB Palette"; }
        if value == 6 { return "YCbCr"; }
        if value == 32803 { return "Color Filter Array"; }
        if value == 34892 { return "Linear Raw"; }
    }
    return "";
}

fn tiff_numeric_list(id: i64) -> const u8[:] {
    if id == 0x0102 { return "BitsPerSample"; }
    if id == 0x828d { return "CFARepeatPatternDim"; }
    if id == 0x828e { return "CFAPattern2"; }
    if id == 0xc61f { return "DefaultCropOrigin"; }
    if id == 0xc620 { return "DefaultCropSize"; }
    if id == 0xc68d { return "ActiveArea"; }
    return "";
}

fn emit_tiff_numeric(data: const u8[:], kind: i64, count: i64, little: bool,
                     group: const u8[:], tag: const u8[:], out: u8[>..]&, keys: EmittedTag[>..]&,
                     options: Options, tags: u8[:][:]) {
    let width = if kind == 1 { 1 } else if kind == 3 { 2 } else { 4 };
    if count == 1 {
        let value = if kind == 1 { data[0] } else if kind == 3 { uint16(data, 0, little) }
                    else { uint32(data, 0, little) };
        emit_tag(out, keys, options, tags, group, tag, value, "", true);
        return;
    }
    var text: u8[>..] = [];
    for i in count {
        if i > 0 { text.push(' '); }
        let offset = i * width;
        let value = if kind == 1 { data[offset] } else if kind == 3 { uint16(data, offset, little) }
                    else { uint32(data, offset, little) };
        text.append(str(value));
    }
    emit_tag(out, keys, options, tags, group, tag, 0, text, false);
}

fn raw_directory_group(group: const u8[:]) -> bool {
    let prefix = if group.len >= 6 && same_tag(group[..6], "SubIFD") { 6 }
                 else if group.len >= 3 && same_tag(group[..3], "IFD") { 3 } else { -1 };
    if prefix < 0 || group.len - prefix > 2 { return false; }
    for c in group[prefix..] { if c < '0' || c > '9' { return false; } }
    return true;
}
