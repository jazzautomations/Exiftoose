import .reader;
import .output;

let ICC_TAGS = ["ProfileVersion", "ProfileClass", "ColorSpaceData", "ProfileConnectionSpace",
                "ProfileDateTime", "ProfileFileSignature", "RenderingIntent",
                "PrimaryPlatform", "DeviceManufacturer", "DeviceModel", "DeviceAttributes",
                "ProfileCreator", "ProfileID",
                "ProfileDescription", "ProfileCopyright", "DeviceMfgDesc", "DeviceModelDesc",
                "ProfileName", "MediaWhitePoint", "MediaBlackPoint"];

fn icc_text(data: const u8[:], out: u8[>..]&) -> bool {
    if data.len < 8 { return false; }
    if data[..4] == "text" {
        let nul = byte_index(data[8..], 0);
        append_utf8(out, data[8..if nul < 0 { data.len } else { 8 + nul }]);
    } else if data[..4] == "desc" {
        if data.len < 12 { return false; }
        let length = uint32(data, 8, false);
        if !within(data.len, 12, length) { return false; }
        let value = data[12..12 + length];
        let nul = byte_index(value, 0);
        append_utf8(out, value[..if nul < 0 { value.len } else { nul }]);
    } else if data[..4] == "mluc" {
        if data.len < 16 { return false; }
        let count = uint32(data, 8, false);
        let entry_size = uint32(data, 12, false);
        if entry_size != 12 || count > 1024 || !within(data.len, 16, count * entry_size) { return false; }
        var start = 0;
        var size = 0;
        for i in count {
            let entry = 16 + i * 12;
            let length = uint32(data, entry + 4, false);
            let offset = uint32(data, entry + 8, false);
            if offset < 16 + count * entry_size || !within(data.len, offset, length) { return false; }
            if i == 0 || data[entry..entry + 4] == "enUS" {
                start = offset;
                size = length;
            }
        }
        return append_utf16(data[start..start + size], false, out);
    }
    return true;
}

fn icc_date(data: const u8[:]) -> u8[>..] {
    let year = uint16(data, 24, false);
    var text = str(year);
    for field in 5 {
        let value = uint16(data, 26 + 2 * field, false);
        text.push(if field == 2 { ' ' } else { ':' });
        if value < 10 { text.push('0'); }
        text.append(str(value));
    }
    return text;
}

fn icc_class(code: const u8[:]) -> const u8[:] {
    if code == "scnr" { return "Input Device Profile"; }
    if code == "mntr" { return "Display Device Profile"; }
    if code == "prtr" { return "Output Device Profile"; }
    if code == "link" { return "DeviceLink Profile"; }
    if code == "spac" { return "ColorSpace Conversion Profile"; }
    if code == "abst" { return "Abstract Profile"; }
    if code == "nmcl" { return "Named Color Profile"; }
    return code;
}

fn emit_icc_code(out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
                 tags: u8[:][:], name: const u8[:], code: const u8[:]) {
    var text: u8[>..] = [];
    append_utf8(text, code);
    emit_tag(out, keys, options, tags, "ICC-header", name, 0, text, false);
}

fn icc_platform_name(code: const u8[:]) -> const u8[:] {
    if code == "APPL" { return "Apple Computer Inc."; }
    if code == "MSFT" { return "Microsoft Corporation"; }
    if code == "SGI " { return "Silicon Graphics Inc."; }
    if code == "SUNW" { return "Sun Microsystems Inc."; }
    if code == "TGNT" { return "Taligent, Inc."; }
    return code;
}

fn emit_icc_platform(out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
                     tags: u8[:][:], name: const u8[:], code: const u8[:]) {
    let value: u8[>..] = if options.numeric { code } else { icc_platform_name(code) };
    emit_tag(out, keys, options, tags, "ICC-header", name, 0, value, false);
}

fn emit_icc_attributes(out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
                       tags: u8[:][:], data: const u8[:]) {
    let high = uint32(data, 0, false);
    let low = uint32(data, 4, false);
    if options.numeric {
        emit_tag(out, keys, options, tags, "ICC-header", "DeviceAttributes", 0,
                 str(high, " ", low), false);
        return;
    }
    var labels: u8[>..] = [];
    if (high & 0x80000000) != 0 { labels.append("Transparency"); }
    else { labels.append("Reflective"); }
    labels.append(if (high & 0x40000000) != 0 { ", Matte" } else { ", Glossy" });
    labels.append(if (high & 0x20000000) != 0 { ", Negative" } else { ", Positive" });
    labels.append(if (high & 0x10000000) != 0 { ", Black and White" } else { ", Color" });
    emit_tag(out, keys, options, tags, "ICC-header", "DeviceAttributes", 0, labels, false);
}

fn emit_icc_profile_id(out: u8[>..]&, keys: EmittedTag[>..]&, options: Options,
                       tags: u8[:][:], data: const u8[:]) {
    var value: u8[>..] = [];
    let hex = "0123456789abcdef";
    for byte, index in data {
        if options.numeric {
            if index > 0 { value.push(' '); }
            value.append(str(byte));
        } else {
            value.push(hex[byte >> 4]); value.push(hex[byte & 15]);
        }
    }
    emit_tag(out, keys, options, tags, "ICC-header", "ProfileID", 0, value, false);
}

fn read_icc(bytes: const u8[:], out: u8[>..]&, keys: EmittedTag[>..]&,
            options: Options, tags: u8[:][:]) -> bool {
    if bytes.len < 132 || bytes[36..40] != "acsp" { return false; }
    let length = uint32(bytes, 0, false);
    if length < 132 || length > bytes.len { return false; }
    let data = bytes[..length];
    let count = uint32(data, 128, false);
    let table_end = 132 + count * 12;
    if count > 4096 || table_end > length { return false; }
    emit_packet(out, keys, options, tags, "ICC_Profile", "ICC_Profile", bytes);

    let header = "ICC-header";
    let version = uint16(data, 8, false);
    let version_text = str(data[8], ".", data[9] >> 4, ".", data[9] & 15);
    let class = if options.numeric { data[12..16] } else { icc_class(data[12..16]) };
    let intent = uint32(data, 64, false);
    let intents = ["Perceptual", "Media-Relative Colorimetric", "Saturation", "ICC-Absolute Colorimetric"];
    let label = if intent < intents.len { intents[intent] } else { "" };
    emit_tag(out, keys, options, tags, header, "ProfileVersion", version, version_text, options.numeric);
    emit_icc_code(out, keys, options, tags, "ProfileClass", class);
    emit_icc_code(out, keys, options, tags, "ColorSpaceData", data[16..20]);
    emit_icc_code(out, keys, options, tags, "ProfileConnectionSpace", data[20..24]);
    emit_tag(out, keys, options, tags, header, "ProfileDateTime", 0, icc_date(data), false);
    emit_icc_code(out, keys, options, tags, "ProfileFileSignature", data[36..40]);
    emit_icc_platform(out, keys, options, tags, "PrimaryPlatform", data[40..44]);
    emit_icc_platform(out, keys, options, tags, "DeviceManufacturer", data[48..52]);
    emit_icc_code(out, keys, options, tags, "DeviceModel", data[52..56]);
    emit_icc_attributes(out, keys, options, tags, data[56..64]);
    emit_tag(out, keys, options, tags, header, "RenderingIntent", intent, label,
             options.numeric || label.len == 0);
    emit_icc_platform(out, keys, options, tags, "ProfileCreator", data[80..84]);
    emit_icc_profile_id(out, keys, options, tags, data[84..100]);

    for i in count {
        let entry = 132 + i * 12;
        let offset = uint32(data, entry + 4, false);
        let size = uint32(data, entry + 8, false);
        let signature = data[entry..entry + 4];
        if offset < table_end || !within(length, offset, size) {
            diagnostic("Warning: Bad ICC_Profile table (truncated) - ", options.source_path);
            continue;
        }
        let name = if signature == "desc" { "ProfileDescription" }
                   else if signature == "cprt" { "ProfileCopyright" }
                   else if signature == "dmnd" { "DeviceMfgDesc" }
                   else if signature == "dmdd" { "DeviceModelDesc" }
                   else { "" };
        if signature == "wtpt" || signature == "bkpt" {
            if size < 20 || data[offset..offset + 4] != "XYZ " { return false; }
            var xyz: u8[>..] = [];
            for axis in 3 {
                if axis > 0 { xyz.push(' '); }
                let raw = uint32(data, offset + 8 + axis * 4, false);
                let signed = if raw >= 0x80000000 { raw - 0x100000000 } else { raw };
                xyz.append(decimal((signed as f64) / 65536.0, 5, false));
            }
            emit_tag(out, keys, options, tags, "ICC_Profile",
                     if signature == "wtpt" { "MediaWhitePoint" } else { "MediaBlackPoint" },
                     0, xyz, false);
            continue;
        }
        if name.len == 0 { continue; }
        var text: u8[>..] = [];
        if !icc_text(data[offset..offset + size], text) { return false; }
        if text.len > 0 { emit_tag(out, keys, options, tags, "ICC_Profile", name, 0, text, false); }
    }
    return true;
}

struct IccPart {
    number: i64,
    offset: i64,
    length: i64,
}

fn read_icc_parts(reader: Reader, count: i64, parts: const IccPart[:],
                  out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    if count == 0 { return true; }
    if count != parts.len { return false; }
    var profile: u8[>..] = [];
    for i in count {
        var found = false;
        for part in parts {
            if part.number != i + 1 { continue; }
            if found || part.length > MAX_METADATA_PACKET - profile.len ||
               !read_packet(reader, part.offset, part.length, profile) { return false; }
            found = true;
        }
        if !found { return false; }
    }
    return read_icc(profile, out, keys, options, tags);
}
