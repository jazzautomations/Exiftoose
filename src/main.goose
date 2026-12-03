import os;
import json;
import .reader;
import .output;
import .tiff;
import .jpeg;
import .png;
import .gif;
import .writer;
import .xmp;
import .riff;
import .png_text;
import .text_output;
import .iptc;
import .icc;
import .bmff;
import .flac;
import .ogg;
import .mp3;
import .pdf;
import .raw_tiff;
import .raf;
import .fuji_makernote;
import .pentax_makernote;
import .panasonic_ifd;
import .panasonic_preview;
import .raw_preview;
import .camera_notes;
import .scan;

extern fn getchar() -> i32;

fn run_probe(path: const u8[:]) -> i64 {
    var data: u8[>..] = [];
    var size: i64 = 0;
    let fd = exiftoose_open(path, size);
    if fd < 0 {
        write_stderr("cannot read input file\n");
        return 1;
    }
    let reader = Reader { fd: fd, start: 0, size: size };
    let ok = read_at(reader, 0, min(size, 40), data);
    exiftoose_close(fd);
    if !ok {
        write_stderr("cannot read input file\n");
        return 1;
    }
    print(probe(data));
    return 0;
}

fn extract(reader: Reader, path: const u8[:], out: u8[>..]&, keys: EmittedTag[>..]&,
           options: Options, tags: u8[:][:]) -> i64 {
    var head: u8[>..] = [];
    if !read_at(reader, 0, min(reader.size, 40), head) { return 1; }
    var format = probe(head);
    var orientation = no_orientation();
    var valid = false;
    var extended = false;
    var mime: u8[>..] = [];
    if format == "JPEG" {
        mime.append("image/jpeg");
        valid = read_jpeg(reader, out, keys, options, tags, orientation, true);
    } else if format == "RAF" {
        mime.append("image/x-fujifilm-raf");
        valid = read_raf(reader, out, keys, options, tags);
    } else if format == "ORF" || format == "RAW" || format == "RW2" {
        if format == "RW2" && filename_extension(path, "RWL") { format = "RWL"; }
        mime.append(if format == "ORF" { "image/x-olympus-orf" }
                    else if format == "RW2" { "image/x-panasonic-rw2" }
                    else if format == "RWL" { "image/x-leica-rwl" } else { "image/x-raw" });
        valid = read_tiff(reader, out, keys, options, tags, orientation, "");
        if valid && format != "ORF" {
            valid = read_panasonic_preview(reader, head, out, keys, options, tags);
        }
    } else if format == "TIFF" {
        format = tiff_file_type(reader, head, path);
        mime.append(raw_tiff_mime(format));
        valid = read_tiff(reader, out, keys, options, tags, orientation, "");
        if valid { valid = read_raw_tiff_preview(reader, head, format, out, keys, options, tags); }
    } else if format == "PNG" {
        mime.append("image/png");
        valid = read_png(reader, out, keys, options, tags, orientation);
    } else if format == "GIF" {
        mime.append("image/gif");
        valid = read_gif(reader, out, keys, options, tags);
    } else if format == "WEBP" || format == "WAV" {
        mime.append(if format == "WEBP" { "image/webp" } else { "audio/x-wav" });
        valid = read_riff(reader, format == "WEBP", out, keys, options, tags, orientation, extended);
    } else if format == "MP4" || format == "MOV" || format == "M4A" ||
              format == "AVIF" || format == "HEIC" || format == "HEIF" {
        let still = format == "AVIF" || format == "HEIC" || format == "HEIF";
        mime.append(if format == "MP4" { "video/mp4" } else if format == "MOV" { "video/quicktime" }
                    else if format == "M4A" { "audio/mp4" } else if format == "AVIF" { "image/avif" }
                    else if format == "HEIC" { "image/heic" } else { "image/heif" });
        valid = read_bmff(reader, still, out, keys, options, tags);
    } else if format == "OGG" {
        mime.append("audio/ogg");
        var opus = false;
        valid = read_ogg(reader, opus, out, keys, options, tags);
        if opus { format = "OPUS"; }
    } else if format == "MP3" {
        mime.append("audio/mpeg");
        valid = read_mp3(reader, out, keys, options, tags);
    } else if format == "FLAC" {
        mime.append("audio/flac");
        valid = read_flac(reader, out, keys, options, tags);
    } else if format == "PDF" {
        mime.append("application/pdf");
        valid = read_pdf(reader, out, keys, options, tags);
    } else if format == "ICC" {
        mime.append("application/vnd.iccprofile");
        var profile: u8[>..] = [];
        valid = read_packet(reader, 0, reader.size, profile) && read_icc(profile, out, keys, options, tags);
    } else if looks_like_xml(head) {
        var packet: u8[>..] = [];
        if !read_packet(reader, 0, reader.size, packet) ||
           !read_xmp(packet, out, keys, options, tags) { return 2; }
        format = "XMP";
        mime.append("application/rdf+xml");
        valid = true;
    } else {
        return 2;
    }
    if !valid { return 1; }
    let display_type = if extended { "Extended WEBP" } else { format };
    emit_tag(out, keys, options, tags, "File", "FileType", 0, display_type, false);
    let suffix = if format == "JPEG" { "JPG" } else if format == "TIFF" { "TIF" } else { format };
    let extension = suffix_case(suffix, options.numeric);
    emit_tag(out, keys, options, tags, "File", "FileTypeExtension", 0, extension, false);
    emit_tag(out, keys, options, tags, "File", "MIMEType", 0, mime[..], false);
    return 0;
}

fn suffix_case(format: const u8[:], numeric: bool) -> u8[>..] {
    var suffix: u8[>..] = [];
    for c in format {
        suffix.push(if !numeric && c >= 'A' && c <= 'Z' { c + 32 } else { c });
    }
    return suffix;
}

fn extract_path(path: const u8[:], options: Options, tags: u8[:][:], started: bool, batch: bool) -> bool {
    var size: i64 = 0;
    let fd = exiftoose_open(path, size);
    if fd < 0 {
        let message = if fd == -2 { "Error: File not found - " }
                      else { "Error: File is unreadable - " };
        diagnostic(message, path);
        return false;
    }

    var out: u8[>..] = [];
    if options.json {
        out.append("{\n  \"SourceFile\": ");
        var valid_path: u8[>..] = [];
        append_utf8(valid_path, path);
        json::format_string(out, valid_path);
    }
    var keys: EmittedTag[>..] = [];
    let reader = Reader { fd: fd, start: 0, size: size };
    var source_options = options;
    source_options.source_path = path;
    let status = extract(reader, path, out, keys, source_options, tags);
    if status != 0 {
        exiftoose_close(fd);
        let message = if status == 1 { "Error: Invalid or unreadable metadata - " }
                      else { "Error: Unsupported file type - " };
        diagnostic(message, path);
        return false;
    }
    if options.json {
        out.append("\n}");
        write_stdout(if started { ",\n" } else { "[" });
        write_stdout(out);
    } else {
        if batch && !options.binary { write_stdout(str("======== ", path, "\n")); }
        if !render_text(reader, out, keys, options, tags) {
            exiftoose_close(fd);
            diagnostic("Error: Invalid or unreadable metadata - ", path);
            return false;
        }
    }
    exiftoose_close(fd);
    return true;
}

fn read_batch_file(path: const u8[:], options: Options, tags: u8[:][:], batch: ReadBatch&) {
    if extract_path(path, options, tags, batch.files > 0, batch.show_paths) { batch.files += 1; }
    else { batch.failed += 1; }
}

recursive fn read_directory(path: const u8[:], scan: ScanOptions, options: Options, tags: u8[:][:],
                            ancestors: DirectoryId[:], depth: i64, batch: ReadBatch&) {
    var buffer: u8[8192] = [0; 8192];
    if ignored_name(scan, path) || depth >= ancestors.len { return; }
    if path.len == 0 || path.len >= buffer.len - 1 {
        diagnostic("Error opening directory ", path);
        return;
    }
    var device: u64 = 0;
    var inode: u64 = 0;
    let handle = exiftoose_open_dir(path, device, inode);
    if handle == 0 {
        diagnostic("Error opening directory ", path);
        return;
    }
    for ancestor in ancestors[..depth] {
        if ancestor.device == device && ancestor.inode == inode {
            exiftoose_close_dir(handle);
            return;
        }
    }
    ancestors[depth] = DirectoryId { device: device, inode: inode };
    batch.directories += 1;
    let skip_links = ignored_name(scan, "SYMLINKS");
    let skip_hidden = ignored_name(scan, "HIDDEN");
    var prefix = path.len;
    for byte, index in path { buffer[index] = byte; }
    if path[path.len - 1] != '/' {
        buffer[prefix] = '/';
        prefix += 1;
    }
    while true {
        let next = exiftoose_next_name(handle, buffer[prefix..]) as i64;
        if next < 0 { diagnostic("Error reading directory ", path); }
        if next <= 0 { break; }
        let name = buffer[prefix..prefix + next];
        if name == "." || name == ".." { continue; }
        let entry = buffer[..prefix + next];
        var link: u8 = 0;
        let kind = exiftoose_path_kind(entry, link);
        let hidden = name[0] == '.';
        if kind == 2 {
            if scan.recurse && (!hidden || scan.dot_directories) &&
               !(skip_links && link != 0) && !ignored_name(scan, name[..]) {
                read_directory(entry, scan, options, tags, ancestors, depth + 1, batch);
            }
        } else if kind == 1 && !(hidden && skip_hidden) {
            let extension = scan_extension(name[..]);
            let selection = extension_match(scan, extension);
            if selection == 1 || (selection == 2 && supported_scan_extension(extension)) {
                read_batch_file(entry, options, tags, batch);
            }
        }
    }
    exiftoose_close_dir(handle);
}

fn supported_tag_name(name: const u8[:]) -> bool {
    for field in ["EXIF", "XMP", "ICC_Profile", "PreviewImage", "PreviewImageStart", "PreviewImageLength",
                  "JpgFromRaw", "JpgFromRawStart", "JpgFromRawLength", "ThumbnailImage",
                  "ThumbnailOffset", "ThumbnailLength"] {
        if same_tag(field, name) { return true; }
    }
    for field in ["FileType", "FileTypeExtension", "MIMEType", "BitDepth", "ColorType", "Compression", "Filter",
                  "Interlace", "PixelsPerUnitX", "PixelsPerUnitY", "PixelUnits", "GIFVersion",
                  "HasColorMap", "ColorResolutionDepth", "BitsPerPixel", "BackgroundColor",
                  "AnimationIterations", "Duration"] {
        if same_tag(field, name) { return true; }
    }
    for tag in TIFF_TAGS {
        if same_tag(tag.name, name) { return true; }
    }
    for tag in CAMERA_RATIONALS {
        if same_tag(tag.name, name) { return true; }
    }
    if same_tag(name, "CodedCharacterSet") { return true; }
    for field in IPTC_TAGS {
        if same_tag(field.name, name) { return true; }
    }
    if same_tag(name, "PDFVersion") || same_tag(name, "Linearized") || same_tag(name, "PageCount") {
        return true;
    }
    for field in ["MakerNoteVersion", "Quality", "WhiteBalance", "FocusMode", "SerialNumber",
                  "CanonImageType", "CanonFirmwareVersion", "ImageType", "FirmwareVersion",
                  "FileNumber", "OwnerName", "WhiteBalanceFineTune"] {
        if same_tag(field, name) { return true; }
    }
    for field in RAW_TAGS {
        if same_tag(field, name) { return true; }
    }
    for field in RAF_FIELDS {
        if same_tag(field, name) { return true; }
    }
    for field in FUJI_NOTE_FIELDS {
        if same_tag(field.name, name) { return true; }
    }
    for field in PANASONIC_RAW_FIELDS {
        if same_tag(field.name, name) { return true; }
    }
    for field in OLYMPUS_NOTE_FIELDS {
        if same_tag(field.name, name) { return true; }
    }
    for field in PANASONIC_NOTE_FIELDS {
        if same_tag(field.name, name) { return true; }
    }
    for field in PDF_INFO_FIELDS {
        if same_tag(field.name, name) { return true; }
    }
    for field in MP3_TAGS {
        if same_tag(field, name) { return true; }
    }
    for field in OGG_TAGS {
        if same_tag(field, name) { return true; }
    }
    for field in FLAC_TAGS {
        if same_tag(field, name) { return true; }
    }
    for field in VORBIS_FIELDS {
        if same_tag(field.name, name) { return true; }
    }
    for field in BMFF_TAGS {
        if same_tag(field, name) { return true; }
    }
    for field in ICC_TAGS {
        if same_tag(field, name) { return true; }
    }
    for field in JPEG_TAGS {
        if same_tag(field, name) { return true; }
    }
    for field in RIFF_TAGS {
        if same_tag(field, name) { return true; }
    }
    for field in RIFF_INFO {
        if same_tag(field.name, name) { return true; }
    }
    for field in PNG_TEXT_TAGS {
        if named_or_localized(name, field) { return true; }
    }
    for field in XMP_TAGS {
        if named_or_localized(name, field.name) { return true; }
    }
    for field in GPS_TAGS {
        if same_tag(field, name) { return true; }
    }
    return false;
}

fn supported_tag(selector: const u8[:]) -> bool {
    let split = group_separator(selector);
    if split < 0 { return supported_tag_name(selector); }
    for field in XMP_TAGS {
        if same_tag(selector[..split], field.group) || same_tag(selector[..split], "XMP") {
            return same_tag(selector[split+1..], "all") || supported_tag_name(selector[split+1..]);
        }
    }
    if group_track(selector[..split]) || raw_directory_group(selector[..split]) {
        return same_tag(selector[split + 1..], "all") || supported_tag_name(selector[split + 1..]);
    }
    for group in ["File", "EXIF", "Nikon", "Canon", "Sony", "FujiFilm", "Olympus", "Panasonic", "RAF", "RAF2", "PDF", "MPEG", "ID3v2_2", "ID3v2_3", "ID3v2_4", "FLAC", "Vorbis", "Opus", "QuickTime", "ItemList", "UserData", "JFIF", "IPTC", "ICC_Profile", "ICC-header", "PNG", "PNG-pHYs", "GIF", "RIFF", "IFD0", "IFD1", "IFD", "ExifIFD", "GPS", "Composite"] {
        if same_tag(selector[..split], group) {
            return same_tag(selector[split + 1..], "all") || supported_tag_name(selector[split + 1..]);
        }
    }
    return false;
}

fn usage() {
    write_stderr("usage: exiftoose [-j] [-b] [-s] [-G1] [-a] [-n] [-e] [-sep STR] [-r[.]] [-ext EXT] [-TAG ...] [--] FILE|DIR ...\n");
    write_stderr("       exiftoose --probe FILE\n");
    write_stderr("       exiftoose [-P] [-overwrite_original] -Orientation#=1..8 FILE ...\n");
    write_stderr("       exiftoose [-P] [-overwrite_original] -Comment=TEXT JPEG ...\n");
    write_stderr("       exiftoose [-P] [-overwrite_original] -PDF:Title=TEXT PDF ...\n");
    write_stderr("       exiftoose -stay_open True -@ -\n");
}

fn run_cli(a: u8[:][:]) -> i64 {
    if a.len == 3 && a[1] == "--probe" { return run_probe(a[2]); }
    if a.len == 2 && a[1] == "-ver" { print("0.1.0-dev"); return 0; }

    if has_metadata_assignment(a[1..]) {
        return write_metadata_batch(a[1..]);
    }

    var options = Options { numeric: false, grouped: false, duplicates: false,
                            composites: true, json: false, binary: false, short: 0, source_path: "",
                            custom_separator: false, list_separator: "", binary_separator: "",
                            binary_terminator: "" };
    var raw_separator: u8[>..] = [];
    var raw_terminator: u8[>..] = [];
    var paths: u8[:][>..] = [];
    var tags: u8[:][>..] = [];
    var extensions: ExtensionRule[>..] = [];
    var ignored: u8[:][>..] = [];
    var recurse = false;
    var dot_directories = false;
    var allow_list = false;
    var options_open = true;
    var index = 1;
    while index < a.len {
        let arg = a[index];
        index += 1;
        if !options_open || arg.len == 0 || arg[0] != '-' { paths.push(arg); continue; }
        if arg == "--" { options_open = false; continue; }
        if is_list_separator_option(arg) {
            if index == a.len {
                write_stderr("Expecting list item separator for -sep option\n");
                return 1;
            }
            let separator = a[index];
            index += 1;
            if options.custom_separator {
                raw_terminator = [];
                decode_binary_separator(separator, raw_terminator);
            } else {
                decode_binary_separator(separator, raw_separator);
            }
            options.custom_separator = true;
            options.list_separator = separator;
            continue;
        }
        if same_tag(arg, "-r") || same_tag(arg, "-recurse") ||
           same_tag(arg, "-r.") || same_tag(arg, "-recurse.") {
            recurse = true;
            dot_directories = arg[arg.len - 1] == '.';
            continue;
        }
        if same_tag(arg, "-i") || same_tag(arg, "-ignore") {
            if index == a.len { write_stderr("Expecting directory name for -i option\n"); return 1; }
            ignored.push(a[index]);
            index += 1;
            continue;
        }
        let only = same_tag(arg, "-ext") || same_tag(arg, "-extension");
        let include = same_tag(arg, "-ext+") || same_tag(arg, "-extension+");
        let exclude = same_tag(arg, "--ext") || same_tag(arg, "--extension");
        if only || include || exclude {
            if index == a.len { write_stderr("Expecting extension for -ext option\n"); return 1; }
            let value = a[index];
            index += 1;
            let start = if value.len > 0 && value[0] == '.' { 1 } else { 0 };
            extensions.push(ExtensionRule { extension: value[start..], accept: !exclude });
            allow_list = allow_list || only;
            continue;
        }
        if arg == "-j" || arg == "-json" { options.json = true; continue; }
        if same_tag(arg, "-b") || same_tag(arg, "-binary") { options.binary = true; continue; }
        if arg == "-G1" { options.grouped = true; continue; }
        if same_tag(arg, "-a") || same_tag(arg, "-duplicates") { options.duplicates = true; continue; }
        if arg == "-n" { options.numeric = true; continue; }
        if arg == "-e" { options.composites = false; continue; }
        if arg == "-s" { options.short = min(options.short + 1, 3); continue; }
        if arg == "-s1" { options.short = 1; continue; }
        if arg == "-s2" || arg == "-S" { options.short = 2; continue; }
        if arg == "-s3" { options.short = 3; continue; }
        if arg.len > 1 && arg[1] != '-' && supported_tag(arg[1..]) {
            tags.push(arg[1..]);
            continue;
        }
        diagnostic("Unsupported option or tag: ", arg);
        return 2;
    }
    if paths.len == 0 { usage(); return 2; }
    options.binary_separator = raw_separator[..];
    options.binary_terminator = raw_terminator[..];
    let raw_binary = options.binary && !options.json;
    if raw_binary { options.numeric = true; }

    let scan = ScanOptions { recurse: recurse, dot_directories: dot_directories,
                             allow_list: allow_list, extensions: extensions[..], ignored: ignored[..] };
    var batch = ReadBatch { files: 0, failed: 0, directories: 0, show_paths: paths.len > 1 };
    var ancestors: DirectoryId[128] = [DirectoryId { device: 0, inode: 0 }; 128];
    var filtered = false;
    var accepted = false;
    for path in paths {
        var link: u8 = 0;
        let kind = exiftoose_path_kind(path, link);
        if kind == 2 {
            accepted = true;
            batch.show_paths = true;
            read_directory(path, scan, options, tags[..], ancestors[..], 0, batch);
        } else if kind == 1 && extension_match(scan, scan_extension(path[last_separator(path) + 1..])) == 0 {
            filtered = true;
        } else {
            accepted = accepted || kind == 1;
            read_batch_file(path, options, tags[..], batch);
        }
    }
    if filtered && !accepted { write_stderr("No file with specified extension\n"); }
    if options.json && batch.files > 0 { write_stdout("]\n"); }
    if !raw_binary && batch.directories > 0 {
        print_scan_count(options.json, batch.directories, " directories scanned");
    }
    if !raw_binary && (batch.directories > 0 || (batch.files > 0 && batch.files + batch.failed > 1)) {
        print_scan_count(options.json, batch.files, " image files read");
    }
    if !raw_binary && batch.failed > 0 && (batch.show_paths && (extensions.len == 0 || accepted)) {
        print_scan_count(options.json, batch.failed, " files could not be read");
    }
    if batch.failed > 0 || (filtered && !accepted) { return 1; }
    return 0;
}

fn is_execute(line: const u8[:]) -> bool {
    if line.len < 8 { return false; }
    if line[..8] != "-execute" { return false; }
    for c in line[8..] { if c < '0' || c > '9' { return false; } }
    return true;
}

fn read_protocol_line(line: u8[>..]&) -> i32 {
    line = [];
    while true {
        let ch = getchar();
        if ch < 0 { return if line.len > 0 { 1 } else { 0 }; }
        if ch == 10 { break; }
        if line.len >= 1048576 { return -1; }
        line.push(ch as u8);
    }
    if line.len > 0 && line[line.len - 1] == 13 { line.pop(); }
    return 1;
}

fn run_stay_open() -> i64 {
    var command: u8[:][>..] = [];
    var storage: u8[>..] = [];
    command.push(storage[..]); // run_cli follows the conventional argv[0] layout.
    var line: u8[>..] = [];
    var total_bytes: i64 = 0;
    var terminating = false;
    while true {
        let got = read_protocol_line(line);
        if got < 0 {
            write_stderr("stay_open argument line exceeds 1 MiB limit\n");
            return 2;
        }
        if got <= 0 { break; }
        if line.len == 0 { continue; }
        total_bytes += line.len;
        if total_bytes > 8388608 {
            write_stderr("stay_open command exceeds 8 MiB limit\n");
            return 2;
        }
        if same_tag(line[..], "-stay_open") {
            var value: u8[>..] = [];
            let value_read = read_protocol_line(value);
            if value_read < 0 {
                write_stderr("stay_open argument line exceeds 1 MiB limit\n");
                return 2;
            }
            if value_read <= 0 { break; }
            total_bytes += value.len;
            if same_tag(value[..], "False") {
                terminating = true;
                break;
            }
            if !same_tag(value[..], "True") {
                var start = storage.len;
                storage.append(line[..]);
                command.push(storage[start..]);
                start = storage.len;
                storage.append(value[..]);
                command.push(storage[start..]);
            }
            continue;
        }
        if is_execute(line[..]) {
            if command.len > 1 {     run_cli(command[..]); }
            command = [];
            storage = [];
            command.push(storage[..]);
            total_bytes = 0;
            if line.len == 8 { write_stdout("{ready}\n"); }
            else { write_stdout(str("{ready", line[8..], "}\n")); }
                flush_stdout();
            continue;
        }
        let start = storage.len;
        storage.append(line[..]);
        command.push(storage[start..]);
    }
    if command.len > 1 || terminating {
        if command.len > 1 {     run_cli(command[..]); }
            flush_stdout();
    }
    return 0;
}

fn main() {
    let a = args();
    if a.len == 5 && ((a[1] == "-stay_open" && same_tag(a[2], "True") && a[3] == "-@" && a[4] == "-") ||
       (a[1] == "-@" && a[2] == "-" && a[3] == "-stay_open" && same_tag(a[4], "True"))) {
        exit(run_stay_open());
    }
    exit(run_cli(a));
}
