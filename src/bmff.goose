import .reader;
import .output;
import .bmff_atoms;
import .heif;

let MAX_ATOMS = 65536;
let MAX_ATOM_DEPTH = 16;
let BMFF_TAGS = ["MajorBrand", "MinorVersion", "CompatibleBrands", "MovieHeaderVersion",
                 "CreateDate", "ModifyDate", "TimeScale", "Duration", "TrackHeaderVersion",
                 "TrackCreateDate", "TrackModifyDate", "TrackID", "TrackDuration",
                 "MediaHeaderVersion", "MediaCreateDate", "MediaModifyDate", "MediaTimeScale",
                 "MediaDuration", "HandlerType", "HandlerDescription", "CompressorID", "AudioFormat",
                 "Title", "Artist", "Album", "AlbumArtist", "Comment", "Description", "Encoder", "Copyright"];

struct Movie {
    scale: i64,
    tracks: i64,
    saw_ftyp: bool,
    saw_header: bool,
    image: bool,
    saw_image: bool,
}

struct Track {
    duration: i64,
    media_scale: i64,
    kind: u8[4],
}

fn new_track() -> Track {
    return Track { duration: -1, media_scale: 0, kind: [0; 4] };
}

fn brand_label(code: const u8[:]) -> const u8[:] {
    if code == "isom" { return "MP4 Base Media v1 [IS0 14496-12:2003]"; }
    if code == "iso2" { return "MP4 Base Media v2 [ISO 14496-12:2005]"; }
    if code == "mp41" { return "MP4 v1 [ISO 14496-1:ch13]"; }
    if code == "mp42" { return "MP4 v2 [ISO 14496-14]"; }
    if code == "M4A " { return "Apple iTunes AAC-LC (.M4A) Audio"; }
    if code == "qt  " { return "Apple QuickTime (.MOV/QT)"; }
    if code == "avif" { return "AV1 Image File Format (.AVIF)"; }
    if code == "heic" { return "High Efficiency Image Format HEVC still image (.HEIC)"; }
    if code == "mif1" || code == "heix" { return "High Efficiency Image Format still image (.HEIF)"; }
    return code;
}

fn read_brands(box: Reader, out: u8[>..]&, keys: EmittedTag[>..]&,
               options: Options, tags: u8[:][:]) -> bool {
    var data: u8[>..] = [];
    if box.size < 8 || box.size > 4096 || (box.size & 3) != 0 ||
       !read_at(box, 0, box.size, data) { return false; }
    let brand = if options.numeric { data[..4] } else { brand_label(data[..4]) };
    plain_bytes(out, keys, options, tags, "QuickTime", "MajorBrand", brand);
    let minor = str(uint16(data, 4, false), ".", data[6], ".", data[7]);
    emit_tag(out, keys, options, tags, "QuickTime", "MinorVersion", 0, minor, false);
    if box.size > 8 && start_tag(out, keys, options, tags, "QuickTime", "CompatibleBrands") {
        var joined: u8[>..] = [];
        if writes_list_array(options) { out.push('['); }
        for i in (box.size - 8) / 4 {
            var text: u8[>..] = [];
            append_utf8(text, data[8 + i * 4..12 + i * 4]);
            append_list_item(out, joined, options, text, i == 0);
        }
        finish_list(out, joined, options);
    }
    return true;
}

fn bmff_date(seconds: i64) -> u8[>..] {
    if seconds <= 0 || seconds >= 255485145600 { return str("0000:00:00 00:00:00"); }
    var days = seconds / 86400;
    let cycles = days / 146097;
    var year = 1904 + 400 * cycles;
    days %= 146097;
    var month = 1;
    var year_days = 365;
    for i in 400 {
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
        year_days = if leap { 366 } else { 365 };
        if days < year_days { break; }
        days -= year_days;
        year += 1;
    }
    let months = [31, year_days - 337, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
    for length in months {
        if days < length { break; }
        days -= length;
        month += 1;
    }

    var text: u8[>..] = [];
    text.append(str(year));
    let values = [month, days + 1, (seconds / 3600) % 24, (seconds / 60) % 60, seconds % 60];
    for value, i in values {
        text.push(if i == 2 { ' ' } else { ':' });
        if value < 10 { text.push('0'); }
        text.append(str(value));
    }
    return text;
}

fn timed_header(kind: const u8[:], box: Reader, movie: Movie&, track: Track&, group: const u8[:],
                out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    var data: u8[>..] = [];
    if !read_at(box, 0, min(box.size, 112), data) || data.len < 20 || data[0] > 1 { return false; }
    let version = data[0];
    let bytes = if version == 0 { 4 } else { 8 };
    let at = 4 + 2 * bytes;
    let minimum = if kind == "tkhd" { if version == 0 { 84 } else { 96 } }
                  else if kind == "mvhd" { if version == 0 { 100 } else { 112 } }
                  else { if version == 0 { 24 } else { 36 } };
    if data.len < minimum { return false; }
    let create = bmff_date(be_integer(data, 4, bytes));
    let modify = bmff_date(be_integer(data, 4 + bytes, bytes));
    if kind == "mvhd" {
        if movie.saw_header { return false; }
        movie.saw_header = true;
        movie.scale = uint32(data, at, false);
        emit_tag(out, keys, options, tags, group, "MovieHeaderVersion", version, "", true);
        emit_tag(out, keys, options, tags, group, "CreateDate", 0, create, false);
        emit_tag(out, keys, options, tags, group, "ModifyDate", 0, modify, false);
        emit_tag(out, keys, options, tags, group, "TimeScale", movie.scale, "", true);
        emit_scaled_duration(out, keys, options, tags, group, "Duration", be_integer(data, at + 4, bytes), movie.scale);
    } else if kind == "tkhd" {
        track.duration = be_integer(data, at + 8, bytes);
        emit_tag(out, keys, options, tags, group, "TrackHeaderVersion", version, "", true);
        emit_tag(out, keys, options, tags, group, "TrackCreateDate", 0, create, false);
        emit_tag(out, keys, options, tags, group, "TrackModifyDate", 0, modify, false);
        emit_tag(out, keys, options, tags, group, "TrackID", uint32(data, at, false), "", true);
        let width = uint32(data, minimum - 8, false);
        let height = uint32(data, minimum - 4, false);
        if width > 0 && height > 0 {
            emit_decimal(out, keys, options, tags, group, "ImageWidth", width / 65536.0, 12, false);
            emit_decimal(out, keys, options, tags, group, "ImageHeight", height / 65536.0, 12, false);
        }
    } else {
        track.media_scale = uint32(data, at, false);
        emit_tag(out, keys, options, tags, group, "MediaHeaderVersion", version, "", true);
        emit_tag(out, keys, options, tags, group, "MediaCreateDate", 0, create, false);
        emit_tag(out, keys, options, tags, group, "MediaModifyDate", 0, modify, false);
        emit_tag(out, keys, options, tags, group, "MediaTimeScale", track.media_scale, "", true);
        emit_scaled_duration(out, keys, options, tags, group, "MediaDuration",
                      be_integer(data, at + 4, bytes), track.media_scale);
    }
    return true;
}

fn handler_label(code: const u8[:]) -> const u8[:] {
    if code == "vide" { return "Video Track"; }
    if code == "soun" { return "Audio Track"; }
    if code == "pict" { return "Picture"; }
    if code == "mdir" { return "Metadata"; }
    if code == "mdta" { return "Metadata Tags"; }
    if code == "text" { return "Text"; }
    if code == "url " { return "URL"; }
    return code;
}

fn read_handler(box: Reader, track: Track&, group: const u8[:], media_handler: bool,
                out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    var data: u8[>..] = [];
    if box.size < 24 || box.size > 4096 || !read_at(box, 0, box.size, data) { return false; }
    let code = data[8..12];
    if media_handler { track.kind = [code[0], code[1], code[2], code[3]]; }
    let label = if options.numeric { code } else { handler_label(code) };
    plain_bytes(out, keys, options, tags, group, "HandlerType", label);
    if data.len > 24 {
        let pascal = data[4..8] == "mhlr" || data[4..8] == "dhlr";
        let name = if pascal && data[24] <= data.len - 25 { data[25..25 + data[24]] } else { data[24..] };
        let nul = byte_index(name, 0);
        let size = if nul >= 0 { nul } else { name.len };
        if size > 0 { plain_bytes(out, keys, options, tags, group, "HandlerDescription", name[..size]); }
    }
    return true;
}

fn read_sample_description(box: Reader, track: Track, group: const u8[:],
                           out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    var header: u8[>..] = [];
    if !read_at(box, 0, 8, header) { return false; }
    if uint32(header, 4, false) == 0 { return true; }
    var first: u8[>..] = [];
    if !read_at(box, 8, 8, first) || uint32(first, 0, false) < 8 ||
       !within(box.size, 8, uint32(first, 0, false)) { return false; }
    if track.kind[..] == "vide" {
        plain_bytes(out, keys, options, tags, group, "CompressorID", first[4..8]);
    } else if track.kind[..] == "soun" {
        plain_bytes(out, keys, options, tags, group, "AudioFormat", first[4..8]);
    }
    return true;
}

fn item_name(code: const u8[:]) -> const u8[:] {
    if code == "\xa9nam" { return "Title"; }
    if code == "\xa9ART" || code == "\xa9art" { return "Artist"; }
    if code == "\xa9alb" { return "Album"; }
    if code == "aART" { return "AlbumArtist"; }
    if code == "\xa9cmt" { return "Comment"; }
    if code == "\xa9des" || code == "desc" { return "Description"; }
    if code == "\xa9too" { return "Encoder"; }
    if code == "cprt" || code == "\xa9cpy" { return "Copyright"; }
    return "";
}

fn read_item_text(box: Reader, name: const u8[:], item_list: bool, budget: i64&,
                  out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    if item_list {
        var pos = 0;
        while pos < box.size {
            var item = Atom { code: [0; 4], payload: box };
            if !next_atom(box, pos, budget, item) { return false; }
            if item.code[..] != "data" { continue; }
            var data: u8[>..] = [];
            if item.payload.size < 8 || !read_packet(item.payload, 0, item.payload.size, data) { return false; }
            if uint32(data, 0, false) == 1 {
                let value = data[8..];
                let nul = byte_index(value, 0);
                plain_bytes(out, keys, options, tags, "ItemList", name,
                            value[..if nul < 0 { value.len } else { nul }]);
            }
        }
        return true;
    }
    var data: u8[>..] = [];
    if box.size < 4 || !read_packet(box, 0, box.size, data) { return false; }
    let size = uint16(data, 0, false);
    if !within(data.len, 4, size) { return false; }
    if size > 0 { plain_bytes(out, keys, options, tags, "UserData", name, data[4..4 + size]); }
    return true;
}

struct TrackTiming {
    index: i64,
    duration: i64,
}

fn track_group_bytes(index: i64) -> u8[8] {
    var name: u8[8] = ['T', 'r', 'a', 'c', 'k', 0, 0, 0];
    var at = 5;
    if index >= 100 { name[at] = '0' + ((index / 100) as u8); at += 1; }
    if index >= 10 { name[at] = '0' + (((index / 10) % 10) as u8); at += 1; }
    name[at] = '0' + ((index % 10) as u8);
    return name;
}

recursive fn scan_atoms(parent: Reader, initial: i64, level: i64, context: const u8[:], group: const u8[:],
              budget: i64&, movie: Movie&, track: Track&, timings: TrackTiming[>..]&,
              out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    if level > MAX_ATOM_DEPTH || initial > parent.size { return false; }
    var pos = initial;
    while pos < parent.size {
        var atom = Atom { code: [0; 4], payload: parent };
        if !next_atom(parent, pos, budget, atom) { return false; }
        let code = atom.code[..];
        let box = atom.payload;
        if code == "ftyp" && level == 0 {
            if movie.saw_ftyp || !read_brands(box, out, keys, options, tags) { return false; }
            movie.saw_ftyp = true;
        } else if code == "trak" && context == "moov" {
            movie.tracks += 1;
            if movie.tracks > 128 { return false; }
            let index = movie.tracks;
            let track_group = track_group_bytes(index);
            let name_len = if index >= 100 { 8 } else if index >= 10 { 7 } else { 6 };
            var child = new_track();
            if !scan_atoms(box, 0, level + 1, code, track_group[..name_len], budget, movie, child, timings,
                           out, keys, options, tags) { return false; }
            timings.push(TrackTiming { index: index, duration: child.duration });
        } else if (code == "mvhd" && context == "moov") ||
                  (code == "tkhd" && context == "trak") ||
                  (code == "mdhd" && context == "mdia") {
            if !timed_header(code, box, movie, track, group, out, keys, options, tags) { return false; }
        } else if code == "hdlr" && (context == "mdia" || context == "meta") {
            if !read_handler(box, track, group, context == "mdia", out, keys, options, tags) { return false; }
        } else if code == "stsd" && context == "stbl" {
            if !read_sample_description(box, track, group, out, keys, options, tags) { return false; }
        } else if context == "ilst" || context == "udta" {
            let name = item_name(code);
            if name.len > 0 && !read_item_text(box, name, context == "ilst", budget,
                                               out, keys, options, tags) { return false; }
        }
        if code == "moov" || code == "mdia" || code == "minf" || code == "stbl" ||
           code == "udta" || code == "ilst" || code == "meta" {
            var start = 0;
            if code == "meta" {
                var flags: u8[>..] = [];
                if !read_at(box, 0, 4, flags) { return false; }
                // ISO meta boxes carry a FullBox header. Legacy QuickTime can omit it.
                if flags[0] == 0 && uint32(flags, 0, false) <= 7 { start = 4; }
            }
            if movie.image && level == 0 && code == "meta" {
                if !read_heif(parent, box, start, budget, out, keys, options, tags) { return false; }
                movie.saw_image = true;
            }
            if !scan_atoms(box, start, level + 1, code, group, budget, movie, track, timings,
                           out, keys, options, tags) { return false; }
        }
    }
    return true;
}

fn group_track(group: const u8[:]) -> bool {
    if group.len < 6 || group.len > 8 || !same_tag(group[..5], "Track") { return false; }
    if group[5] < '1' || group[5] > '9' { return false; }
    for c in group[6..] {
        if c < '0' || c > '9' { return false; }
    }
    return true;
}

fn read_bmff(reader: Reader, image: bool, out: u8[>..]&, keys: EmittedTag[>..]&,
             options: Options, tags: u8[:][:]) -> bool {
    var movie = Movie { scale: 0, tracks: 0, saw_ftyp: false, saw_header: false, image: image, saw_image: false };
    var track = new_track();
    var timings: TrackTiming[>..] = [];
    var budget = MAX_ATOMS;
    if !scan_atoms(reader, 0, 0, "", "QuickTime", budget, movie, track, timings,
                   out, keys, options, tags) { return false; }
    for timing in timings {
        let group = str("Track", timing.index);
        emit_scaled_duration(out, keys, options, tags, group, "TrackDuration", timing.duration, movie.scale);
    }
    return if image { movie.saw_ftyp && movie.saw_image } else { movie.saw_header };
}
