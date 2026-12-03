import os;
import .output;

extern fn exiftoose_path_kind(path: const u8[:], link: u8&) -> i32;
extern fn exiftoose_open_dir(path: const u8[:], device: u64&, inode: u64&) -> u64;
extern fn exiftoose_next_name(handle: u64, name: u8[:]) -> i32;
extern fn exiftoose_close_dir(handle: u64);

struct ExtensionRule {
    extension: u8[:],
    accept: bool,
}

struct ScanOptions {
    recurse: bool,
    dot_directories: bool,
    allow_list: bool,
    extensions: ExtensionRule[:],
    ignored: u8[:][:],
}

struct DirectoryId {
    device: u64,
    inode: u64,
}

struct ReadBatch {
    files: i64,
    failed: i64,
    directories: i64,
    show_paths: bool,
}

fn last_separator(path: const u8[:]) -> i64 {
    var index = path.len;
    while index > 0 {
        index -= 1;
        if path[index] == '/' { return index; }
    }
    return -1;
}

fn scan_extension(name: const u8[:]) -> const u8[:] {
    var index = name.len;
    while index > 0 {
        index -= 1;
        if name[index] == '.' { return name[index + 1..]; }
    }
    return "";
}

// Return 0 for a rejection, 1 for an explicit match and 2 for a default match.
fn extension_match(options: ScanOptions, extension: const u8[:]) -> i32 {
    var fallback: i32 = if options.allow_list { 0 } else { 2 };
    for rule in options.extensions {
        if rule.extension == "*" { fallback = if rule.accept { 1 } else { 0 }; }
    }
    for rule in options.extensions {
        if same_tag(rule.extension, extension) { fallback = if rule.accept { 1 } else { 0 }; }
    }
    return fallback;
}

fn supported_scan_extension(extension: const u8[:]) -> bool {
    for suffix in ["JPG", "JPEG", "JPE", "JFIF", "TIF", "TIFF", "PNG", "GIF", "WEBP", "WAV",
                   "ICC", "ICM", "XMP", "MOV", "MP4", "M4A", "M4V", "HEIC", "HEIF", "AVIF",
                   "FLAC", "OGG", "OGA", "OPUS", "MP3", "PDF", "DNG", "CR2", "NEF", "NRW", "ARW",
                   "PEF", "SRW", "ERF", "DCR", "MOS", "3FR", "FFF", "SR2", "SRF", "KDC", "MEF", "IIQ", "GPR",
                   "RAF", "ORF", "ORI", "RAW", "RW2", "RWL"] {
        if same_tag(extension, suffix) { return true; }
    }
    return false;
}

fn ignored_name(scan: ScanOptions, name: const u8[:]) -> bool {
    for ignore in scan.ignored {
        if name == ignore { return true; }
    }
    return false;
}

fn print_scan_count(json: bool, count: i64, suffix: const u8[:]) {
    let digits = str(count);
    let spaces = "     ";
    let line = str(spaces[..max(0, 5 - digits.len)], digits, suffix, "\n");
    if json { write_stderr(line); } else { write_stdout(line); }
}
