import .reader;
import .output;
import .bmff_atoms;
import .tiff;
import .xmp;

struct ImageExtent {
    width: i64,
    height: i64,
}

struct ItemAssociation {
    id: i64,
    property: i64,
}

fn heif_property_indices(box: Reader, entries: ItemAssociation[>..]&) -> bool {
    var bytes: u8[>..] = [];
    if box.size < 8 || !read_packet(box, 0, box.size, bytes) || bytes[0] > 1 { return false; }
    let count = uint32(bytes, 4, false);
    if count > 4096 { return false; }
    let id_width = if bytes[0] == 0 { 2 } else { 4 };
    let wide = (bytes[3] & 1) != 0;
    let width = if wide { 2 } else { 1 };
    let mask = if wide { 0x7fff } else { 0x7f };
    var pos = 8;
    for i in count {
        let id = be_integer(bytes, pos, id_width);
        pos += id_width;
        if id < 0 || !within(bytes.len, pos, 1) { return false; }
        let refs = bytes[pos] as i64;
        pos += 1;
        if refs > 16384 - entries.len || !within(bytes.len, pos, refs * width) { return false; }
        for j in refs {
            let property = be_integer(bytes, pos, width) & mask;
            entries.push(ItemAssociation { id: id, property: property });
            pos += width;
        }
    }
    return pos == bytes.len;
}

fn heif_size(parent: Reader, primary: i64, budget: i64&, out: u8[>..]&,
             keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    var props: ImageExtent[>..] = [];
    var relations: ItemAssociation[>..] = [];
    var pos = 0;
    while pos < parent.size {
        var atom = Atom { code: [0; 4], payload: parent };
        if !next_atom(parent, pos, budget, atom) { return false; }
        if atom.code[..] == "ipco" {
            var offset = 0;
            while offset < atom.payload.size {
                if props.len >= 4096 { return false; }
                var property = Atom { code: [0; 4], payload: parent };
                if !next_atom(atom.payload, offset, budget, property) { return false; }
                var extent = ImageExtent { width: 0, height: 0 };
                if property.code[..] == "ispe" {
                    var data: u8[>..] = [];
                    if !read_at(property.payload, 0, 12, data) { return false; }
                    extent.width = uint32(data, 4, false);
                    extent.height = uint32(data, 8, false);
                }
                props.push(extent);
            }
        } else if atom.code[..] == "ipma" {
            if !heif_property_indices(atom.payload, relations) { return false; }
        }
    }
    for entry in relations {
        if entry.property > props.len { return false; }
        if entry.id != primary || entry.property == 0 { continue; }
        let size = props[entry.property - 1];
        if size.width > 0 && size.height > 0 {
            emit_tag(out, keys, options, tags, "File", "ImageWidth", size.width, "", true);
            emit_tag(out, keys, options, tags, "File", "ImageHeight", size.height, "", true);
        }
    }
    return true;
}

struct ImageMetadata {
    id: i64,
    exif: bool,
}

fn heif_items(parent: Reader, budget: i64&, items: ImageMetadata[>..]&) -> bool {
    var header: u8[>..] = [];
    if parent.size < 6 || !read_at(parent, 0, min(parent.size, 8), header) || header[0] > 1 { return false; }
    let count_width = if header[0] == 0 { 2 } else { 4 };
    let count = be_integer(header, 4, count_width);
    if count < 0 || count > 4096 { return false; }
    var pos = 4 + count_width;
    for i in count {
        var atom = Atom { code: [0; 4], payload: parent };
        if !next_atom(parent, pos, budget, atom) || atom.code[..] != "infe" { return false; }
        var entry: u8[>..] = [];
        if atom.payload.size < 4 || atom.payload.size > 4096 || !read_packet(atom.payload, 0, atom.payload.size, entry) {
            return false;
        }
        if entry[0] != 2 && entry[0] != 3 { continue; }
        let id_width = if entry[0] == 2 { 2 } else { 4 };
        let at = 4 + id_width + 2;
        if entry.len < at + 4 { return false; }
        if uint16(entry, 4 + id_width, false) != 0 { continue; }
        let id = be_integer(entry, 4, id_width);
        let kind = entry[at..at + 4];
        if kind == "Exif" {
            items.push(ImageMetadata { id: id, exif: true });
        } else if kind == "mime" {
            let name = entry[at + 4..];
            let split = byte_index(name, 0);
            if split < 0 { return false; }
            let mime = name[split + 1..];
            let end = byte_index(mime, 0);
            if end < 0 { return false; }
            if mime[..end] == "application/rdf+xml" &&
               (end + 1 == mime.len || mime[end + 1] == 0) {
                items.push(ImageMetadata { id: id, exif: false });
            }
        }
    }
    return pos == parent.size;
}

fn heif_exif(reader: Reader, out: u8[>..]&, keys: EmittedTag[>..]&,
             options: Options, tags: u8[:][:]) -> bool {
    var prefix: u8[>..] = [];
    if !read_at(reader, 0, 4, prefix) { return false; }
    let offset = 4 + uint32(prefix, 0, false);
    if !within(reader.size, offset, 8) { return false; }
    let tiff = Reader { fd: reader.fd, start: reader.start + offset, size: reader.size - offset };
    var orientation = no_orientation();
    var packet_options = options;
    var no_source: u8[>..] = [];
    packet_options.source_path = no_source[..];
    if !emit_file_packet(tiff, 0, tiff.size, out, keys, packet_options, tags, "EXIF", "EXIF") { return false; }
    return read_tiff(tiff, out, keys, options, tags, orientation, "File");
}

fn heif_locations(root: Reader, box: Reader, inline: Reader, items: const ImageMetadata[:],
                  out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    var data: u8[>..] = [];
    if box.size < 8 || !read_packet(box, 0, box.size, data) || data[0] > 2 { return false; }
    let version = data[0];
    let offset_size = data[4] >> 4;
    let length_size = data[4] & 15;
    let base_size = data[5] >> 4;
    let index_size = if version == 0 { 0 } else { data[5] & 15 };
    if offset_size > 8 || length_size > 8 || base_size > 8 || index_size > 8 { return false; }
    let id_size = if version < 2 { 2 } else { 4 };
    let count = be_integer(data, 6, id_size);
    if count < 0 || count > 4096 { return false; }
    var pos = 6 + id_size;
    for i in count {
        let id = be_integer(data, pos, id_size);
        pos += id_size;
        let method = if version == 0 { 0 } else { be_integer(data, pos, 2) & 15 };
        if version > 0 { pos += 2; }
        if id < 0 || !within(data.len, pos, base_size + 4) { return false; }
        let reference = uint16(data, pos, false);
        let base = be_integer(data, pos + 2, base_size);
        let count_extents = uint16(data, pos + 2 + base_size, false);
        pos += 4 + base_size;
        let size = index_size + offset_size + length_size;
        if base < 0 || count_extents > 1024 || !within(data.len, pos, count_extents * size) { return false; }

        var kind = -1;
        for item in items {
            if item.id == id { kind = if item.exif { 1 } else { 0 }; break; }
        }
        if kind < 0 || reference != 0 || method > 1 || (kind == 1 && count_extents != 1) {
            pos += count_extents * size;
            continue;
        }
        let carrier = if method == 0 { root } else { inline };
        var packet: u8[>..] = [];
        for j in count_extents {
            let offset = be_integer(data, pos + index_size, offset_size);
            let length = be_integer(data, pos + index_size + offset_size, length_size);
            pos += size;
            if !within(carrier.size, base, offset) { return false; }
            let start = base + offset;
            let length_read = if length_size == 0 { carrier.size - start } else { length };
            if !within(carrier.size, start, length_read) { return false; }
            if kind == 1 {
                let span = Reader { fd: carrier.fd, start: carrier.start + start, size: length_read };
                if !heif_exif(span, out, keys, options, tags) { return false; }
            } else {
                if length_read > MAX_METADATA_PACKET - packet.len ||
                   !read_packet(carrier, start, length_read, packet) { return false; }
            }
        }
        if kind == 0 && packet.len > 0 && !read_xmp(packet, out, keys, options, tags) { return false; }
    }
    return pos == data.len;
}

fn read_heif(root: Reader, meta: Reader, start: i64, budget: i64&, out: u8[>..]&,
              keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    let empty = Reader { fd: root.fd, start: 0, size: 0 };
    var locations = empty;
    var properties = empty;
    var inline = empty;
    var primary = -1;
    var pos = start;
    var items: ImageMetadata[>..] = [];
    while pos < meta.size {
        var atom = Atom { code: [0; 4], payload: meta };
        if !next_atom(meta, pos, budget, atom) { return false; }
        let code = atom.code[..];
        if code == "pitm" {
            var data: u8[>..] = [];
            if atom.payload.size < 6 || !read_at(atom.payload, 0, min(atom.payload.size, 8), data) ||
               data[0] > 1 { return false; }
            primary = be_integer(data, 4, if data[0] == 0 { 2 } else { 4 });
            if primary < 0 { return false; }
        } else if code == "iloc" {
            locations = atom.payload;
        } else if code == "iinf" {
            if !heif_items(atom.payload, budget, items) { return false; }
        } else if code == "idat" {
            inline = atom.payload;
        } else if code == "iprp" {
            properties = atom.payload;
        }
    }
    if properties.size > 0 && !heif_size(properties, primary, budget, out, keys, options, tags) { return false; }
    if items.len > 0 && locations.size > 0 &&
       !heif_locations(root, locations, inline, items, out, keys, options, tags) { return false; }
    return true;
}
