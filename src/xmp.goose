import .reader;
import .output;
import .xml;

let RDF = "http://www.w3.org/1999/02/22-rdf-syntax-ns#";
let XML_LANGUAGE = "http://www.w3.org/XML/1998/namespace lang";

struct XmpTag {
    uri: const u8[:],
    local: const u8[:],
    group: const u8[:],
    name: const u8[:],
    form: i64,
}

let DC = "http://purl.org/dc/elements/1.1/";
let XAP = "http://ns.adobe.com/xap/1.0/";
let PHOTOSHOP = "http://ns.adobe.com/photoshop/1.0/";
let XMP_TEXT = 0;
let XMP_ARRAY = 1;
let XMP_ALT = 2;
let XMP_DATE = 3;
let XMP_INTEGER = 4;
let XMP_TAGS = [
    XmpTag { uri: DC, local: "title", group: "XMP-dc", name: "Title", form: XMP_ALT },
    XmpTag { uri: DC, local: "description", group: "XMP-dc", name: "Description", form: XMP_ALT },
    XmpTag { uri: DC, local: "rights", group: "XMP-dc", name: "Rights", form: XMP_ALT },
    XmpTag { uri: DC, local: "creator", group: "XMP-dc", name: "Creator", form: XMP_ARRAY },
    XmpTag { uri: DC, local: "subject", group: "XMP-dc", name: "Subject", form: XMP_ARRAY },
    XmpTag { uri: DC, local: "publisher", group: "XMP-dc", name: "Publisher", form: XMP_ARRAY },
    XmpTag { uri: DC, local: "contributor", group: "XMP-dc", name: "Contributor", form: XMP_ARRAY },
    XmpTag { uri: DC, local: "format", group: "XMP-dc", name: "Format", form: XMP_TEXT },
    XmpTag { uri: DC, local: "identifier", group: "XMP-dc", name: "Identifier", form: XMP_TEXT },
    XmpTag { uri: DC, local: "source", group: "XMP-dc", name: "Source", form: XMP_TEXT },
    XmpTag { uri: XAP, local: "CreatorTool", group: "XMP-xmp", name: "CreatorTool", form: XMP_TEXT },
    XmpTag { uri: XAP, local: "Label", group: "XMP-xmp", name: "Label", form: XMP_TEXT },
    XmpTag { uri: XAP, local: "Rating", group: "XMP-xmp", name: "Rating", form: XMP_INTEGER },
    XmpTag { uri: XAP, local: "CreateDate", group: "XMP-xmp", name: "CreateDate", form: XMP_DATE },
    XmpTag { uri: XAP, local: "ModifyDate", group: "XMP-xmp", name: "ModifyDate", form: XMP_DATE },
    XmpTag { uri: XAP, local: "MetadataDate", group: "XMP-xmp", name: "MetadataDate", form: XMP_DATE },
    XmpTag { uri: PHOTOSHOP, local: "City", group: "XMP-photoshop", name: "City", form: XMP_TEXT },
    XmpTag { uri: PHOTOSHOP, local: "State", group: "XMP-photoshop", name: "State", form: XMP_TEXT },
    XmpTag { uri: PHOTOSHOP, local: "Country", group: "XMP-photoshop", name: "Country", form: XMP_TEXT },
    XmpTag { uri: PHOTOSHOP, local: "Headline", group: "XMP-photoshop", name: "Headline", form: XMP_TEXT },
    XmpTag { uri: PHOTOSHOP, local: "Credit", group: "XMP-photoshop", name: "Credit", form: XMP_TEXT },
    XmpTag { uri: PHOTOSHOP, local: "Instructions", group: "XMP-photoshop", name: "Instructions", form: XMP_TEXT },
    XmpTag { uri: PHOTOSHOP, local: "Source", group: "XMP-photoshop", name: "Source", form: XMP_TEXT },
    XmpTag { uri: PHOTOSHOP, local: "TransmissionReference", group: "XMP-photoshop", name: "TransmissionReference", form: XMP_TEXT },
    XmpTag { uri: PHOTOSHOP, local: "AuthorsPosition", group: "XMP-photoshop", name: "AuthorsPosition", form: XMP_TEXT },
    XmpTag { uri: PHOTOSHOP, local: "CaptionWriter", group: "XMP-photoshop", name: "CaptionWriter", form: XMP_TEXT },
    XmpTag { uri: PHOTOSHOP, local: "DateCreated", group: "XMP-photoshop", name: "DateCreated", form: XMP_DATE },
];

fn xmp_name(name: const u8[:], uri: const u8[:], local: const u8[:]) -> bool {
    return name.len == uri.len + local.len + 1 && name[..uri.len] == uri &&
           name[uri.len] == ' ' && name[uri.len + 1..] == local;
}

fn valid_language(lang: const u8[:]) -> bool {
    if lang.len == 0 || lang.len > 35 { return false; }
    for c in lang {
        if c != '-' && !(c >= 'A' && c <= 'Z') && !(c >= 'a' && c <= 'z') &&
           !(c >= '0' && c <= '9') { return false; }
    }
    return true;
}

fn named_or_localized(candidate: const u8[:], field: const u8[:]) -> bool {
    if same_tag(candidate, field) { return true; }
    return candidate.len > field.len + 1 && candidate[field.len] == '-' &&
           same_tag(candidate[..field.len], field) && valid_language(candidate[field.len + 1..]);
}

fn emit_xmp_value(out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:],
                  field: XmpTag, name: const u8[:], value: const u8[:]) {
    if field.form == XMP_DATE && value.len >= 10 && value[4] == '-' && value[7] == '-' {
        var date: u8[>..] = [];
        date.append(value[..4]);
        date.push(':');
        date.append(value[5..7]);
        date.push(':');
        date.append(value[8..10]);
        if value.len > 10 && value[10] == 'T' {
            date.push(' ');
            date.append(value[11..]);
        } else {
            date.append(value[10..]);
        }
        emit_tag(out, keys, options, tags, field.group, name, 0, date, false);
        return;
    }
    if field.form == XMP_INTEGER && value.len > 0 && value.len <= 10 {
        let negative = value[0] == '-';
        let first = if negative { 1 } else { 0 };
        var number = 0;
        var valid = value.len > first;
        for c in value[first..] {
            if c < '0' || c > '9' { valid = false; break; }
            number = number * 10 + (c - '0');
        }
        if valid {
            emit_tag(out, keys, options, tags, field.group, name,
                     if negative { -number } else { number }, "", true);
            return;
        }
    }
    emit_tag(out, keys, options, tags, field.group, name, 0, value, false);
}

fn emit_xmp_list(events: const u8[:], nodes: const XmlNode[:], index: i64, field: XmpTag,
                 out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) {
    var i = index + 1;
    while i < nodes[index].end && nodes[i].kind != XML_ELEMENT { i += 1; }
    if i >= nodes[index].end { return; }
    let container = xml_data(events, nodes[i]);
    let is_alt = xmp_name(container, RDF, "Alt");
    if field.form == XMP_ALT && !is_alt { return; }
    if field.form == XMP_ARRAY && !xmp_name(container, RDF, "Bag") && !xmp_name(container, RDF, "Seq") { return; }

    let end = nodes[i].end;
    i += 1;
    var started = false;
    var joined: u8[>..] = [];
    while i < end {
        let node = nodes[i];
        if node.kind == XML_ELEMENT && xmp_name(xml_data(events, node), RDF, "li") {
            var item: u8[>..] = [];
            if xml_text(events, nodes, i, item) {
                if is_alt {
                    let lang = xml_attr(events, nodes, i, XML_LANGUAGE);
                    if lang.len == 0 || same_tag(lang, "x-default") {
                        emit_xmp_value(out, keys, options, tags, field, field.name, item);
                    } else if valid_language(lang) {
                        emit_xmp_value(out, keys, options, tags, field, str(field.name, "-", lang), item);
                    }
                } else {
                    if !started {
                        if !start_tag(out, keys, options, tags, field.group, field.name) { return; }
                        if writes_list_array(options) { out.push('['); }
                    }
                    append_list_item(out, joined, options, item, !started);
                    started = true;
                }
            }
        }
        i = node.end;
    }
    if started { finish_list(out, joined, options); }
}

fn read_xmp(packet: const u8[:], out: u8[>..]&, keys: EmittedTag[>..]&,
            options: Options, tags: u8[:][:]) -> bool {
    var events: u8[>..] = [];
    var packet_end = packet.len;
    // EXIF carriers may zero-pad UTF-8 packets. Keep UTF-16 code units intact.
    if packet.len > 0 && packet[0] != 0 && packet[0] != 0xff && packet[0] != 0xfe &&
       !(packet.len >= 2 && packet[1] == 0) {
        while packet_end > 0 && packet[packet_end - 1] == 0 { packet_end -= 1; }
    }
    if !exiftoose_xml_events(packet[..packet_end], events) { return false; }
    var nodes: XmlNode[>..] = [];
    if !xml_nodes(events, nodes) { return false; }
    var found_rdf = false;
    for node, index in nodes {
        if node.kind != XML_ELEMENT { continue; }
        let name = xml_data(events, node);
        if xmp_name(name, RDF, "RDF") { found_rdf = true; }
        if !xmp_name(name, RDF, "Description") || node.parent < 0 ||
           !xmp_name(xml_data(events, nodes[node.parent]), RDF, "RDF") { continue; }

        var i = index + 1;
        while i < node.end {
            let property = nodes[i];
            let data = xml_data(events, property);
            if property.kind == XML_ATTRIBUTE {
                let split = byte_index(data, 0);
                if split >= 0 {
                    for field in XMP_TAGS {
                        if xmp_name(data[..split], field.uri, field.local) {
                            emit_xmp_value(out, keys, options, tags, field, field.name, data[split + 1..]);
                            break;
                        }
                    }
                }
            } else if property.kind == XML_ELEMENT {
                for field in XMP_TAGS {
                    if !xmp_name(data, field.uri, field.local) { continue; }
                    var value: u8[>..] = [];
                    if xml_text(events, nodes, i, value) {
                        if value.len == 0 {
                            value.append(xml_attr(events, nodes, i, "http://www.w3.org/1999/02/22-rdf-syntax-ns# resource"));
                        }
                        emit_xmp_value(out, keys, options, tags, field, field.name, value);
                    } else if field.form == XMP_ALT || field.form == XMP_ARRAY {
                        emit_xmp_list(events, nodes, i, field, out, keys, options, tags);
                    }
                    break;
                }
            }
            i = property.end;
        }
    }
    if found_rdf { emit_packet(out, keys, options, tags, "XMP", "XMP", packet); }
    return found_rdf;
}

fn looks_like_xml(header: const u8[:]) -> bool {
    if header.len >= 4 &&
       (header[..2] == "\xff\xfe" || header[..2] == "\xfe\xff" ||
        header[..2] == "\x00<" || header[..2] == "<\x00") { return true; }
    let bom = header.len >= 3 && header[..3] == "\xef\xbb\xbf";
    for c in header[if bom { 3 } else { 0 }..] {
        if c == ' ' || c == '\r' || c == '\n' || c == '\t' { continue; }
        return c == '<';
    }
    return false;
}
