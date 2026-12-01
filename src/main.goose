// Experimental format probe, not a metadata extractor.
import os;

fn probe(data: const u8[:]) -> const u8[:] {
    if data.len >= 3 {
        if data[0] == 255 && data[1] == 216 && data[2] == 255 {
            return "JPEG";
        }
    }
    if data.len >= 8 {
        if data[0] == 137 && data[1] == 80 && data[2] == 78 &&
           data[3] == 71 && data[4] == 13 && data[5] == 10 &&
           data[6] == 26 && data[7] == 10 {
            return "PNG";
        }
    }
    if data.len >= 6 {
        if data[..6] == "GIF87a" || data[..6] == "GIF89a" {
            return "GIF";
        }
    }
    if data.len >= 4 {
        if (data[0] == 73 && data[1] == 73 && data[2] == 42 && data[3] == 0) ||
           (data[0] == 77 && data[1] == 77 && data[2] == 0 && data[3] == 42) {
            return "TIFF";
        }
    }
    return "UNKNOWN";
}

fn main() {
    let a = args();
    if a.len != 3 {
        write_stderr("usage: exiftoose --probe FILE\n");
        exit(2);
    }
    if a[1] != "--probe" {
        write_stderr("unsupported option; only --probe is implemented\n");
        exit(2);
    }
    var data: u8[>..] = [];
    let count = read_file(a[2], 0, 8, data);
    if count < 0 {
        write_stderr("cannot read input file\n");
        exit(1);
    }
    print(probe(data));
}
