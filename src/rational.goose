import math;
import .reader;
import .output;

struct Rational {
    numerator: i64,
    denominator: i64,
}

fn rational(bytes: const u8[:], offset: i64, little: bool, signed: bool) -> Rational {
    var numerator = uint32(bytes, offset, little);
    var denominator = uint32(bytes, offset + 4, little);
    if signed {
        if numerator >= 0x80000000 { numerator -= 0x100000000; }
        if denominator >= 0x80000000 { denominator -= 0x100000000; }
        if denominator < 0 {
            numerator = -numerator;
            denominator = -denominator;
        }
    }
    return Rational { numerator: numerator, denominator: denominator };
}

fn ratio(value: Rational) -> f64 {
    return (value.numerator as f64) / value.denominator;
}

fn ratio_special(value: Rational) -> const u8[:] {
    if value.numerator > 0 { return "inf"; }
    if value.numerator < 0 { return "-inf"; }
    return "undef";
}

struct CameraRational {
    id: i64,
    name: const u8[:],
    kind: i64,
}

let CAMERA_RATIONALS = [
    CameraRational { id: 0x829a, name: "ExposureTime", kind: 5 },
    CameraRational { id: 0x829d, name: "FNumber", kind: 5 },
    CameraRational { id: 0x9204, name: "ExposureCompensation", kind: 10 },
    CameraRational { id: 0x920a, name: "FocalLength", kind: 5 },
];

fn common_divisor(a: i64, b: i64) -> i64 {
    var x = abs(a);
    var y = b;
    while y != 0 {
        let rest = x % y;
        x = y;
        y = rest;
    }
    return x;
}

fn emit_camera_ratio(out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
                     tags: u8[:][:], tag: CameraRational, value: Rational) {
    let group = "ExifIFD";
    if value.denominator == 0 {
        emit_tag(out, keys, options, tags, group, tag.name, 0, ratio_special(value), false);
        return;
    }
    let number = ratio(value);
    if options.numeric {
        emit_decimal(out, keys, options, tags, group, tag.name, number, 10, false);
        return;
    }
    if tag.id == 0x829a {
        if number > 0.0 && number < 0.25001 {
            let inverse = floor(1.0 / number + 0.5) as! i64;
            emit_tag(out, keys, options, tags, group, tag.name, 0, str("1/", inverse), false);
        } else {
            emit_decimal(out, keys, options, tags, group, tag.name, number, 1, true);
        }
    } else if tag.id == 0x829d {
        emit_decimal(out, keys, options, tags, group, tag.name, number, if number < 1.0 { 2 } else { 1 }, true);
    } else if tag.id == 0x920a {
        emit_tag(out, keys, options, tags, group, tag.name, 0, str(decimal(number, 1, true), " mm"), false);
    } else {
        let divisor = common_divisor(value.numerator, value.denominator);
        let denominator = value.denominator / divisor;
        if denominator == 2 || denominator == 3 {
            let numerator = value.numerator / divisor;
            let sign = if numerator > 0 { "+" } else { "" };
            emit_tag(out, keys, options, tags, group, tag.name, 0, str(sign, numerator, "/", denominator), false);
        } else {
            if number > 0.0 {
                let text = str("+", decimal(number, 3, false));
                emit_tag(out, keys, options, tags, group, tag.name, 0, text, false);
            } else {
                emit_decimal(out, keys, options, tags, group, tag.name, number, 3, false);
            }
        }
    }
}
