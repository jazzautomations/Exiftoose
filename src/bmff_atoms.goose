import .reader;

struct Atom {
    code: u8[4],
    payload: Reader,
}

fn next_atom(parent: Reader, pos: i64&, budget: i64&, atom: Atom&) -> bool {
    if budget <= 0 { return false; }
    budget -= 1;
    var header: u8[>..] = [];
    if !read_at(parent, pos, 8, header) { return false; }
    let code: u8[4] = [header[4], header[5], header[6], header[7]];
    var size = uint32(header, 0, false);
    var prefix = 8;
    if size == 1 {
        var extended: u8[>..] = [];
        if !read_at(parent, pos + 8, 8, extended) { return false; }
        size = be_integer(extended, 0, 8);
        prefix = 16;
    } else if size == 0 {
        size = parent.size - pos;
    }
    if code[..] == "uuid" { prefix += 16; }
    if size < prefix || !within(parent.size, pos, size) { return false; }
    atom = Atom { code: code, payload: Reader { fd: parent.fd, start: parent.start + pos + prefix,
                                              size: size - prefix } };
    pos += size;
    return true;
}
