import .reader;

extern fn exiftoose_xml_events(packet: const u8[:], out: u8[>..]&) -> bool;
extern fn exiftoose_xml_located_events(packet: const u8[:], out: u8[>..]&,
                                      locations: u8[>..]&) -> bool;

let XML_ELEMENT = 1;
let XML_ATTRIBUTE = 3;
let XML_TEXT = 4;

struct XmlNode {
    kind: i64,
    parent: i64,
    start: i64,
    length: i64,
    end: i64,
    location: i64,
    closing: i64,
}

fn xml_nodes(events: const u8[:], nodes: XmlNode[>..]&) -> bool {
    var offset = 0;
    var parent = -1;
    var location = 0;
    while offset < events.len {
        if !within(events.len, offset, 5) { return false; }
        let kind = events[offset] as i64;
        let size = uint32(events, offset + 1, true);
        let data = offset + 5;
        if !within(events.len, data, size) || nodes.len >= 65536 { return false; }
        if kind == 2 {
            if parent < 0 { return false; }
            nodes[parent].end = nodes.len;
            nodes[parent].closing = location;
            location += 8;
            parent = nodes[parent].parent;
        } else {
            let index = nodes.len;
            nodes.push(XmlNode { kind: kind, parent: parent, start: data, length: size,
                                 end: index + 1, location: if kind == XML_ELEMENT { location } else { -1 },
                                 closing: -1 });
            if kind == XML_ELEMENT {
                parent = index;
                location += 8;
            }
        }
        offset = data + size;
    }
    return parent == -1;
}

fn xml_data(events: const u8[:], node: XmlNode) -> const u8[:] {
    return events[node.start..node.start + node.length];
}

fn xml_attr(events: const u8[:], nodes: const XmlNode[:], index: i64, name: const u8[:]) -> const u8[:] {
    var i = index + 1;
    while i < nodes[index].end && nodes[i].kind == XML_ATTRIBUTE {
        let data = xml_data(events, nodes[i]);
        let split = byte_index(data, 0);
        if split >= 0 && data[..split] == name { return data[split + 1..]; }
        i += 1;
    }
    return "";
}

fn xml_text(events: const u8[:], nodes: const XmlNode[:], parent: i64, out: u8[>..]&) -> bool {
    for node in nodes[parent + 1..nodes[parent].end] {
        if node.kind == XML_ELEMENT { return false; }
        if node.kind == XML_TEXT { out.append(xml_data(events, node)); }
    }
    return true;
}
