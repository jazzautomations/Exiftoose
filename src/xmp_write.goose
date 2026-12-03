import .reader;
import .output;
import .xml;
import .xmp;
import .jpeg_blocks;
import .jpeg_strip;
import .png_write;
import .file_edit;

struct XmpAssignment {
    field: i64,
    language: const u8[:],
    value: const u8[:],
    operation: i64,
    keep_empty: bool,
}

struct XmlPatch {
    start: i64,
    end: i64,
    data_start: i64,
    data_end: i64,
}

struct XmlSpan {
    start: i64,
    open_end: i64,
    close_start: i64,
    end: i64,
}

let STANDARD_XMP_JPEG = "http://ns.adobe.com/xap/1.0/\x00";
let STANDARD_XMP_PNG = "XML:com.adobe.xmp\x00\x00\x00\x00\x00";
let EMPTY_XMP = "<x:xmpmeta xmlns:x='adobe:ns:meta/'><rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'></rdf:RDF></x:xmpmeta>";

fn parse_xmp_assignment(arg: const u8[:]) -> XmpAssignment {
    let invalid = XmpAssignment { field: -1, language: "", value: "", operation: 0, keep_empty: false };
    if arg.len < 6 || arg[0] != '-' { return invalid; }
    let group_end = byte_index(arg, ':');
    if group_end < 0 { return invalid; }
    let group = arg[1..group_end];
    let tag = arg[group_end + 1..];
    let equals = byte_index(tag, '=');
    if equals < 0 { return invalid; }
    var candidate = tag[..equals];
    var operation = 0;
    if candidate.len > 0 && (candidate[candidate.len - 1] == '+' || candidate[candidate.len - 1] == '-') {
        operation = if candidate[candidate.len - 1] == '+' { 1 } else { 2 };
        candidate = candidate[..candidate.len - 1];
    }
    for field, index in XMP_TAGS {
        if !same_tag(group, "XMP") && !same_tag(group, field.group) { continue; }
        if same_tag(candidate, field.name) {
            if operation != 0 && field.form != XMP_ARRAY { return invalid; }
            return XmpAssignment { field: index, language: "", value: tag[equals + 1..],
                                   operation: operation, keep_empty: false };
        }
        if field.form == XMP_ALT && named_or_localized(candidate, field.name) {
            if operation != 0 { return invalid; }
            return XmpAssignment { field: index, language: candidate[field.name.len + 1..],
                                   value: tag[equals + 1..], operation: operation, keep_empty: false };
        }
    }
    return invalid;
}

fn xmp_list_space(c: u8) -> bool {
    return c == ' ' || (c >= 9 && c <= 13);
}

fn xmp_whitespace_separator_end(value: const u8[:], start: i64,
                                pattern: const u8[:], follows_literal: bool) -> i64 {
    var whitespace_end = start;
    while whitespace_end < value.len && xmp_list_space(value[whitespace_end]) {
        whitespace_end += 1;
    }
    var end = whitespace_end;
    var limit = whitespace_end;
    var last = true;
    var right = pattern.len;
    while right > 0 {
        if pattern[right - 1] == ' ' {
            right -= 1;
            last = false;
            continue;
        }
        var left = right - 1;
        while left > 0 && pattern[left - 1] != ' ' { left -= 1; }
        let literal = pattern[left..right];
        var position = limit - literal.len;
        if last && follows_literal {
            if position < start || value[position..limit] != literal { return -1; }
        } else {
            while position >= start && value[position..position + literal.len] != literal {
                position -= 1;
            }
            if position < start { return -1; }
        }
        if last { end = position + literal.len; }
        last = false;
        limit = position;
        right = left;
    }
    return end;
}

fn xmp_separator_end(value: const u8[:], start: i64, separator: const u8[:],
                     spaces_only: bool) -> i64 {
    if spaces_only {
        var end = start;
        while end < value.len && xmp_list_space(value[end]) { end += 1; }
        return if end > start { end } else { -1 };
    }
    var at = start;
    var pattern = 0;
    while pattern < separator.len {
        if separator[pattern] == ' ' {
            let whitespace = pattern;
            while pattern < separator.len && xmp_list_space(separator[pattern]) { pattern += 1; }
            at = xmp_whitespace_separator_end(value, at, separator[whitespace..pattern],
                                               pattern < separator.len);
            if at < 0 { return -1; }
        } else if at < value.len && value[at] == separator[pattern] {
            at += 1;
            pattern += 1;
        } else { return -1; }
    }
    return if at > start { at } else { -1 };
}

fn add_xmp_list_item(edits: XmpAssignment[>..]&, edit: XmpAssignment,
                     item: const u8[:]) -> bool {
    if edits.len >= 256 { return false; }
    edits.push(XmpAssignment { field: edit.field, language: edit.language, value: item,
                              operation: edit.operation, keep_empty: true });
    return true;
}

fn split_xmp_assignments(input: const XmpAssignment[:], separator: const u8[:],
                         output: XmpAssignment[>..]&) -> bool {
    var spaces_only = separator.len > 0;
    for c in separator { if c != ' ' { spaces_only = false; break; } }
    for edit in input {
        if XMP_TAGS[edit.field].form != XMP_ARRAY || edit.value.len == 0 {
            if output.len >= 256 { return false; }
            output.push(edit);
            continue;
        }
        let value = edit.value;
        if separator.len == 0 {
            for byte, index in value {
                if byte >= 128 {
                    if !add_xmp_list_item(output, edit, "?") { return false; }
                } else if !add_xmp_list_item(output, edit, value[index..index + 1]) { return false; }
            }
            if !add_xmp_list_item(output, edit, value[value.len..]) { return false; }
            continue;
        }
        var start = 0;
        var cursor = 0;
        while cursor < value.len {
            let end = xmp_separator_end(value, cursor, separator, spaces_only);
            if end < 0 { cursor += 1; continue; }
            if !add_xmp_list_item(output, edit, value[start..cursor]) { return false; }
            start = end;
            cursor = end;
        }
        if !add_xmp_list_item(output, edit, value[start..]) { return false; }
    }
    return true;
}

fn append_xml_escaped(out: u8[>..]&, value: const u8[:]) -> bool {
    var at = 0;
    while at < value.len {
        let c = value[at];
        if c == '&' { out.append("&amp;"); }
        else if c == '<' { out.append("&lt;"); }
        else if c == '>' { out.append("&gt;"); }
        else if c == '\r' { out.append("&#13;"); }
        else {
            let width = utf8_length(value[at..]);
            if width == 0 || (c < 32 && c != '\n' && c != '\t') { return false; }
            out.append(value[at..at + width]);
            at += width;
            continue;
        }
        at += 1;
    }
    return true;
}

fn xml_span(locations: const u8[:], node: XmlNode) -> XmlSpan {
    return XmlSpan { start: uint32(locations, node.location, true),
                     open_end: uint32(locations, node.location + 4, true),
                     close_start: uint32(locations, node.closing, true),
                     end: uint32(locations, node.closing + 4, true) };
}

fn add_xml_patch(patches: XmlPatch[>..]&, data: u8[>..]&, start: i64, end: i64,
                  replacement: const u8[:]) {
    let index = data.len;
    data.append(replacement);
    patches.push(XmlPatch { start: start, end: end, data_start: index, data_end: data.len });
}

fn xml_space(c: u8) -> bool { return c == ' ' || c == '\t' || c == '\n' || c == '\r'; }

fn xml_attribute_position(packet: const u8[:], span: XmlSpan, wanted: i64,
                           start: i64&, end: i64&) -> bool {
    var pos = span.start + 1;
    while pos < span.open_end && !xml_space(packet[pos]) && packet[pos] != '>' { pos += 1; }
    var index = 0;
    while pos < span.open_end {
        let space = pos;
        while pos < span.open_end && xml_space(packet[pos]) { pos += 1; }
        let name_at = pos;
        while pos < span.open_end && !xml_space(packet[pos]) && packet[pos] != '=' &&
              packet[pos] != '/' && packet[pos] != '>' { pos += 1; }
        if name_at == pos { return false; }
        let name = packet[name_at..pos];
        while pos < span.open_end && xml_space(packet[pos]) { pos += 1; }
        if pos >= span.open_end || packet[pos] != '=' { return false; }
        pos += 1;
        while pos < span.open_end && xml_space(packet[pos]) { pos += 1; }
        if pos >= span.open_end || (packet[pos] != '"' && packet[pos] != '\'') { return false; }
        let quote = packet[pos];
        pos += 1;
        while pos < span.open_end && packet[pos] != quote { pos += 1; }
        if pos >= span.open_end { return false; }
        pos += 1;
        if name == "xmlns" || (name.len > 6 && name[..6] == "xmlns:") { continue; }
        if index == wanted { start = space; end = pos; return true; }
        index += 1;
    }
    return false;
}

fn insert_xml_children(packet: const u8[:], span: XmlSpan, children: const u8[:],
                       patches: XmlPatch[>..]&, data: u8[>..]&) -> bool {
    if children.len == 0 { return true; }
    if span.open_end >= 2 && packet[span.open_end - 2..span.open_end] == "/>" {
        var name_end = span.start + 1;
        while name_end < span.open_end - 2 && !xml_space(packet[name_end]) { name_end += 1; }
        let replacement = str(">", children, "</", packet[span.start + 1..name_end], ">");
        add_xml_patch(patches, data, span.open_end - 2, span.open_end, replacement);
    } else {
        if span.close_start < span.open_end { return false; }
        add_xml_patch(patches, data, span.close_start, span.close_start, children);
    }
    return true;
}

fn latest_xmp_assignment(assignments: const XmpAssignment[:], language: const u8[:]) -> i64 {
    var found = -1;
    for edit, i in assignments {
        let lang = if same_tag(edit.language, "x-default") { "" } else { edit.language };
        if same_tag(lang, language) { found = i; }
    }
    return found;
}

fn append_xmp_li(out: u8[>..]&, value: const u8[:], language: const u8[:], alt: bool) -> bool {
    out.append(str("<rdf:li xmlns:rdf='", RDF, "'"));
    if alt {
        out.append(" xml:lang='");
        out.append(if language.len == 0 { "x-default" } else { language });
        out.push('\'');
    }
    out.push('>');
    if !append_xml_escaped(out, value) { return false; }
    out.append("</rdf:li>");
    return true;
}

fn append_xmp_array(field: XmpTag, original: const u8[:][:], assignments: const XmpAssignment[:],
                    out: u8[>..]&, changed: bool&) -> bool {
    var retain = false;
    var first = 0;
    for edit, index in assignments {
        if edit.operation != 0 { retain = true; }
        else if edit.value.len == 0 && !edit.keep_empty { first = index + 1; }
    }

    var removed: bool[>..] = [];
    for _ in original.len { removed.push(false); }
    var last_removed = -1;
    for edit in assignments {
        if edit.operation != 2 || (edit.value.len == 0 && !edit.keep_empty) { continue; }
        for value, index in original {
            if removed[index] || value != edit.value { continue; }
            removed[index] = true;
            last_removed = max(last_removed, index);
        }
    }

    var additions: const u8[:][>..] = [];
    for edit in assignments[first..] {
        if edit.operation != 2 && (edit.value.len > 0 || edit.keep_empty) {
            additions.push(edit.value);
        }
    }
    changed = !retain || last_removed >= 0 || additions.len > 0;
    if !changed { return true; }

    var body: u8[>..] = [];
    var next = 0;
    if retain {
        for value, index in original {
            if !removed[index] {
                if !append_xmp_li(body, value, "", false) { return false; }
            } else {
                let stop = if index == last_removed { additions.len } else { min(next + 1, additions.len) };
                while next < stop {
                    if !append_xmp_li(body, additions[next], "", false) { return false; }
                    next += 1;
                }
            }
        }
    }
    for item in additions[next..] {
        if !append_xmp_li(body, item, "", false) { return false; }
    }
    if body.len == 0 { return true; }
    let container = if field.name == "Creator" { "Seq" } else { "Bag" };
    out.append(str("<m:", field.local, " xmlns:m='", field.uri,
                   "' xmlns:rdf='", RDF, "'><rdf:", container, ">"));
    out.append(body);
    out.append(str("</rdf:", container, "></m:", field.local, ">"));
    return true;
}

fn append_xmp_property(field: XmpTag, assignments: const XmpAssignment[:],
                       out: u8[>..]&) -> bool {
    if assignments.len == 0 { return true; }
    var body: u8[>..] = [];
    var container: const u8[:] = "";
    if field.form == XMP_ALT {
        container = "Alt";
        for edit, i in assignments {
            let lang = if same_tag(edit.language, "x-default") { "" } else { edit.language };
            if i == latest_xmp_assignment(assignments, lang) && edit.value.len > 0 &&
               !append_xmp_li(body, edit.value, lang, true) { return false; }
        }
    } else if field.form == XMP_ARRAY {
        var changed = false;
        let original: const u8[:][0] = [];
        return append_xmp_array(field, original[..], assignments, out, changed);
    } else {
        let value = assignments[assignments.len - 1].value;
        if value.len == 0 { return true; }
        if field.form == XMP_INTEGER {
            let start = if value[0] == '-' { 1 } else { 0 };
            if value.len <= start || value.len > 10 { return false; }
            for c in value[start..] { if c < '0' || c > '9' { return false; } }
        }
        if field.form == XMP_DATE {
            if value.len < 10 || (value[4] != '-' && value[4] != ':') || value[7] != value[4] { return false; }
            if !append_xml_escaped(body, value[..4]) { return false; }
            body.push('-');
            if !append_xml_escaped(body, value[5..7]) { return false; }
            body.push('-');
            if !append_xml_escaped(body, value[8..10]) { return false; }
            if value.len > 10 {
                if value[10] != 'T' && value[10] != ' ' { return false; }
                body.push('T');
                if !append_xml_escaped(body, value[11..]) { return false; }
            }
        } else if !append_xml_escaped(body, value) { return false; }
    }
    if body.len == 0 { return true; }
    out.append(str("<m:", field.local, " xmlns:m='", field.uri, "'"));
    if container.len > 0 {
        out.append(str(" xmlns:rdf='", RDF, "'><rdf:", container, ">"));
    } else { out.push('>'); }
    out.append(body);
    if container.len > 0 { out.append(str("</rdf:", container, ">")); }
    out.append(str("</m:", field.local, ">"));
    return true;
}

fn patch_xmp_alt(packet: const u8[:], events: const u8[:], nodes: const XmlNode[:],
                 locations: const u8[:], parent: i64, assignments: const XmpAssignment[:],
                 patches: XmlPatch[>..]&, data: u8[>..]&) -> bool {
    var alt = parent + 1;
    while alt < nodes[parent].end && nodes[alt].kind != XML_ELEMENT { alt += 1; }
    if alt == nodes[parent].end || !xmp_name(xml_data(events, nodes[alt]), RDF, "Alt") { return false; }
    var used: bool[>..] = [];
    for i in assignments.len { used.push(false); }
    var children: u8[>..] = [];
    var member = alt + 1;
    var live = 0;
    var members: XmlPatch[>..] = [];
    while member < nodes[alt].end {
        let item = nodes[member];
        if item.kind == XML_ELEMENT {
            if !xmp_name(xml_data(events, item), RDF, "li") { return false; }
            var lang = xml_attr(events, nodes, member, XML_LANGUAGE);
            if same_tag(lang, "x-default") { lang = ""; }
            let assignment = latest_xmp_assignment(assignments, lang);
            if assignment < 0 { live += 1; }
            else {
                if used[assignment] { return false; }
                used[assignment] = true;
                let span = xml_span(locations, item);
                var replacement: u8[>..] = [];
                let updated = assignments[assignment].value;
                if updated.len > 0 {
                    if !append_xmp_li(replacement, updated, lang, true) { return false; }
                    live += 1;
                }
                add_xml_patch(members, data, span.start, span.end, replacement[..]);
            }
        }
        member = item.end;
    }

    for edit, index in assignments {
        let lang = if same_tag(edit.language, "x-default") { "" } else { edit.language };
        if !used[index] && index == latest_xmp_assignment(assignments, lang) && edit.value.len > 0 {
            if !append_xmp_li(children, edit.value, lang, true) { return false; }
            live += 1;
        }
    }
    if live == 0 && members.len > 0 {
        let span = xml_span(locations, nodes[parent]);
        add_xml_patch(patches, data, span.start, span.end, "");
        return true;
    }
    for patch in members { patches.push(patch); }
    return insert_xml_children(packet, xml_span(locations, nodes[alt]), children[..], patches, data);
}

struct XmpProperty {
    node: i64,
    attribute: i64,
    parent: i64,
}

struct XmpTextRange {
    start: i64,
    end: i64,
}

fn patch_xmp_array(field: XmpTag, assignments: const XmpAssignment[:], events: const u8[:],
                   nodes: const XmlNode[:], locations: const u8[:], property: XmpProperty,
                   patches: XmlPatch[>..]&, data: u8[>..]&) -> bool {
    var values: const u8[:][>..] = [];
    var stored: u8[>..] = [];
    var ranges: XmpTextRange[>..] = [];
    var container = property.node + 1;
    while container < nodes[property.node].end && nodes[container].kind != XML_ELEMENT { container += 1; }
    if container < nodes[property.node].end {
        let name = xml_data(events, nodes[container]);
        if !xmp_name(name, RDF, "Bag") && !xmp_name(name, RDF, "Seq") { return false; }
        var item = container + 1;
        while item < nodes[container].end {
            if nodes[item].kind == XML_ELEMENT {
                if !xmp_name(xml_data(events, nodes[item]), RDF, "li") { return false; }
                var text: u8[>..] = [];
                if !xml_text(events, nodes, item, text) { return false; }
                let start = stored.len;
                stored.append(text);
                ranges.push(XmpTextRange { start: start, end: stored.len });
            }
            item = nodes[item].end;
        }
    }
    for range in ranges { values.push(stored[range.start..range.end]); }
    var replacement: u8[>..] = [];
    var changed = false;
    if !append_xmp_array(field, values[..], assignments, replacement, changed) { return false; }
    if !changed { return true; }
    let span = xml_span(locations, nodes[property.node]);
    add_xml_patch(patches, data, span.start, span.end, replacement[..]);
    return true;
}

fn find_xmp_property(field: XmpTag, root: i64, events: const u8[:], nodes: const XmlNode[:],
                     property: XmpProperty&) -> bool {
    var description = root + 1;
    while description < nodes[root].end {
        let desc = nodes[description];
        if desc.kind == XML_ELEMENT && xmp_name(xml_data(events, desc), RDF, "Description") &&
           xml_attr(events, nodes, description, "http://www.w3.org/1999/02/22-rdf-syntax-ns# about").len == 0 {
            var child = description + 1;
            var attribute = 0;
            while child < desc.end {
                let node = nodes[child];
                let data = xml_data(events, node);
                let split = if node.kind == XML_ATTRIBUTE { byte_index(data, 0) } else { -1 };
                let name = if split >= 0 { data[..split] } else { data };
                if (node.kind == XML_ATTRIBUTE || node.kind == XML_ELEMENT) &&
                   xmp_name(name, field.uri, field.local) {
                    if property.node >= 0 { return false; }
                    property = XmpProperty { node: child, attribute: if split >= 0 { attribute } else { -1 },
                                             parent: description };
                }
                if node.kind == XML_ATTRIBUTE { attribute += 1; }
                child = node.end;
            }
        }
        description = desc.end;
    }
    return true;
}

fn patch_xmp_property(field: XmpTag, assignments: const XmpAssignment[:], packet: const u8[:],
                      events: const u8[:], nodes: const XmlNode[:], locations: const u8[:],
                      property: XmpProperty, additions: u8[>..]&,
                      patches: XmlPatch[>..]&, data: u8[>..]&) -> bool {
    var reset_alt = false;
    if field.form == XMP_ALT {
        for edit in assignments { reset_alt = reset_alt || edit.language.len == 0; }
    }
    if property.node < 0 {
        return append_xmp_property(field, assignments, additions);
    }
    if field.form == XMP_ARRAY {
        for edit in assignments { if edit.operation != 0 { return patch_xmp_array(field, assignments, events, nodes, locations, property, patches, data); } }
    }
    if field.form == XMP_ALT && !reset_alt && property.attribute < 0 {
        return patch_xmp_alt(packet, events, nodes, locations, property.node, assignments, patches, data);
    }

    var replacement: u8[>..] = [];
    if !append_xmp_property(field, assignments, replacement) { return false; }
    if property.attribute >= 0 {
        var start = 0;
        var end = 0;
        if !xml_attribute_position(packet, xml_span(locations, nodes[property.parent]),
                                   property.attribute, start, end) { return false; }
        add_xml_patch(patches, data, start, end, "");
        additions.append(replacement);
    } else {
        let span = xml_span(locations, nodes[property.node]);
        add_xml_patch(patches, data, span.start, span.end, replacement[..]);
    }
    return true;
}

fn xmp_packet_has_properties(packet: const u8[:]) -> bool {
    var end = packet.len;
    while end > 0 && packet[end - 1] == 0 { end -= 1; }
    var events: u8[>..] = [];
    var nodes: XmlNode[>..] = [];
    if !exiftoose_xml_events(packet[..end], events) || !xml_nodes(events, nodes) { return true; }
    for node, index in nodes {
        if node.kind != XML_ELEMENT || !xmp_name(xml_data(events, node), RDF, "RDF") { continue; }
        var child = index + 1;
        while child < node.end {
            let desc = nodes[child];
            if desc.kind == XML_ELEMENT {
                if !xmp_name(xml_data(events, desc), RDF, "Description") { return true; }
                var property = child + 1;
                while property < desc.end {
                    let entry = nodes[property];
                    if entry.kind == XML_ELEMENT { return true; }
                    if entry.kind == XML_ATTRIBUTE {
                        let bytes = xml_data(events, entry);
                        let end = byte_index(bytes, 0);
                        if end < 0 || !xmp_name(bytes[..end], RDF, "about") { return true; }
                    }
                    property = entry.end;
                }
            }
            child = desc.end;
        }
    }
    return false;
}

// Alter only selected properties. Everything between their XML byte spans is copied unchanged.
fn prepare_xmp_fields(packet: const u8[:], assignments: const XmpAssignment[:],
                      replacement: u8[>..]&) -> i32 {
    var parse_end = packet.len;
    while parse_end > 0 && packet[parse_end - 1] == 0 { parse_end -= 1; }
    var at = 0;
    while at < parse_end {
        let width = utf8_length(packet[at..parse_end]);
        if width == 0 || packet[at] == 0 { return -1; }
        at += width;
    }
    var events: u8[>..] = [];
    var locations: u8[>..] = [];
    var nodes: XmlNode[>..] = [];
    if !exiftoose_xml_located_events(packet[..parse_end], events, locations) ||
       !xml_nodes(events, nodes) { return -1; }
    var root = -1;
    for node, index in nodes {
        if node.kind == XML_ELEMENT && xmp_name(xml_data(events, node), RDF, "RDF") {
            if root >= 0 { return -1; }
            root = index;
        }
    }
    if root < 0 { return -1; }

    var patches: XmlPatch[>..] = [];
    var data: u8[>..] = [];
    var additions: u8[>..] = [];
    for field, index in XMP_TAGS {
        var selected: XmpAssignment[>..] = [];
        for assignment in assignments { if assignment.field == index { selected.push(assignment); } }
        if selected.len == 0 { continue; }
        var property = XmpProperty { node: -1, attribute: -1, parent: -1 };
        if !find_xmp_property(field, root, events, nodes, property) ||
           !patch_xmp_property(field, selected[..], packet, events, nodes, locations,
                               property, additions, patches, data) { return -1; }
    }
    if additions.len > 0 {
        let description = str("<rdf:Description xmlns:rdf='", RDF, "' rdf:about=''>",
                              additions, "</rdf:Description>");
        if !insert_xml_children(packet, xml_span(locations, nodes[root]), description,
                                patches, data) { return -1; }
    }
    if patches.len == 0 { return 2; }
    for i in patches.len {
        let item = patches[i];
        var j = i;
        while j > 0 && patches[j - 1].start > item.start {
            patches[j] = patches[j - 1];
            j -= 1;
        }
        patches[j] = item;
    }
    var cursor = 0;
    for patch in patches {
        if patch.start < cursor || patch.end < patch.start || patch.end > parse_end { return -1; }
        replacement.append(packet[cursor..patch.start]);
        replacement.append(data[patch.data_start..patch.data_end]);
        cursor = patch.end;
    }
    replacement.append(packet[cursor..]);
    if replacement.len > MAX_METADATA_PACKET { return -1; }
    var checked: u8[>..] = [];
    let end = replacement.len - (packet.len - parse_end);
    if !exiftoose_xml_events(replacement[..end], checked) { return -1; }
    return 0;
}

fn write_jpeg_xmp(path: const u8[:], reader: Reader, assignments: const XmpAssignment[:],
                  overwrite: bool, keep_time: bool) -> i32 {
    var ranges: JpegBlock[>..] = [];
    var layout = JpegLayout { insertion: 0, scan_start: 0 };
    if !find_jpeg_blocks(reader, JPEG_XMP_BLOCK, ranges, layout) || ranges.len > 1 ||
       jpeg_image_end(reader, layout.scan_start) < 0 { return -1; }
    var before: u8[>..] = [];
    var start = layout.insertion;
    if ranges.len == 1 {
        start = ranges[0].start;
        if !read_jpeg_edit_bytes(reader, start, ranges[0].end - start, before) ||
           before.len < 4 + STANDARD_XMP_JPEG.len ||
           before[4..4 + STANDARD_XMP_JPEG.len] != STANDARD_XMP_JPEG { return -1; }
    }
    let current = if before.len > 0 { before[4 + STANDARD_XMP_JPEG.len..] } else { EMPTY_XMP };
    var packet: u8[>..] = [];
    let status = prepare_xmp_fields(current, assignments, packet);
    if status != 0 { return status; }
    var after: u8[>..] = [];
    if xmp_packet_has_properties(packet[..]) &&
       !emit_jpeg_segment(after, 0xe1, STANDARD_XMP_JPEG, packet[..]) { return -1; }
    return exiftoose_splice(path, reader.fd, start, before, after, overwrite, keep_time);
}

fn read_png_xmp_text(reader: Reader, range: DeleteRange, packet: u8[>..]&) -> bool {
    var raw: u8[>..] = [];
    if !read_packet(reader, range.start + 4, range.end - range.start - 8, raw) ||
       raw.len < 26 || raw[..22] != "iTXtXML:com.adobe.xmp\x00" { return false; }
    let flags = 22;
    if raw[flags] > 1 || raw[flags + 1] != 0 { return false; }
    let language = byte_index(raw[flags + 2..], 0);
    if language < 0 { return false; }
    let translated = flags + 3 + language;
    let split = byte_index(raw[translated..], 0);
    if split < 0 { return false; }
    let value = raw[translated + split + 1..];
    if raw[flags] == 1 { return exiftoose_inflate_metadata(value, packet); }
    packet.append(value);
    return true;
}

fn write_png_xmp(path: const u8[:], reader: Reader, assignments: const XmpAssignment[:],
                 overwrite: bool, keep_time: bool) -> i32 {
    var ranges: DeleteRange[>..] = [];
    var moves: DeleteRange[>..] = [];
    var plan = new_png_edit_plan();
    if !plan_png_edit(reader, JPEG_XMP_BLOCK, ranges, moves, plan) { return -1; }
    var count = 0;
    var current: u8[>..] = [];
    for range in ranges {
        var moved = false;
        for item in moves { if item.start == range.start { moved = true; break; } }
        if moved { continue; }
        count += 1;
        if count > 1 || !read_png_xmp_text(reader, range, current) { return -1; }
    }
    if count == 0 { current.append(EMPTY_XMP); }
    var packet: u8[>..] = [];
    let status = prepare_xmp_fields(current[..], assignments, packet);
    if status != 0 {
        if status == 2 && plan.late_text { warn_late_png_metadata(path); }
        return status;
    }
    var chunks: u8[>..] = [];
    if xmp_packet_has_properties(packet[..]) {
        var payload: u8[>..] = [];
        payload.append(STANDARD_XMP_PNG);
        payload.append(packet);
        append_png_chunk(chunks, "iTXt", payload[..]);
    }
    return apply_png_plan(path, reader, JPEG_XMP_BLOCK, chunks[..], ranges[..], moves[..],
                          plan, overwrite, keep_time);
}

fn append_webp_uint32(out: u8[>..]&, value: i64) {
    out.push((value & 255) as u8);
    out.push(((value >> 8) & 255) as u8);
    out.push(((value >> 16) & 255) as u8);
    out.push(((value >> 24) & 255) as u8);
}

fn write_webp_xmp(path: const u8[:], reader: Reader, assignments: const XmpAssignment[:],
                  overwrite: bool, keep_time: bool) -> i32 {
    var head: u8[>..] = [];
    if !read_at(reader, 0, 12, head) || head[..4] != "RIFF" || head[8..12] != "WEBP" { return -1; }
    let end = 8 + uint32(head, 4, true);
    if end != reader.size || end < 12 { return -1; }
    var position = 12;
    var xmp_start = -1;
    var xmp_end = -1;
    var xmp_packet: u8[>..] = [];
    var vp8x_end = -1;
    var vp8x_flags = -1;
    for index in MAX_RIFF_CHUNKS {
        if position == end { break; }
        var chunk_header: u8[>..] = [];
        if !read_at(reader, position, 8, chunk_header) { return -1; }
        let size = uint32(chunk_header, 4, true);
        let padded = size + (size & 1);
        let body = position + 8;
        if size < 0 || padded < size || !within(end, body, padded) { return -1; }
        let kind = chunk_header[..4];
        if kind == "VP8X" {
            var flags: u8[>..] = [];
            if position != 12 || size != 10 || vp8x_flags >= 0 || !read_at(reader, body, 1, flags) { return -1; }
            vp8x_flags = flags[0];
            vp8x_end = body + padded;
        } else if kind == "XMP " {
            if xmp_start >= 0 || !read_packet(reader, body, size, xmp_packet) { return -1; }
            xmp_start = position;
            xmp_end = body + padded;
        }
        position = body + padded;
    }
    if position != end || vp8x_flags < 0 { return -1; }
    var packet: u8[>..] = [];
    let status = prepare_xmp_fields(if xmp_start >= 0 { xmp_packet[..] } else { EMPTY_XMP },
                                    assignments, packet);
    if status != 0 { return status; }
    var replacement: u8[>..] = [];
    let has_packet = xmp_packet_has_properties(packet[..]);
    if has_packet {
        replacement.append("XMP ");
        append_webp_uint32(replacement, packet.len);
        replacement.append(packet);
        if (packet.len & 1) != 0 { replacement.push(0); }
    }
    let flags = if has_packet { vp8x_flags | 4 } else { vp8x_flags & ~4 };
    let drop_vp8x = !has_packet && flags == 0;
    let offset = if drop_vp8x { 12 } else if xmp_start >= 0 { xmp_start } else { end };
    var ranges: DeleteRange[>..] = [];
    if drop_vp8x { ranges.push(DeleteRange { start: 12, end: vp8x_end }); }
    if xmp_start >= 0 { ranges.push(DeleteRange { start: xmp_start, end: xmp_end }); }
    let removed = (if xmp_start >= 0 { xmp_end - xmp_start } else { 0 }) +
                  (if drop_vp8x { vp8x_end - 12 } else { 0 });
    let delta = replacement.len - removed;
    let new_size = end - 8 + delta;
    if new_size < 4 || new_size > 0xffffffff { return -1; }
    var before: u8[>..] = [];
    var after: u8[>..] = [];
    append_webp_uint32(before, uint32(head, 4, true));
    append_webp_uint32(after, new_size);
    var patches: FilePatch[>..] = [];
    patches.push(FilePatch { offset: 4, start: 0, length: 4 });
    if !drop_vp8x {
        before.push(vp8x_flags as u8);
        after.push(flags as u8);
        patches.push(FilePatch { offset: 20, start: 4, length: 1 });
    }
    return exiftoose_edit_file(path, reader.fd, offset, replacement[..], ranges[..], patches[..],
                               before[..], after[..], overwrite, keep_time);
}

fn write_xmp_fields(path: const u8[:], reader: Reader, assignments: const XmpAssignment[:],
                    overwrite: bool, keep_time: bool) -> i32 {
    var header: u8[>..] = [];
    if !read_at(reader, 0, min(reader.size, 64), header) { return -1; }
    let format = probe(header);
    if format == "JPEG" { return write_jpeg_xmp(path, reader, assignments, overwrite, keep_time); }
    if format == "PNG" { return write_png_xmp(path, reader, assignments, overwrite, keep_time); }
    if format == "WEBP" { return write_webp_xmp(path, reader, assignments, overwrite, keep_time); }
    if !looks_like_xml(header) { return -1; }
    var before: u8[>..] = [];
    var after: u8[>..] = [];
    if !read_packet(reader, 0, reader.size, before) { return -1; }
    let status = prepare_xmp_fields(before[..], assignments, after);
    if status != 0 { return status; }
    return exiftoose_splice(path, reader.fd, 0, before, after, overwrite, keep_time);
}
