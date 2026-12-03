import .reader;
import .output;
import .rational;
import .gps;
import .xmp;
import .icc;
import .raw_tiff;
import .makernotes;
import .panasonic_ifd;

let MAX_TIFF_DIRECTORIES = 64;
let MAX_TIFF_ENTRIES = 4096;
let MAX_TIFF_TEXT = 4096;

struct OrientationField {
    offset: i64,
    value: i64,
    little: bool,
    unique: bool,
}

fn no_orientation() -> OrientationField {
    return OrientationField { offset: -1, value: 0, little: false, unique: true };
}

struct Directory {
    offset: i64,
    group: const u8[:],
    ordinal: i64,
}

struct Tag {
    id: i64,
    name: const u8[:],
    text: bool,
    exif: bool,
}

let TIFF_TAGS = [
    Tag { id: 0x0100, name: "ImageWidth", text: false, exif: false },
    Tag { id: 0x0101, name: "ImageHeight", text: false, exif: false },
    Tag { id: 0x0103, name: "Compression", text: false, exif: false },
    Tag { id: 0x0106, name: "PhotometricInterpretation", text: false, exif: false },
    Tag { id: 0x010e, name: "ImageDescription", text: true, exif: false },
    Tag { id: 0x010f, name: "Make", text: true, exif: false },
    Tag { id: 0x0110, name: "Model", text: true, exif: false },
    Tag { id: 0x0112, name: "Orientation", text: false, exif: false },
    Tag { id: 0x0131, name: "Software", text: true, exif: false },
    Tag { id: 0x0132, name: "ModifyDate", text: true, exif: false },
    Tag { id: 0x013b, name: "Artist", text: true, exif: false },
    Tag { id: 0x8298, name: "Copyright", text: true, exif: false },
    Tag { id: 0xc614, name: "UniqueCameraModel", text: true, exif: false },
    Tag { id: 0xc615, name: "LocalizedCameraModel", text: true, exif: false },
    Tag { id: 0x8827, name: "ISO", text: false, exif: true },
    Tag { id: 0x9003, name: "DateTimeOriginal", text: true, exif: true },
    Tag { id: 0x9004, name: "CreateDate", text: true, exif: true },
    Tag { id: 0x9010, name: "OffsetTime", text: true, exif: true },
    Tag { id: 0x9011, name: "OffsetTimeOriginal", text: true, exif: true },
    Tag { id: 0x9012, name: "OffsetTimeDigitized", text: true, exif: true },
    Tag { id: 0x9290, name: "SubSecTime", text: true, exif: true },
    Tag { id: 0x9291, name: "SubSecTimeOriginal", text: true, exif: true },
    Tag { id: 0x9292, name: "SubSecTimeDigitized", text: true, exif: true },
    Tag { id: 0x8822, name: "ExposureProgram", text: false, exif: true },
    Tag { id: 0x9207, name: "MeteringMode", text: false, exif: true },
    Tag { id: 0x9209, name: "Flash", text: false, exif: true },
    Tag { id: 0x9208, name: "LightSource", text: false, exif: true },
    Tag { id: 0xa001, name: "ColorSpace", text: false, exif: true },
    Tag { id: 0xa210, name: "FocalPlaneResolutionUnit", text: false, exif: true },
    Tag { id: 0xa401, name: "CustomRendered", text: false, exif: true },
    Tag { id: 0xa402, name: "ExposureMode", text: false, exif: true },
    Tag { id: 0xa403, name: "WhiteBalance", text: false, exif: true },
    Tag { id: 0xa406, name: "SceneCaptureType", text: false, exif: true },
    Tag { id: 0xa407, name: "GainControl", text: false, exif: true },
    Tag { id: 0xa408, name: "Contrast", text: false, exif: true },
    Tag { id: 0xa409, name: "Saturation", text: false, exif: true },
    Tag { id: 0xa40a, name: "Sharpness", text: false, exif: true },
    Tag { id: 0xa40c, name: "SubjectDistanceRange", text: false, exif: true },
    Tag { id: 0xa002, name: "ExifImageWidth", text: false, exif: true },
    Tag { id: 0xa003, name: "ExifImageHeight", text: false, exif: true },
    Tag { id: 0xa405, name: "FocalLengthIn35mmFormat", text: false, exif: true },
    Tag { id: 0xa434, name: "LensModel", text: true, exif: true },
];

fn tag_definition(id: i64, exif: bool) -> Tag {
    for tag in TIFF_TAGS {
        if tag.id == id && tag.exif == exif { return tag; }
    }
    return Tag { id: 0, name: "", text: false, exif: false };
}

let ORIENTATIONS = ["Horizontal (normal)", "Mirror horizontal", "Rotate 180",
                    "Mirror vertical", "Mirror horizontal and rotate 270 CW",
                    "Rotate 90 CW", "Mirror horizontal and rotate 90 CW", "Rotate 270 CW"];

fn capture_enum_label(id: i64, value: i64) -> u8[>..] {
    if id == 0x8822 {
        let labels = ["Not Defined", "Manual", "Normal program", "Aperture-priority AE",
                      "Shutter speed priority AE", "Creative program", "Action program",
                      "Portrait mode", "Landscape mode"];
        if value >= 0 && value < labels.len { return labels[value]; }
    } else if id == 0x9207 {
        if value == 0 { return "Unknown"; }
        if value == 1 { return "Average"; }
        if value == 2 { return "Center-weighted average"; }
        if value == 3 { return "Spot"; }
        if value == 4 { return "Multi-spot"; }
        if value == 5 { return "Multi-segment"; }
        if value == 6 { return "Partial"; }
        if value == 255 { return "Other"; }
    } else if id == 0xa405 {
        return str(value, " mm");
    } else if id == 0x9208 {
        let labels = ["Unknown", "Daylight", "Fluorescent", "Tungsten (incandescent light)",
                      "Flash", "Fine Weather", "Cloudy", "Shade", "Daylight Fluorescent",
                      "Day White Fluorescent", "Cool White Fluorescent", "White Fluorescent",
                      "Warm White Fluorescent", "Standard Light A", "Standard Light B",
                      "Standard Light C", "D55", "D65", "D75", "D50", "ISO Studio Tungsten"];
        if value >= 0 && value < labels.len { return labels[value]; }
        if value == 255 { return "Other"; }
    } else if id == 0xa001 {
        if value == 1 { return "sRGB"; }
        if value == 2 { return "Adobe RGB"; }
        if value == 65535 { return "Uncalibrated"; }
    } else if id == 0xa210 {
        if value == 1 { return "None"; }
        if value == 2 { return "inches"; }
        if value == 3 { return "cm"; }
    } else if id == 0xa401 {
        if value == 0 { return "Normal"; }
        if value == 1 { return "Custom"; }
    } else if id == 0xa402 {
        if value == 0 { return "Auto"; }
        if value == 1 { return "Manual"; }
        if value == 2 { return "Auto bracket"; }
    } else if id == 0xa403 {
        if value == 0 { return "Auto"; }
        if value == 1 { return "Manual"; }
    } else if id == 0xa406 {
        let labels = ["Standard", "Landscape", "Portrait", "Night"];
        if value >= 0 && value < labels.len { return labels[value]; }
    } else if id == 0xa407 {
        let labels = ["None", "Low gain up", "High gain up", "Low gain down", "High gain down"];
        if value >= 0 && value < labels.len { return labels[value]; }
    } else if id == 0xa408 || id == 0xa409 || id == 0xa40a {
        if value == 0 { return "Normal"; }
        if value == 1 { return "Low"; }
        if value == 2 { return "High"; }
    } else if id == 0xa40c {
        let labels = ["Unknown", "Macro", "Close", "Distant"];
        if value >= 0 && value < labels.len { return labels[value]; }
    }
    return "";
}

fn flash_label(value: i64) -> u8[>..] {
    if value == 0 { return str("Off, Did not fire"); }
    if value == 1 { return str("On, Fired"); }
    if value == 9 { return str("On, Fired"); }
    if value == 5 { return str("On, Fired, Return not detected"); }
    if value == 7 { return str("On, Fired, Return detected"); }
    var parts: u8[>..] = [];
    if (value & 1) != 0 { parts.append("Flash fired"); }
    let returned = (value >> 1) & 3;
    if returned == 2 {
        if parts.len > 0 { parts.append(", "); }
        parts.append("Return not detected");
    } else if returned == 3 {
        if parts.len > 0 { parts.append(", "); }
        parts.append("Return detected");
    }
    let mode = (value >> 3) & 3;
    if mode == 1 { parts.append(if parts.len > 0 { ", Compulsory flash mode" } else { "Compulsory flash mode" }); }
    else if mode == 2 { parts.append(if parts.len > 0 { ", Suppressed flash mode" } else { "Suppressed flash mode" }); }
    else if mode == 3 { parts.append(if parts.len > 0 { ", Auto mode" } else { "Auto mode" }); }
    if (value & 0x40) != 0 { parts.append(", Red-eye reduction mode"); }
    return parts;
}

fn tiff_text_value(name: const u8[:], value: const u8[:]) -> u8[>..] {
    var length = 0;
    for c in value {
        if c == 0 { break; }
        length += 1;
    }
    if name == "Make" || name == "Model" || name == "Software" || name == "Artist" {
        while length > 0 {
            let tail = value[length - 1];
            if tail != ' ' && (tail < 9 || tail > 13) { break; }
            length -= 1;
        }
    }
    var text: u8[>..] = [];
    append_utf8(text, value[..length]);
    return text;
}

fn subsecond_number(value: const u8[:]) -> i64 {
    var number = 0;
    if value.len == 0 { return -1; }
    for c in value {
        if c < '0' || c > '9' { return -1; }
        number = number * 10 + (c - '0');
    }
    return number;
}

fn emit_tiff_text(out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
                  tags: u8[:][:], group: const u8[:], name: const u8[:],
                  value: const u8[:]) {
    let text = tiff_text_value(name, value);
    emit_tag(out, keys, options, tags, group, name, 0, text, false);
}

fn emit_exififd_warning(out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
                        tags: u8[:][:], message: const u8[:]) {
    emit_tag(out, keys, options, tags, "ExifTool", "Warning", 0, message, false);
    if !selected(tags, "ExifTool", "Warning") {
        diagnostic(str("Warning: ", message, " - "), options.source_path);
    }
}

fn read_tiff(reader: Reader, out: u8[>..]&, keys: EmittedTag[>..]&,
             options: Options, tags: u8[:][:], orientation: OrientationField&,
             container_group: const u8[:]) -> bool {
    var header: u8[>..] = [];
    if !read_at(reader, 0, 8, header) { return false; }
    let little = header[..2] == "II";
    if !little && header[..2] != "MM" { return false; }
    let magic = uint16(header, 2, little);
    let panasonic = container_group.len == 0 && magic == 0x55;
    let olympus = container_group.len == 0 && (magic == 0x4f52 || magic == 0x5352);
    if magic != 42 && !panasonic && !olympus { return false; }

    let first = uint32(header, 4, little);
    if first < 8 { return false; }
    var pending: Directory[>..] = [];
    pending.push(Directory { offset: first, group: "IFD0", ordinal: 0 });
    var subdirectories = 0;
    var index = 0;
    var remaining = MAX_TIFF_ENTRIES;
    var sensor_bounds: i64[4] = [-1; 4];
    var original_date: u8[>..] = [];
    var original_subsec: u8[>..] = [];
    var original_offset: u8[>..] = [];
    var original_date_count = 0;
    var original_subsec_count = 0;
    var original_offset_count = 0;
    while index < pending.len {
        let directory = pending[index];
        for previous in pending[..index] {
            if previous.offset == directory.offset { return false; }
        }
        index += 1;

        let exif = directory.group == "ExifIFD";
        if exif && directory.offset <= reader.size && !within(reader.size, directory.offset, 2) {
            emit_exififd_warning(out, keys, options, tags, "Bad ExifIFD directory");
            continue;
        }
        var count_bytes: u8[>..] = [];
        if !read_at(reader, directory.offset, 2, count_bytes) { return false; }
        let count = uint16(count_bytes, 0, little);
        if count > remaining { return false; }
        remaining -= count;

        let entries_offset = directory.offset + 2;
        let entries_size = count * 12;
        if exif {
            // ExifIFD is a single directory with an optional four-byte trailer.
            let tail = reader.size - entries_offset - entries_size;
            if tail < 0 || tail == 1 || tail == 3 {
                let warning = if tail < 0 { str("Bad ExifIFD directory") }
                              else { str("Illegal ExifIFD directory size (", count, " entries)") };
                emit_exififd_warning(out, keys, options, tags, warning);
                continue;
            }
        }
        var entries: u8[>..] = [];
        let read_size = if exif { entries_size } else { entries_size + 4 };
        if !read_at(reader, entries_offset, read_size, entries) { return false; }
        if directory.group == "GPS" {
            if !read_gps(reader, entries, count, little, out, keys, options, tags) { return false; }
            continue;
        }
        let group: u8[>..] = if directory.ordinal > 0 { str(directory.group, directory.ordinal) }
                              else { str(directory.group) };
        var thumbnail_offset = 0;
        var thumbnail_size = 0;
        for i in count {
            let entry = entries[i * 12..i * 12 + 12];
            let id = uint16(entry, 0, little);
            let kind = uint16(entry, 2, little);
            let length = uint32(entry, 4, little);
            let inline_value = uint32(entry, 8, little);
            if group == "IFD1" && kind == 4 && length == 1 {
                if id == 0x0201 { thumbnail_offset = inline_value; }
                if id == 0x0202 { thumbnail_size = inline_value; }
            }
            if panasonic && group == "IFD0" && (id < 0x100 || id == 0x111 || (id >= 0x116 && id <= 0x118)) {
                emit_panasonic_raw(entry, id, kind, length, little, sensor_bounds[..],
                                   out, keys, options, tags);
                continue;
            }
            if id == 0x927c && group == "ExifIFD" && (kind == 1 || kind == 7) &&
               length >= 6 && length <= 512 * 1024 && inline_value >= 8 {
                read_makernote(reader, inline_value, length, little, out, keys, options, tags);
                continue;
            }
            if (id == 0x8769 || id == 0x8825) && group == "IFD0" && kind == 4 && length == 1 {
                if inline_value < 8 || pending.len == MAX_TIFF_DIRECTORIES { return false; }
                let child_group = if id == 0x8769 { "ExifIFD" } else { "GPS" };
                pending.push(Directory { offset: inline_value, group: child_group, ordinal: 0 });
                continue;
            }
            if id == 0x014a && kind == 4 && length > 0 {
                if length > MAX_TIFF_DIRECTORIES - pending.len { return false; }
                var offsets: u8[>..] = [];
                if length == 1 { offsets.append(entry[8..12]); }
                else if inline_value < 8 || !read_at(reader, inline_value, length * 4, offsets) { return false; }
                for child in length {
                    let offset = uint32(offsets, child * 4, little);
                    if offset < 8 { return false; }
                    pending.push(Directory { offset: offset, group: "SubIFD", ordinal: subdirectories });
                    subdirectories += 1;
                }
                continue;
            }
            if (id == 0xc612 || id == 0xc613) && kind == 1 && length == 4 {
                let separator = if options.numeric { " " } else { "." };
                let version = str(entry[8], separator, entry[9], separator, entry[10], separator, entry[11]);
                let tag = if id == 0xc612 { "DNGVersion" } else { "DNGBackwardVersion" };
                emit_tag(out, keys, options, tags, group, tag, 0, version, false);
                continue;
            }
            if id == 0xc616 && kind == 1 && length > 0 && length <= 16 {
                var colors: u8[>..] = [];
                if length <= 4 { colors.append(entry[8..8 + length]); }
                else if inline_value < 8 || !read_at(reader, inline_value, length, colors) {
                    let warning = str("Warning: Error reading value for ", group, " entry ", i,
                                      ", ID 0xc616 CFAPlaneColor - ");
                    diagnostic(warning, options.source_path);
                    return true;
                }
                if options.numeric {
                    emit_tiff_numeric(colors, kind, length, little, group, "CFAPlaneColor",
                                      out, keys, options, tags);
                } else {
                    var names: u8[>..] = [];
                    for color, channel in colors {
                        if channel > 0 { names.push(','); }
                        let label = dng_plane_color(color);
                        if label.len > 0 { names.append(label); }
                        else { names.append(str(color)); }
                    }
                    emit_tag(out, keys, options, tags, group, "CFAPlaneColor", 0, names, false);
                }
                continue;
            }
            if id == 0xc617 && kind == 3 && length == 1 {
                let value = uint16(entry, 8, little);
                let label = dng_cfa_layout(value);
                emit_tag(out, keys, options, tags, group, "CFALayout", value, label,
                         options.numeric || label.len == 0);
                continue;
            }
            if id == 0xc61d && (kind == 3 || kind == 4) && length > 0 && length <= 64 {
                let width = if kind == 3 { 2 } else { 4 };
                var value: u8[>..] = [];
                if length * width <= 4 { value.append(entry[8..8 + length * width]); }
                else if inline_value < 8 || !read_at(reader, inline_value, length * width, value) { return false; }
                emit_tiff_numeric(value, kind, length, little, group, "WhiteLevel", out, keys, options, tags);
                continue;
            }
            let numeric_list = tiff_numeric_list(id);
            if numeric_list.len > 0 && group != "ExifIFD" && (kind == 1 || kind == 3 || kind == 4) &&
               length > 0 && length <= 64 {
                let width = if kind == 1 { 1 } else if kind == 3 { 2 } else { 4 };
                var value: u8[>..] = [];
                if length * width <= 4 { value.append(entry[8..8 + length * width]); }
                else if inline_value < 8 || !read_at(reader, inline_value, length * width, value) { return false; }
                emit_tiff_numeric(value, kind, length, little, group, numeric_list, out, keys, options, tags);
                continue;
            }
            if id == 34675 && group == "IFD0" && (kind == 1 || kind == 7) && length > 0 {
                var profile: u8[>..] = [];
                if inline_value < 8 || !read_packet(reader, inline_value, length, profile) ||
                   !read_icc(profile, out, keys, options, tags) { return false; }
                continue;
            }
            if id == 700 && group == "IFD0" && (kind == 1 || kind == 7) && length > 0 {
                var packet: u8[>..] = [];
                if inline_value < 8 || !read_packet(reader, inline_value, length, packet) ||
                   !read_xmp(packet, out, keys, options, tags) { return false; }
                continue;
            }
            if group == "ExifIFD" && (kind == 5 || kind == 10) && length == 1 {
                for field in CAMERA_RATIONALS {
                    if field.id != id || field.kind != kind { continue; }
                    var bytes: u8[>..] = [];
                    if inline_value < 8 || !read_at(reader, inline_value, 8, bytes) { return false; }
                    emit_camera_ratio(out, keys, options, tags, field, rational(bytes, 0, little, kind == 10));
                    break;
                }
            }
            let tag = tag_definition(id, group == "ExifIFD");
            if tag.name.len == 0 { continue; }
            if container_group.len > 0 && !(options.json && options.grouped) && (id == 0x0100 || id == 0x0101) &&
               selected(tags, container_group, tag.name) { continue; }
            if id == 0x0112 && group == "IFD0" {
                if orientation.offset >= 0 || kind != 3 || length != 1 {
                    orientation.unique = false;
                } else {
                    orientation.offset = reader.start + directory.offset + 2 + i * 12 + 8;
                    orientation.value = uint16(entry, 8, little);
                    orientation.little = little;
                }
            }
            if !tag.text && length == 1 && (kind == 3 || kind == 4) {
                let value = if kind == 3 { uint16(entry, 8, little) } else { inline_value };
                if id == 0x0112 && !options.numeric {
                    if value >= 1 && value <= ORIENTATIONS.len {
                        emit_tag(out, keys, options, tags, group, tag.name, 0, ORIENTATIONS[value - 1], false);
                    } else {
                        emit_tag(out, keys, options, tags, group, tag.name, 0, str("Unknown (", value, ")"), false);
                    }
                } else {
                    let label = tiff_number_label(id, value);
                    let capture_label = if id == 0x9209 { flash_label(value) } else { capture_enum_label(id, value) };
                    let display = if capture_label.len > 0 { capture_label } else { label };
                    emit_tag(out, keys, options, tags, group, tag.name, value, display,
                             options.numeric || display.len == 0);
                }
                continue;
            }
            if !tag.text || kind != 2 || length == 0 { continue; }
            var value: u8[>..] = [];
            if length <= 4 { value.append(entry[8..8 + length]); }
            else if length > MAX_TIFF_TEXT || inline_value < 8 ||
                    !read_at(reader, inline_value, length, value) {
                if id == 0x9011 { return true; }
                if id == 0x9003 || id == 0x9004 || id == 0x9010 || id == 0x9011 ||
                   id == 0x9012 || id == 0x9290 || id == 0x9291 || id == 0x9292 { continue; }
                return false;
            }
            let decoded = tiff_text_value(tag.name, value);
            if group == "ExifIFD" && id == 0x9003 {
                original_date_count += 1;
                if original_date_count == 1 { original_date.append(decoded); }
            }
            if group == "ExifIFD" && id == 0x9291 {
                original_subsec_count += 1;
                if original_subsec_count == 1 { original_subsec.append(decoded); }
            }
            if group == "ExifIFD" && id == 0x9011 {
                original_offset_count += 1;
                if original_offset_count == 1 { original_offset.append(decoded); }
            }
            let subsec = id == 0x9290 || id == 0x9291 || id == 0x9292;
            let subsec_value = if subsec { subsecond_number(decoded) } else { -1 };
            if options.numeric && subsec_value >= 0 {
                emit_tag(out, keys, options, tags, group, tag.name, subsec_value, decoded, true);
            } else {
                emit_tag(out, keys, options, tags, group, tag.name, 0, decoded, false);
            }
        }
        if thumbnail_offset >= 8 && thumbnail_size > 0 && packet_requested(tags, "IFD1", "ThumbnailImage") {
            var signature: u8[>..] = [];
            if !within(reader.size, thumbnail_offset, thumbnail_size) ||
               !read_at(reader, thumbnail_offset, min(3, thumbnail_size), signature) { return false; }
            if probe(signature) != "JPEG" {
                diagnostic("Warning: [minor] ThumbnailImage is not a valid JPEG image - ", options.source_path);
            } else if !emit_file_packet(reader, thumbnail_offset, thumbnail_size, out, keys, options, tags,
                                        "IFD1", "ThumbnailImage") { return false; }
        }
        if exif { continue; }
        let next = uint32(entries, entries_size, little);
        if next != 0 {
            if next < 8 || pending.len == MAX_TIFF_DIRECTORIES { return false; }
            let base = if directory.group == "SubIFD" { "SubIFD" } else { "IFD" };
            let ordinal = if base == "SubIFD" { subdirectories } else { directory.ordinal + 1 };
            pending.push(Directory { offset: next, group: base, ordinal: ordinal });
            if base == "SubIFD" { subdirectories += 1; }
        }
    }
    if panasonic { emit_panasonic_dimensions(sensor_bounds[..], out, keys, options, tags); }
    if options.composites && original_date_count == 1 && original_subsec_count <= 1 &&
       original_offset_count <= 1 && original_date.len == 19 && original_date[4] == ':' && original_date[7] == ':' &&
       original_date[10] == ' ' && original_date[13] == ':' && original_date[16] == ':' {
        var combined: u8[>..] = [];
        combined.append(original_date);
        if original_subsec.len > 0 { combined.push('.'); combined.append(original_subsec); }
        if original_offset.len > 0 { combined.append(original_offset); }
        emit_tag(out, keys, options, tags, "Composite", "SubSecDateTimeOriginal", 0, combined, false);
    }
    return true;
}
