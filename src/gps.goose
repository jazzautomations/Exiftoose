import math;
import .reader;
import .output;
import .rational;

let GPS_TAGS = ["GPSVersionID", "GPSLatitudeRef", "GPSLatitude", "GPSLongitudeRef",
                "GPSLongitude", "GPSAltitudeRef", "GPSAltitude", "GPSPosition",
                "GPSTimeStamp", "GPSDateStamp", "GPSDateTime", "GPSSatellites",
                "GPSStatus", "GPSMeasureMode", "GPSDOP", "GPSMapDatum",
                "GPSHPositioningError"];

fn gps_text(reader: Reader, entry: const u8[:], little: bool, limit: i64,
            out: u8[>..]&) -> bool {
    if uint16(entry, 2, little) != 2 { return false; }
    let length = uint32(entry, 4, little);
    if length <= 0 || length > limit { return false; }
    var bytes: u8[>..] = [];
    let offset = if length <= 4 { -1 } else { uint32(entry, 8, little) };
    if offset < 0 { bytes.append(entry[8..8 + length]); }
    else if offset < 8 || !read_at(reader, offset, length, bytes) { return false; }
    let nul = byte_index(bytes, 0);
    out.append(bytes[..if nul < 0 { bytes.len } else { nul }]);
    return true;
}

fn gps_unsigned_text(value: const u8[:]) -> i64 {
    var number = 0;
    if value.len == 0 { return -1; }
    for c in value {
        if c < '0' || c > '9' { return -1; }
        number = number * 10 + (c - '0');
    }
    return number;
}

fn gps_rational(reader: Reader, entry: const u8[:], little: bool) -> Rational {
    if uint16(entry, 2, little) != 5 || uint32(entry, 4, little) != 1 { return Rational { numerator: 0, denominator: 0 }; }
    let offset = uint32(entry, 8, little);
    if offset < 8 { return Rational { numerator: 0, denominator: 0 }; }
    var bytes: u8[>..] = [];
    if !read_at(reader, offset, 8, bytes) { return Rational { numerator: 0, denominator: 0 }; }
    return rational(bytes, 0, little, false);
}

struct Coordinate {
    value: f64,
    present: bool,
    ref: u8,
}

fn read_coordinate(bytes: const u8[:], little: bool, limit: f64) -> Coordinate {
    let degrees = rational(bytes, 0, little, false);
    let minutes = rational(bytes, 8, little, false);
    let seconds = rational(bytes, 16, little, false);
    if degrees.denominator == 0 || minutes.denominator == 0 || seconds.denominator == 0 {
        return Coordinate { value: 0.0, present: false, ref: 0 };
    }
    let value = ratio(degrees) + (ratio(minutes) + ratio(seconds) / 60.0) / 60.0;
    return Coordinate { value: value, present: value <= limit, ref: 0 };
}

fn coordinate_text(value: f64, ref: const u8[:]) -> u8[>..] {
    let hundredths = floor(value * 360000.0 + 0.5) as! i64;
    let degrees = hundredths / 360000;
    let minutes = (hundredths / 6000) % 60;
    let seconds = (hundredths % 6000) / 100;
    let fraction = hundredths % 100;
    let padding = if fraction < 10 { "0" } else { "" };
    return str(degrees, " deg ", minutes, "' ", seconds, ".", padding, fraction, "\"", ref);
}

fn direction_name(ref: u8) -> const u8[:] {
    if ref == 'N' { return "North"; }
    if ref == 'S' { return "South"; }
    if ref == 'E' { return "East"; }
    if ref == 'W' { return "West"; }
    return "";
}

fn signed_coord(coord: Coordinate) -> f64 {
    if coord.ref == 'S' || coord.ref == 'W' { return -coord.value; }
    return coord.value;
}

fn direction_suffix(ref: u8) -> const u8[:] {
    if ref == 'S' { return " S"; }
    if ref == 'N' { return " N"; }
    if ref == 'W' { return " W"; }
    return " E";
}

fn emit_coordinate(out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:],
                   name: const u8[:], ref_name: const u8[:], coord: Coordinate) {
    if options.composites && coord.present && coord.ref != 0 {
        if options.numeric {
            emit_decimal(out, keys, options, tags, "Composite", name, signed_coord(coord), 15, false);
        } else {
            let display = coordinate_text(coord.value, direction_suffix(coord.ref));
            emit_tag(out, keys, options, tags, "Composite", name, 0, display, false);
        }
    }
    if coord.ref != 0 {
        let code: u8[1] = [coord.ref];
        let display = if options.numeric { code[..] } else { direction_name(coord.ref) };
        emit_tag(out, keys, options, tags, "GPS", ref_name, 0, display, false);
    }
    if !coord.present { return; }
    if options.numeric {
        emit_decimal(out, keys, options, tags, "GPS", name, coord.value, 15, false);
    } else {
        let display = coordinate_text(coord.value, "");
        emit_tag(out, keys, options, tags, "GPS", name, 0, display, false);
    }
}

fn emit_altitude(out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:],
                 altitude: Rational, present: bool, ref: i64) {
    let ref_name = "GPSAltitudeRef";
    let name = "GPSAltitude";
    let sea_level = if ref == 0 { "Above Sea Level" } else { "Below Sea Level" };
    if options.composites && present && altitude.denominator > 0 && ref >= 0 {
        let meters = ratio(altitude);
        if options.numeric {
            let signed = if ref == 0 { meters } else { -meters };
            emit_decimal(out, keys, options, tags, "Composite", name, signed, 10, false);
        } else {
            let rounded = floor(meters * 10.0) / 10.0;
            let text = str(decimal(rounded, 15, false), " m ", sea_level);
            emit_tag(out, keys, options, tags, "Composite", name, 0, text, false);
        }
    }
    if ref >= 0 {
        emit_tag(out, keys, options, tags, "GPS", ref_name, ref, sea_level, options.numeric);
    }
    if !present { return; }
    if altitude.denominator == 0 {
        emit_tag(out, keys, options, tags, "GPS", name, 0, ratio_special(altitude), false);
    } else if options.numeric {
        emit_decimal(out, keys, options, tags, "GPS", name, ratio(altitude), 10, false);
    } else {
        let text = str(decimal(ratio(altitude), 10, false), " m");
        emit_tag(out, keys, options, tags, "GPS", name, 0, text, false);
    }
}

fn timestamp(seconds: f64, precision: i32) -> u8[>..] {
    let scale = if precision == 9 { 1000000000 } else { 1000000 };
    let units = floor(seconds * scale + 0.5) as! i64;
    let whole = units / scale;
    let hours = whole / 3600;
    let minutes = (whole / 60) % 60;
    let partial = (units % (60 * scale)) / (scale as f64);
    let hour_padding = if hours < 10 { "0" } else { "" };
    let minute_padding = if minutes < 10 { "0" } else { "" };
    let second_padding = if partial < 10.0 { "0" } else { "" };
    let text = decimal(partial, precision, true);
    var end = text.len;
    while end > 0 && text[end - 1] == '0' { end -= 1; }
    if end > 0 && text[end - 1] == '.' { end -= 1; }
    return str(hour_padding, hours, ":", minute_padding, minutes, ":", second_padding, text[..end]);
}

fn valid_gps_date(text: const u8[:]) -> bool {
    if text.len != 10 { return false; }
    for c, index in text {
        if index == 4 || index == 7 {
            if c != ':' { return false; }
        } else if c < '0' || c > '9' {
            return false;
        }
    }
    return true;
}

fn read_gps(reader: Reader, entries: const u8[:], count: i64, little: bool,
            out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    var latitude = Coordinate { value: 0.0, present: false, ref: 0 };
    var longitude = latitude;
    var latitude_ref: u8 = 0;
    var longitude_ref: u8 = 0;
    var altitude = Rational { numerator: 0, denominator: 0 };
    var altitude_present = false;
    var altitude_ref = -1;
    var time = -1.0;
    var date: u8[>..] = [];
    for i in count {
        let entry = entries[i * 12..i * 12 + 12];
        let id = uint16(entry, 0, little);
        let kind = uint16(entry, 2, little);
        let length = uint32(entry, 4, little);
        let offset = uint32(entry, 8, little);
        if id == 0 && kind == 1 && length == 4 {
            let separator = if options.numeric { " " } else { "." };
            let version = str(entry[8], separator, entry[9], separator, entry[10], separator, entry[11]);
            emit_tag(out, keys, options, tags, "GPS", "GPSVersionID", 0, version, false);
        } else if id == 1 && kind == 2 && length == 2 && (entry[8] == 'N' || entry[8] == 'S') {
            latitude_ref = entry[8];
        } else if id == 3 && kind == 2 && length == 2 && (entry[8] == 'E' || entry[8] == 'W') {
            longitude_ref = entry[8];
        } else if (id == 2 || id == 4) && kind == 5 && length == 3 {
            var bytes: u8[>..] = [];
            if offset < 8 || !read_at(reader, offset, 24, bytes) { return false; }
            if id == 2 { latitude = read_coordinate(bytes, little, 90.0); }
            else { longitude = read_coordinate(bytes, little, 180.0); }
        } else if id == 5 && kind == 1 && length == 1 && entry[8] <= 1 {
            altitude_ref = entry[8];
        } else if id == 6 && kind == 5 && length == 1 {
            var bytes: u8[>..] = [];
            if offset < 8 || !read_at(reader, offset, 8, bytes) { return false; }
            altitude = rational(bytes, 0, little, false);
            altitude_present = true;
        } else if id == 7 && kind == 5 && length == 3 {
            var bytes: u8[>..] = [];
            if offset < 8 || !read_at(reader, offset, 24, bytes) { return false; }
            let h = rational(bytes, 0, little, false);
            let m = rational(bytes, 8, little, false);
            let sec = rational(bytes, 16, little, false);
            if h.denominator > 0 && m.denominator > 0 && sec.denominator > 0 {
                let total = ratio(h) * 3600.0 + ratio(m) * 60.0 + ratio(sec);
                if total <= 86400.0 { time = total; }
            }
        } else if (id == 8 || id == 0x12) && kind == 2 && length > 0 && length <= 64 {
            var text: u8[>..] = [];
            if !gps_text(reader, entry, little, 64, text) { return false; }
            let satellite_count = if id == 8 { gps_unsigned_text(text) } else { -1 };
            if options.json && satellite_count >= 0 {
                emit_tag(out, keys, options, tags, "GPS", "GPSSatellites", satellite_count, text, true);
            } else {
                emit_tag(out, keys, options, tags, "GPS", if id == 8 { "GPSSatellites" } else { "GPSMapDatum" },
                         0, text, false);
            }
        } else if id == 9 && kind == 2 && length == 2 && (entry[8] == 'A' || entry[8] == 'V') {
            let status = if entry[8] == 'A' { "Measurement Active" } else { "Measurement Void" };
            let display: u8[>..] = if options.numeric { [entry[8]] } else { status };
            emit_tag(out, keys, options, tags, "GPS", "GPSStatus", 0,
                     display, false);
        } else if id == 10 && kind == 2 && length == 2 && (entry[8] == '2' || entry[8] == '3') {
            let mode = if entry[8] == '2' { "2-Dimensional Measurement" } else { "3-Dimensional Measurement" };
            let display: u8[>..] = if options.numeric { str(entry[8] - '0') } else { mode };
            emit_tag(out, keys, options, tags, "GPS", "GPSMeasureMode", 0,
                     display, false);
        } else if (id == 11 || id == 0x1f) && kind == 5 && length == 1 {
            let value = gps_rational(reader, entry, little);
            if value.denominator > 0 {
                let name = if id == 11 { "GPSDOP" } else { "GPSHPositioningError" };
                let number = ratio(value);
                if options.numeric || (options.json && id == 11) {
                    emit_decimal(out, keys, options, tags, "GPS", name, number, 10, false);
                }
                else {
                    let text = if id == 0x1f { str(decimal(number, 10, false), " m") } else { str(decimal(number, 10, false)) };
                    emit_tag(out, keys, options, tags, "GPS", name, 0, text, false);
                }
            }
        } else if id == 0x1d && kind == 2 && length == 11 {
            var bytes: u8[>..] = [];
            if offset < 8 || !read_at(reader, offset, 11, bytes) { return false; }
            if bytes[10] == 0 && date.len == 0 { append_utf8(date, bytes[..10]); }
        }
    }
    latitude.ref = latitude_ref;
    longitude.ref = longitude_ref;
    emit_coordinate(out, keys, options, tags, "GPSLatitude", "GPSLatitudeRef", latitude);
    emit_coordinate(out, keys, options, tags, "GPSLongitude", "GPSLongitudeRef", longitude);
    emit_altitude(out, keys, options, tags, altitude, altitude_present, altitude_ref);
    if options.composites && latitude.present && longitude.present && latitude.ref != 0 && longitude.ref != 0 &&
       selected(tags, "Composite", "GPSPosition") {
        let position = if options.numeric {
            str(decimal(signed_coord(latitude), 15, false), " ", decimal(signed_coord(longitude), 15, false))
        } else {
            str(coordinate_text(latitude.value, direction_suffix(latitude.ref)), ", ",
                coordinate_text(longitude.value, direction_suffix(longitude.ref)))
        };
        emit_tag(out, keys, options, tags, "Composite", "GPSPosition", 0, position, false);
    }
    if date.len > 0 {
        emit_tag(out, keys, options, tags, "GPS", "GPSDateStamp", 0, date, false);
    }
    if time >= 0.0 {
        let display = timestamp(time, if options.numeric { 9 } else { 6 });
        emit_tag(out, keys, options, tags, "GPS", "GPSTimeStamp", 0, display, false);
        if options.composites && valid_gps_date(date) {
            let datetime = str(date, " ", timestamp(time, 9), "Z");
            emit_tag(out, keys, options, tags, "Composite", "GPSDateTime", 0, datetime, false);
        }
    }
    return true;
}
