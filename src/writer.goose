import os;
import .reader;
import .output;
import .tiff;
import .jpeg;
import .jpeg_blocks;
import .jpeg_strip;
import .raw_tiff;
import .exif_write;
import .exif_copy;
import .pdf_write;
import .png_write;
import .metadata_copy;
import .xmp_write;
import .iptc_write;

extern fn exiftoose_lock(fd: i32) -> bool;

let WRITE_EXIF = 1;
let WRITE_COMMENT = 2;
let WRITE_PDF = 4;
let WRITE_JPEG_BLOCKS = 5;
let WRITE_JPEG_STRIP = 6;
let WRITE_PACKET_COPY = 7;
let WRITE_XMP_FIELDS = 8;
let WRITE_IPTC_FIELDS = 9;
let WRITE_EXIF_COPY = 10;

struct WriteOptions {
    operation: i64,
    tag: const u8[:],
    blocks: i64,
    overwrite: bool,
    keep_time: bool,
    has_png_only_edits: bool,
}

struct MetadataFields {
    exif: const ExifEdit[:],
    png_exif: const ExifEdit[:],
    png_text: const PngTextEdit[:],
    xmp: const XmpAssignment[:],
    iptc: const IptcEdit[:],
}

fn write_file_metadata(path: const u8[:], options: WriteOptions, value: const u8[:],
                       copy: PacketCopy, fields: MetadataFields) -> i32 {
    var size: i64 = 0;
    let fd = exiftoose_open(path, size);
    if fd < 0 { return fd; }
    if !exiftoose_lock(fd) { exiftoose_close(fd); return -1; }

    let reader = Reader { fd: fd, start: 0, size: size };
    var signature: u8[>..] = [];
    let png_operation = options.operation == WRITE_COMMENT || options.operation == WRITE_JPEG_STRIP ||
                        (options.operation == WRITE_JPEG_BLOCKS && value.len == 0);
    let inspect = png_operation || options.operation == WRITE_PACKET_COPY;
    let format = if inspect && read_at(reader, 0, min(size, 16), signature) { probe(signature) } else { "" };
    let result = if options.operation == WRITE_PACKET_COPY {
                     write_packet_copy(path, reader, format, copy, options.overwrite, options.keep_time)
                 } else if format == "PNG" {
                     let wanted = if options.operation == WRITE_COMMENT { JPEG_COMMENT_BLOCK } else { options.blocks };
                     let comment = if options.operation == WRITE_COMMENT { value } else { "" };
                     write_png_metadata(path, reader, wanted, comment, options.overwrite, options.keep_time)
                 } else if options.operation == WRITE_COMMENT { write_jpeg_comment(path, reader, options, value) }
                 else if options.operation == WRITE_EXIF || options.operation == WRITE_EXIF_COPY {
                     write_metadata_fields(path, reader, options, fields)
                 } else if options.operation == WRITE_XMP_FIELDS {
                     write_xmp_fields(path, reader, fields.xmp, options.overwrite, options.keep_time)
                 } else if options.operation == WRITE_IPTC_FIELDS {
                     write_jpeg_iptc_fields(path, reader, fields.iptc, options.overwrite, options.keep_time)
                 } else if options.operation == WRITE_PDF {
                     write_pdf_field(path, reader, options, value)
                 } else if options.operation == WRITE_JPEG_BLOCKS {
                     splice_jpeg_blocks(path, reader, options.blocks, value, options.overwrite, options.keep_time)
                 } else if options.operation == WRITE_JPEG_STRIP {
                     strip_jpeg(path, reader, options.blocks, options.overwrite, options.keep_time)
                 } else { -1 };
    exiftoose_close(fd);
    return result;
}

fn write_packet_copy(path: const u8[:], reader: Reader, format: const u8[:], copy: PacketCopy,
                     overwrite: bool, keep_time: bool) -> i32 {
    if format != "PNG" && format != "JPEG" && format != "WEBP" { return -1; }
    let groups = if format == "PNG" { copy.png_groups } else if format == "WEBP" { copy.webp_groups } else { copy.jpeg_groups };
    if groups < 0 { return -1; }
    if groups == 0 { return 2; }
    if format == "PNG" { return write_png_chunks(path, reader, groups, copy.png, overwrite, keep_time); }
    if format == "WEBP" { return write_webp_packet_copy(path, reader, copy, overwrite, keep_time); }
    return splice_jpeg_blocks(path, reader, groups, copy.jpeg, overwrite, keep_time);
}

fn write_pdf_field(path: const u8[:], reader: Reader, options: WriteOptions, value: const u8[:]) -> i32 {
    var before: u8[>..] = [];
    var after: u8[>..] = [];
    let result = prepare_pdf_edit(reader, options.tag, value, before, after);
    if result == 1 { return 2; }
    if result != 0 { return -1; }
    return exiftoose_splice(path, reader.fd, reader.size - before.len, before, after,
                            options.overwrite, options.keep_time);
}

fn write_metadata_fields(path: const u8[:], reader: Reader, options: WriteOptions,
                         fields: MetadataFields) -> i32 {
    var head: u8[>..] = [];
    if !read_at(reader, 0, min(reader.size, 40), head) { return -1; }
    let format = probe(head);
    if format == "PNG" && options.operation != WRITE_EXIF_COPY {
        return write_png_fields(path, reader, fields.png_exif, fields.png_text,
                                options.overwrite, options.keep_time);
    }
    if options.has_png_only_edits { return -1; }
    if format == "JPEG" {
        return write_jpeg_ifd0(path, reader, fields.exif, options.overwrite, options.keep_time);
    }
    if format != "TIFF" || tiff_file_type(reader, head, path) != "TIFF" { return -1; }
    return write_tiff_ifd0(path, reader, fields.exif, options.overwrite, options.keep_time);
}

fn write_jpeg_comment(path: const u8[:], reader: Reader, options: WriteOptions, value: const u8[:]) -> i32 {
    var head: u8[>..] = [];
    if !read_at(reader, 0, 3, head) || probe(head) != "JPEG" { return -1; }
    var position = 2;
    var insertion = 2;
    var in_app0 = true;
    var offset = -1;
    var length = 0;
    var frame_found = false;
    for index in MAX_JPEG_MARKERS {
        var segment = JpegSegment { marker: 0, start: 0, body: 0, end: 0 };
        if !jpeg_segment(reader, position, segment) { return -1; }
        if segment.marker == 0xda {
            if !frame_found || segment.end - segment.body < 4 { return -1; }
            return splice_comment(path, reader, options, value, if offset < 0 { insertion } else { offset }, length);
        }
        if segment.marker == 0xd9 { return -1; }
        if in_app0 && segment.marker == 0xe0 { insertion = segment.end; }
        else { in_app0 = false; }
        if is_frame(segment.marker) { frame_found = true; }
        if segment.marker == 0xfe {
            if offset >= 0 { return -1; }
            offset = segment.start;
            length = segment.end - segment.start;
        }
        position = segment.end;
    }
    return -1;
}

fn splice_comment(path: const u8[:], reader: Reader, options: WriteOptions,
                  value: const u8[:], offset: i64, length: i64) -> i32 {
    if value.len == 0 && length == 0 { return 2; }
    var before: u8[>..] = [];
    if !read_packet(reader, offset, length, before) { return -1; }
    var after: u8[>..] = [];
    if value.len > 0 {
        let size = value.len + 2;
        after.append("\xff\xfe");
        after.push((size >> 8) as u8);
        after.push((size & 255) as u8);
        after.append(value);
    }
    return exiftoose_splice(path, reader.fd, offset, before, after, options.overwrite, options.keep_time);
}

fn assignment_prefix(arg: const u8[:], prefix: const u8[:]) -> bool {
    return arg.len >= prefix.len && same_tag(arg[..prefix.len], prefix);
}

fn exif_ascii_assignment(arg: const u8[:], tag: const u8[:]) -> bool {
    return arg.len >= tag.len + 2 && arg[0] == '-' && same_tag(arg[1..1 + tag.len], tag) &&
           arg[1 + tag.len] == '=';
}

fn parse_exif_assignment(arg: const u8[:]) -> ExifEdit {
    let invalid = ExifEdit { id: -1, text: "", orientation: 0, requires_exif: false, remove: false };
    if arg.len < 2 || arg[0] != '-' { return invalid; }
    let qualified = assignment_prefix(arg, "-EXIF:") || assignment_prefix(arg, "-IFD0:");
    let start = if qualified { 6 } else { 1 };
    let equals = byte_index(arg[start..], '=');
    if equals < 0 { return invalid; }
    let tag = arg[start..start + equals];
    let value = arg[start + equals + 1..];
    if same_tag(tag, "Orientation") || same_tag(tag, "Orientation#") {
        if value.len == 0 {
            return ExifEdit { id: 0x0112, text: "", orientation: 0, requires_exif: false, remove: true };
        }
        if same_tag(tag, "Orientation#") {
            if value.len == 1 && value[0] >= '1' && value[0] <= '8' {
                return ExifEdit { id: 0x0112, text: "", orientation: value[0] - '0', requires_exif: false,
                                  remove: false };
            }
        } else {
            for label, index in ORIENTATIONS {
                if same_tag(value, label) {
                    return ExifEdit { id: 0x0112, text: "", orientation: index + 1, requires_exif: false,
                                      remove: false };
                }
            }
        }
        return ExifEdit { id: 0x0112, text: "", orientation: -1, requires_exif: false, remove: false };
    }
    let id = ascii_field_id(tag);
    if id < 0 { return invalid; }
    return ExifEdit { id: id, text: value, orientation: 0, requires_exif: false, remove: value.len == 0 };
}

fn queue_exif_edit(edits: ExifEdit[>..]&, edit: ExifEdit) {
    var index = 0;
    while index < edits.len && edits[index].id < edit.id { index += 1; }
    if index < edits.len && edits[index].id == edit.id {
        edits[index] = edit;
        return;
    }
    edits.push(edit);
    var cursor = edits.len - 1;
    while cursor > index {
        edits[cursor] = edits[cursor - 1];
        cursor -= 1;
    }
    edits[index] = edit;
}

fn parse_png_assignment(arg: const u8[:]) -> PngTextEdit {
    let invalid = PngTextEdit { field: -1, value: "" };
    if arg.len < 2 || arg[0] != '-' { return invalid; }
    let qualified = assignment_prefix(arg, "-PNG:");
    let start = if qualified { 5 } else { 1 };
    let equals = byte_index(arg[start..], '=');
    if equals < 0 { return invalid; }
    let name = arg[start..start + equals];
    if !qualified && same_tag(name, "Comment") { return invalid; }
    let field = png_text_field(name);
    return PngTextEdit { field: field, value: arg[start + equals + 1..] };
}

fn queue_png_edit(edits: PngTextEdit[>..]&, edit: PngTextEdit) {
    var index = 0;
    while index < edits.len && edits[index].field < edit.field { index += 1; }
    if index < edits.len && edits[index].field == edit.field {
        edits[index] = edit;
        return;
    }
    edits.push(edit);
    var cursor = edits.len - 1;
    while cursor > index {
        edits[cursor] = edits[cursor - 1];
        cursor -= 1;
    }
    edits[index] = edit;
}

fn pdf_assignment_tag(arg: const u8[:]) -> const u8[:] {
    for tag in ["PDF:Title", "PDF:Author", "PDF:Subject", "PDF:Keywords", "PDF:Creator", "PDF:Producer"] {
        if exif_ascii_assignment(arg, tag) { return tag; }
    }
    return "";
}

fn jpeg_block_selector(arg: const u8[:], deleting: bool) -> i64 {
    if deleting {
        if same_tag(arg, "-EXIF=") || same_tag(arg, "-EXIF:all=") { return JPEG_EXIF_BLOCK; }
        if same_tag(arg, "-XMP=") || same_tag(arg, "-XMP:all=") { return JPEG_XMP_BLOCK; }
        if same_tag(arg, "-ICC_Profile=") || same_tag(arg, "-ICC_Profile:all=") { return JPEG_ICC_BLOCK; }
    } else {
        if same_tag(arg, "-EXIF") { return JPEG_EXIF_BLOCK; }
        if same_tag(arg, "-XMP") { return JPEG_XMP_BLOCK; }
        if same_tag(arg, "-ICC_Profile") { return JPEG_ICC_BLOCK; }
        if same_tag(arg, "-Comment") || same_tag(arg, "-File:Comment") { return JPEG_COMMENT_BLOCK; }
    }
    return 0;
}

fn jpeg_strip_selector(arg: const u8[:]) -> i64 {
    if same_tag(arg, "-all=") || same_tag(arg, "-all:all=") || arg == "-*=" { return JPEG_DEFAULT_STRIP; }
    if same_tag(arg, "-Adobe=") || same_tag(arg, "-Adobe:all=") { return JPEG_ADOBE_BLOCK; }
    if same_tag(arg, "-Trailer=") || same_tag(arg, "-Trailer:all=") { return JPEG_TRAILER_BLOCK; }
    return 0;
}

fn jpeg_strip_keep(arg: const u8[:]) -> i64 {
    if same_tag(arg, "--ICC_Profile:all") { return JPEG_ICC_BLOCK; }
    if same_tag(arg, "--EXIF:all") { return JPEG_EXIF_BLOCK; }
    if same_tag(arg, "--XMP:all") { return JPEG_XMP_BLOCK; }
    if same_tag(arg, "--JFIF:all") { return JPEG_JFIF_BLOCK; }
    if same_tag(arg, "--Trailer:all") { return JPEG_TRAILER_BLOCK; }
    return 0;
}

fn has_metadata_assignment(args: u8[:][:]) -> bool {
    var separator_value = false;
    for arg in args {
        if separator_value { separator_value = false; continue; }
        if arg == "--" { break; }
        if is_list_separator_option(arg) { separator_value = true; continue; }
        if same_tag(arg, "-TagsFromFile") || jpeg_strip_selector(arg) != 0 ||
           jpeg_block_selector(arg, true) != 0 ||
           assignment_prefix(arg, "-Comment=") || parse_exif_assignment(arg).id >= 0 ||
           parse_png_assignment(arg).field >= 0 || parse_xmp_assignment(arg).field >= 0 ||
           parse_iptc_assignment(arg).record >= 0 ||
           pdf_assignment_tag(arg).len > 0 { return true; }
    }
    return false;
}

fn unchanged_copy_target(path: const u8[:]) -> i32 {
    var size: i64 = 0;
    let fd = exiftoose_open(path, size);
    if fd < 0 { return fd; }
    exiftoose_close(fd);
    return 2;
}

fn write_metadata_batch(args: u8[:][:]) -> i64 {
    var paths: u8[:][>..] = [];
    var value: u8[>..] = [];
    var edits: ExifEdit[>..] = [];
    var png_exif: ExifEdit[>..] = [];
    var png_text: PngTextEdit[>..] = [];
    var xmp: XmpAssignment[>..] = [];
    var iptc: IptcEdit[>..] = [];
    var exif_selectors: ExifCopySelector[>..] = [];
    var options = WriteOptions { operation: 0, tag: "", blocks: 0,
                                 overwrite: false, keep_time: false, has_png_only_edits: false };
    var parse_options = true;
    var separator_index = -1;
    var empty_xmp_append = false;
    var copying = false;
    var numeric_copy = false;
    var preserve: i64 = 0;
    var strip_all = false;
    var source_index = 0;
    var index = 0;
    while index < args.len {
        let arg = args[index];
        index += 1;
        let strip = jpeg_strip_selector(arg);
        let retain = jpeg_strip_keep(arg);
        let groups = jpeg_block_selector(arg, !copying);
        let exif_edit = parse_exif_assignment(arg);
        let png_edit = parse_png_assignment(arg);
        let xmp_edit = parse_xmp_assignment(arg);
        let iptc_edit = parse_iptc_assignment(arg);
        let exif_selector = parse_exif_copy_selector(arg);
        if !parse_options || arg.len == 0 || arg[0] != '-' {
            paths.push(arg);
        } else if arg == "--" {
            parse_options = false;
        } else if is_list_separator_option(arg) {
            if index == args.len {
                write_stderr("Expecting list item separator for -sep option\n");
                return 1;
            }
            separator_index = index;
            index += 1;
        } else if arg == "-overwrite_original" {
            options.overwrite = true;
        } else if arg == "-P" {
            options.keep_time = true;
        } else if arg == "-n" {
            numeric_copy = true;
        } else if options.operation == 0 && same_tag(arg, "-TagsFromFile") {
            if index == args.len {
                write_stderr("Expecting file name for -tagsFromFile option\n");
                return 1;
            }
            options.operation = WRITE_PACKET_COPY;
            copying = true;
            source_index = index;
            index += 1;
        } else if !copying && strip != 0 &&
                  (options.operation == 0 || options.operation == WRITE_JPEG_STRIP ||
                   options.operation == WRITE_JPEG_BLOCKS) {
            strip_all = strip_all || strip == JPEG_DEFAULT_STRIP;
            options.operation = WRITE_JPEG_STRIP;
            options.blocks |= strip;
        } else if !copying && retain != 0 {
            preserve |= retain;
        } else if groups != 0 && (options.operation == 0 || options.operation == WRITE_JPEG_BLOCKS ||
                                  options.operation == WRITE_JPEG_STRIP || options.operation == WRITE_PACKET_COPY) {
            if options.operation == 0 { options.operation = WRITE_JPEG_BLOCKS; }
            options.blocks |= groups;
        } else if copying && exif_selector.source >= 0 {
            if exif_selectors.len >= 256 { return 2; }
            exif_selectors.push(exif_selector);
        } else if (options.operation == 0 || options.operation == WRITE_EXIF) &&
                  ((exif_edit.id >= 0 && exif_edit.orientation >= 0) || png_edit.field >= 0) {
            options.operation = WRITE_EXIF;
            if exif_edit.id >= 0 { queue_exif_edit(edits, exif_edit); }
            else { options.has_png_only_edits = true; }
            if png_edit.field >= 0 { queue_png_edit(png_text, png_edit); }
            if exif_edit.id >= 0 {
                var png_ifd0 = exif_edit;
                png_ifd0.requires_exif = png_edit.field >= 0;
                queue_exif_edit(png_exif, png_ifd0);
            }
        } else if (options.operation == 0 || options.operation == WRITE_XMP_FIELDS) && xmp_edit.field >= 0 {
            if xmp_edit.operation == 1 && xmp_edit.value.len == 0 {
                let equals = byte_index(arg, '=');
                write_stderr(str("Warning: No value to add or delete in ", arg[1..equals - 1], "\n"));
                empty_xmp_append = true;
                continue;
            }
            if xmp.len >= 256 || xmp_edit.value.len > 4095 { return 2; }
            options.operation = WRITE_XMP_FIELDS;
            xmp.push(xmp_edit);
        } else if (options.operation == 0 || options.operation == WRITE_IPTC_FIELDS) && iptc_edit.record >= 0 {
            if iptc.len >= 256 || iptc_edit.value.len > 32767 { return 2; }
            options.operation = WRITE_IPTC_FIELDS;
            iptc.push(iptc_edit);
        } else if options.operation == 0 && assignment_prefix(arg, "-Comment=") &&
                  arg.len - 9 <= 65533 {
            options.operation = WRITE_COMMENT;
            value.append(arg[9..]);
        } else if options.operation == 0 && pdf_assignment_tag(arg).len > 0 {
            let tag = pdf_assignment_tag(arg);
            if arg.len - tag.len - 2 > 4096 { return 2; }
            options.operation = WRITE_PDF;
            options.tag = tag;
            value.append(arg[tag.len + 2..]);
        } else {
            diagnostic("Unsupported or duplicate write option: ", arg);
            return 2;
        }
    }
    if options.operation == 0 && empty_xmp_append {
        write_stderr("Nothing to do.\n");
        return 1;
    }
    if paths.len == 0 || options.operation == 0 {
        write_stderr("A supported tag assignment and an input file are required\n");
        return 2;
    }
    var split_xmp: XmpAssignment[>..] = [];
    if separator_index >= 0 && !split_xmp_assignments(xmp[..], args[separator_index], split_xmp) {
        write_stderr("Invalid or oversized XMP list assignment\n");
        return 2;
    }
    if preserve != 0 {
        if !strip_all {
            write_stderr("JPEG group exclusions require -all=\n");
            return 2;
        }
        options.blocks &= ~preserve;
    }
    var jpeg_copy: u8[>..] = [];
    var png_copy: u8[>..] = [];
    var webp_copy: u8[>..] = [];
    var jpeg_groups = 0;
    var png_groups = 0;
    var webp_groups = 0;
    var jpeg_format_error = false;
    var invalid_xmp = false;
    var copied_exif_data: u8[>..] = [];
    var copied_exif_values: ExifCopyValue[>..] = [];
    if copying {
        let source = args[source_index];
        if options.blocks == 0 {
            if exif_selectors.len == 0 {
                write_stderr("Select an EXIF, XMP, ICC_Profile or Comment block or an IFD0 tag for -tagsFromFile\n");
                return 2;
            }
            options.operation = WRITE_EXIF_COPY;
        } else if exif_selectors.len > 0 {
            write_stderr("Cannot combine IFD0 tags and metadata blocks in one -tagsFromFile operation\n");
            return 2;
        }
        var source_size: i64 = 0;
        let fd = exiftoose_open(source, source_size);
        if fd < 0 {
            if fd == -2 {
                write_stderr(str("File '", source, "' does not exist for -tagsFromFile option\n"));
            } else {
                diagnostic("Error: File is unreadable - ", source);
            }
            return 1;
        }
        let reader = Reader { fd: fd, start: 0, size: source_size };
        if options.operation == WRITE_EXIF_COPY {
            let warning = collect_exif_copy(reader, source, exif_selectors[..], numeric_copy,
                                            copied_exif_data, copied_exif_values);
            if warning.len > 0 { diagnostic(warning, source); }
        } else {
            prepare_packet_copy(reader, options.blocks, jpeg_copy, png_copy, webp_copy,
                                jpeg_groups, png_groups, webp_groups, jpeg_format_error, invalid_xmp);
        }
        exiftoose_close(fd);
        if jpeg_format_error {
            diagnostic("Warning: JPEG format error - ", source);
            jpeg_groups = 0;
        }
        if invalid_xmp { diagnostic("Warning: Invalid XMP data for XMP:XMP - ", source); }
        for field in copied_exif_values {
            let edit = ExifEdit { id: field.id, text: copied_exif_data[field.start..field.end],
                                  orientation: field.orientation, requires_exif: false, remove: false };
            queue_exif_edit(edits, edit);
        }
        if !invalid_xmp && edits.len == 0 && jpeg_groups == 0 && png_groups == 0 && webp_groups == 0 {
            diagnostic("Warning: No writable tags set from ", source);
        }
    }
    let copy = PacketCopy { jpeg_groups: jpeg_groups, png_groups: png_groups, webp_groups: webp_groups,
                            jpeg: jpeg_copy[..], png: png_copy[..], webp: webp_copy[..] };
    let xmp_fields = if separator_index >= 0 { split_xmp[..] } else { xmp[..] };
    let fields = MetadataFields { exif: edits[..], png_exif: png_exif[..], png_text: png_text[..],
                                  xmp: xmp_fields, iptc: iptc[..] };
    var updated = 0;
    var unchanged = 0;
    var failed = 0;
    let uses_write_summary = options.operation == WRITE_JPEG_BLOCKS || options.operation == WRITE_JPEG_STRIP ||
                             options.operation == WRITE_PACKET_COPY || options.operation == WRITE_EXIF ||
                             options.operation == WRITE_XMP_FIELDS || options.operation == WRITE_IPTC_FIELDS ||
                             options.operation == WRITE_EXIF_COPY;
    for path in paths {
        let result = if copying && edits.len == 0 && jpeg_groups == 0 && png_groups == 0 && webp_groups == 0 {
                         unchanged_copy_target(path)
                     }
                     else { write_file_metadata(path, options, value, copy, fields) };
        if result == 0 || result == 1 { updated += 1; }
        if result == 2 { unchanged += 1; }
        if result < 0 {
            if result != -3 {
                let message = if result == -2 && uses_write_summary { "Error: File not found - " }
                              else { "Error: Could not apply metadata update - " };
                diagnostic(message, path);
            }
            failed += 1;
        } else if result == 1 {
            diagnostic("Error: File updated but directory sync failed - ", path);
            failed += 1;
        }
    }
    print("    ", updated, " image files updated");
    if unchanged > 0 { print("    ", unchanged, " image files unchanged"); }
    if failed > 0 {
        if uses_write_summary {
            print("    ", failed, " files weren't updated due to errors");
        } else {
            write_stderr(str("    ", failed, " files could not be updated\n"));
        }
    }
    return if failed == 0 { 0 } else { 1 };
}
