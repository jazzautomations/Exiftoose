struct DeleteRange {
    start: i64,
    end: i64,
}

extern fn exiftoose_delete_ranges(path: const u8[:], fd: i32, ranges: const DeleteRange[:],
                                  overwrite: bool, keep_time: bool) -> i32;
extern fn exiftoose_insert_and_delete(path: const u8[:], fd: i32, offset: i64,
                                      replacement: const u8[:], ranges: const DeleteRange[:],
                                      overwrite: bool, keep_time: bool) -> i32;

struct FilePatch {
    offset: i64,
    start: i64,
    length: i64,
}

extern fn exiftoose_patch_and_append(path: const u8[:], fd: i32, eof: i64,
                                     patches: const FilePatch[:], before: const u8[:],
                                     after: const u8[:], suffix: const u8[:],
                                     overwrite: bool, keep_time: bool) -> i32;

extern fn exiftoose_edit_file(path: const u8[:], fd: i32, offset: i64,
                              replacement: const u8[:], ranges: const DeleteRange[:],
                              patches: const FilePatch[:], before: const u8[:], after: const u8[:],
                              overwrite: bool, keep_time: bool) -> i32;
