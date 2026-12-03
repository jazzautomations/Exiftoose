import .reader;
import .output;
import .jpeg;
import .tiff;

fn read_panasonic_preview(reader: Reader, head: const u8[:], out: u8[>..]&,
                          keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) -> bool {
    let little = head[..2] == "II";
    let first = uint32(head, 4, little);
    var count_bytes: u8[>..] = [];
    if !read_at(reader, first, 2, count_bytes) { return false; }
    let count = uint16(count_bytes, 0, little);
    var entries: u8[>..] = [];
    if count > MAX_TIFF_ENTRIES || !read_at(reader, first + 2, count * 12, entries) { return false; }
    for index in count {
        let start = index * 12;
        if uint16(entries, start, little) != 0x2e { continue; }
        let kind = uint16(entries, start + 2, little);
        let size = uint32(entries, start + 4, little);
        let offset = uint32(entries, start + 8, little);
        if kind != 7 && kind != 1 { continue; }
        if offset < 8 || size < 3 || !within(reader.size, offset, size) { return false; }
        var signature: u8[>..] = [];
        if !read_at(reader, offset, 3, signature) || probe(signature) != "JPEG" { return false; }
        let preview = Reader { fd: reader.fd, start: reader.start + offset, size: size };
        var orientation = no_orientation();
        return emit_file_packet(preview, 0, preview.size, out, keys, options, tags, "IFD0", "JpgFromRaw") &&
               read_jpeg(preview, out, keys, options, tags, orientation, false);
    }
    return true;
}
