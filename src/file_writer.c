#define _FILE_OFFSET_BITS 64
#define _POSIX_C_SOURCE 200809L

#include "file_io.h"

#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

uint8_t exiftoose_lock(int32_t fd) {
    return flock(fd, LOCK_EX | LOCK_NB) == 0;
}

static bool same_inode(struct stat a, struct stat b) {
    return a.st_dev == b.st_dev && a.st_ino == b.st_ino;
}

static bool unchanged(struct stat a, struct stat b, bool compare_ctime) {
    if (!same_inode(a, b) || a.st_size != b.st_size) return false;
#if defined(__APPLE__)
    if (a.st_mtimespec.tv_sec != b.st_mtimespec.tv_sec ||
        a.st_mtimespec.tv_nsec != b.st_mtimespec.tv_nsec) return false;
    return !compare_ctime || (a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec &&
        a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec);
#else
    if (a.st_mtim.tv_sec != b.st_mtim.tv_sec ||
        a.st_mtim.tv_nsec != b.st_mtim.tv_nsec) return false;
    return !compare_ctime || (a.st_ctim.tv_sec == b.st_ctim.tv_sec &&
        a.st_ctim.tv_nsec == b.st_ctim.tv_nsec);
#endif
}

static bool has_no_extended_attributes(int fd) {
#if defined(__APPLE__)
    ssize_t count = flistxattr(fd, NULL, 0, 0);
#else
    ssize_t count = flistxattr(fd, NULL, 0);
#endif
    return count == 0 || (count < 0 && errno == ENOTSUP);
}

static bool write_all(int fd, const uint8_t *data, size_t length) {
    while (length) {
        ssize_t count = write(fd, data, length);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) return false;
        data += count;
        length -= (size_t)count;
    }
    return true;
}

static bool copy_range(int source, int destination, off_t position, off_t length) {
    uint8_t bytes[65536];
    while (length > 0) {
        size_t limit = length < (off_t)sizeof(bytes) ? (size_t)length : sizeof(bytes);
        ssize_t count = pread(source, bytes, limit, position);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0 || !write_all(destination, bytes, (size_t)count)) return false;
        position += count;
        length -= count;
    }
    return true;
}

static bool matches_bytes(int fd, off_t position, ByteSlice expected) {
    uint8_t bytes[4096];
    int64_t checked = 0;
    while (checked < expected.len) {
        int64_t remaining = expected.len - checked;
        size_t limit = remaining < (int64_t)sizeof(bytes) ? (size_t)remaining : sizeof(bytes);
        ssize_t count = pread(fd, bytes, limit, position + checked);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0 || memcmp(bytes, expected.data + checked, (size_t)count) != 0) return false;
        checked += count;
    }
    return true;
}

static int temporary_copy(int dir, char name[64]) {
    for (unsigned i = 0; i < 256; i++) {
        snprintf(name, 64, ".exiftoose-%ld-%u", (long)getpid(), i);
        int fd = openat(dir, name, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
        if (fd >= 0 || errno != EEXIST) return fd;
    }
    return -1;
}

static bool preserve_mtime(int fd, struct stat original) {
#if defined(__APPLE__)
    const struct timespec modified = original.st_mtimespec;
#else
    const struct timespec modified = original.st_mtim;
#endif
    const struct timespec times[] = { { .tv_nsec = UTIME_OMIT }, modified };
    return futimens(fd, times) == 0;
}

typedef struct {
    int64_t start;
    int64_t end;
} DeleteRange;

typedef struct {
    const DeleteRange *data;
    int64_t len;
} DeleteRanges;

typedef struct {
    int64_t offset;
    int64_t start;
    int64_t length;
} FilePatch;

typedef struct {
    const FilePatch *data;
    int64_t len;
} FilePatches;

static bool validate_patches(int fd, FilePatches patches, ByteSlice before,
                             ByteSlice after, int64_t limit) {
    if (patches.len < 0 || patches.len > 32 || before.len != after.len ||
        before.len < 0 || before.len > 1024 * 1024) return false;
    int64_t cursor = 0;
    for (int64_t i = 0; i < patches.len; ++i) {
        FilePatch patch = patches.data[i];
        if (patch.offset < cursor || patch.offset > limit || patch.length <= 0 ||
            patch.length > limit - patch.offset || patch.start < 0 ||
            patch.start > before.len || patch.length > before.len - patch.start ||
            !matches_bytes(fd, patch.offset, (ByteSlice){before.data + patch.start, patch.length}))
            return false;
        cursor = patch.offset + patch.length;
    }
    return true;
}

static bool copy_patched_prefix(int source, int destination, FilePatches patches,
                                ByteSlice after, int64_t limit) {
    int64_t cursor = 0;
    for (int64_t i = 0; i < patches.len; ++i) {
        FilePatch patch = patches.data[i];
        ByteSlice bytes = {after.data + patch.start, patch.length};
        if (!copy_range(source, destination, cursor, patch.offset - cursor) ||
            !write_all(destination, bytes.data, (size_t)bytes.len) ||
            !matches_bytes(destination, patch.offset, bytes)) return false;
        cursor = patch.offset + patch.length;
    }
    return copy_range(source, destination, cursor, limit - cursor);
}

static bool validate_ranges(DeleteRanges ranges, int64_t cursor, int64_t size, int64_t *new_size) {
    if (ranges.len < 0 || ranges.len > 8192) return false;
    for (int64_t i = 0; i < ranges.len; ++i) {
        DeleteRange range = ranges.data[i];
        if (range.start < cursor || range.end <= range.start || range.end > size) return false;
        *new_size -= range.end - range.start;
        cursor = range.end;
    }
    return true;
}

static bool copy_retained_ranges(int source, int destination, DeleteRanges ranges,
                                 int64_t cursor, int64_t size) {
    for (int64_t i = 0; i < ranges.len; ++i) {
        DeleteRange range = ranges.data[i];
        if (!copy_range(source, destination, cursor, range.start - cursor)) return false;
        cursor = range.end;
    }
    return copy_range(source, destination, cursor, size - cursor);
}

/* Keep the backup linked to the original inode and install the validated
   copy with one rename. The caller still holds the original inode lock. */
static int32_t apply_file_edit(ByteSlice path, int32_t source, int64_t offset,
                               ByteSlice expected, ByteSlice replacement, DeleteRanges ranges,
                               FilePatches patches, ByteSlice before, ByteSlice after, bool at_end,
                               uint8_t overwrite, uint8_t keep_time) {
    int32_t result = -1;
    char *full = native_path(path);
    if (!full) return result;
    char *slash = strrchr(full, '/');
    const char *name = slash ? slash + 1 : full;
    const char *parent = ".";
    if (slash == full) {
        parent = "/";
    } else if (slash) {
        *slash = '\0';
        parent = full;
    }

    int dir = open(parent, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    char *backup = NULL;
    char temp[64];
    int destination = -1;
    bool made_backup = false;
    struct stat original, current, copy;
    if (dir < 0 || !*name || fstat(source, &original) < 0 ||
        fstatat(dir, name, &current, AT_SYMLINK_NOFOLLOW) < 0 ||
        !S_ISREG(current.st_mode) || !unchanged(original, current, true) ||
        original.st_nlink != 1 || (original.st_mode & 07000) != 0 ||
        !has_no_extended_attributes(source) ||
        expected.len < 0 || expected.len > 8 * 1024 * 1024 ||
        replacement.len < 0 || replacement.len > 8 * 1024 * 1024 ||
        offset < 0 || offset > original.st_size || (at_end && offset != original.st_size) ||
        expected.len > original.st_size - offset ||
        original.st_size - expected.len > INT64_MAX - replacement.len ||
        !matches_bytes(source, offset, expected)) goto done;
    int64_t cursor = offset + expected.len;
    int64_t new_size = original.st_size - expected.len + replacement.len;
    if (!validate_ranges(ranges, cursor, original.st_size, &new_size) ||
        !validate_patches(source, patches, before, after, offset)) goto done;

    if (!overwrite) {
        size_t backup_length = strlen(name) + sizeof("_original");
        backup = malloc(backup_length);
        if (!backup) goto done;
        snprintf(backup, backup_length, "%s_original", name);
        if (fstatat(dir, backup, &current, AT_SYMLINK_NOFOLLOW) == 0) {
            if (!S_ISREG(current.st_mode) || same_inode(original, current)) goto done;
        } else if (errno != ENOENT) {
            goto done;
        }
    }

    destination = temporary_copy(dir, temp);
    if (destination < 0 || !copy_patched_prefix(source, destination, patches, after, offset) ||
        !write_all(destination, replacement.data, (size_t)replacement.len) ||
        !copy_retained_ranges(source, destination, ranges, cursor, original.st_size) ||
        !matches_bytes(destination, offset, replacement) || fstat(destination, &copy) < 0 ||
        copy.st_size != new_size) goto done;
    if ((copy.st_uid != original.st_uid || copy.st_gid != original.st_gid) &&
        fchown(destination, original.st_uid, original.st_gid) < 0) goto done;
    if (fchmod(destination, original.st_mode & 0777) < 0 ||
        (keep_time && !preserve_mtime(destination, original)) || fsync(destination) < 0 ||
        fstatat(dir, name, &current, AT_SYMLINK_NOFOLLOW) < 0 ||
        !unchanged(original, current, true)) goto done;

    if (backup) {
        if (linkat(dir, name, dir, backup, 0) == 0) {
            made_backup = true;
        } else if (errno != EEXIST ||
                   fstatat(dir, backup, &current, AT_SYMLINK_NOFOLLOW) < 0 ||
                   !S_ISREG(current.st_mode) || same_inode(original, current)) {
            goto done;
        }
    }
    if (fsync(dir) < 0 || fstatat(dir, name, &current, AT_SYMLINK_NOFOLLOW) < 0 ||
        !unchanged(original, current, !made_backup) || renameat(dir, temp, dir, name) < 0) goto done;
    result = fsync(dir) == 0 ? 0 : 1;

done:
    if (destination >= 0) {
        close(destination);
        if (result < 0) unlinkat(dir, temp, 0);
    }
    if (made_backup && result < 0 &&
        fstatat(dir, backup, &current, AT_SYMLINK_NOFOLLOW) == 0 &&
        same_inode(original, current)) unlinkat(dir, backup, 0);
    if (dir >= 0) close(dir);
    free(backup);
    free(full);
    return result;
}

int32_t exiftoose_splice(ByteSlice path, int32_t source, int64_t offset,
                         ByteSlice expected, ByteSlice replacement,
                         uint8_t overwrite, uint8_t keep_time) {
    return apply_file_edit(path, source, offset, expected, replacement, (DeleteRanges){0},
                           (FilePatches){0}, (ByteSlice){0}, (ByteSlice){0}, false, overwrite, keep_time);
}

int32_t exiftoose_delete_ranges(ByteSlice path, int32_t source, DeleteRanges ranges,
                                uint8_t overwrite, uint8_t keep_time) {
    return apply_file_edit(path, source, 0, (ByteSlice){0}, (ByteSlice){0}, ranges,
                           (FilePatches){0}, (ByteSlice){0}, (ByteSlice){0}, false, overwrite, keep_time);
}

int32_t exiftoose_insert_and_delete(ByteSlice path, int32_t source, int64_t offset,
                                    ByteSlice replacement, DeleteRanges ranges,
                                    uint8_t overwrite, uint8_t keep_time) {
    return apply_file_edit(path, source, offset, (ByteSlice){0}, replacement, ranges,
                           (FilePatches){0}, (ByteSlice){0}, (ByteSlice){0}, false, overwrite, keep_time);
}


int32_t exiftoose_patch_and_append(ByteSlice path, int32_t source, int64_t eof,
                                   FilePatches patches, ByteSlice before, ByteSlice after,
                                   ByteSlice append, uint8_t overwrite, uint8_t keep_time) {
    return apply_file_edit(path, source, eof, (ByteSlice){0}, append, (DeleteRanges){0},
                           patches, before, after, true, overwrite, keep_time);
}

int32_t exiftoose_edit_file(ByteSlice path, int32_t source, int64_t offset,
                            ByteSlice replacement, DeleteRanges ranges, FilePatches patches,
                            ByteSlice before, ByteSlice after,
                            uint8_t overwrite, uint8_t keep_time) {
    return apply_file_edit(path, source, offset, (ByteSlice){0}, replacement, ranges,
                           patches, before, after, false, overwrite, keep_time);
}
