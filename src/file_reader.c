#define _FILE_OFFSET_BITS 64
#define _POSIX_C_SOURCE 200809L

#include "goose.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

#include "file_io.h"

int64_t exiftoose_crc32(ByteSlice data) {
    return (int64_t)crc32(0, data.data, (uInt)data.len);
}

uint8_t exiftoose_crc32_region(int32_t fd, int64_t offset, int64_t count, int64_t expected) {
    uint8_t buffer[65536];
    if (offset < 0 || count < 0 || offset > INT64_MAX - count) return false;
    uLong crc = crc32(0, Z_NULL, 0);
    while (count > 0) {
        size_t amount = count < (int64_t)sizeof(buffer) ? (size_t)count : sizeof(buffer);
        ssize_t n = pread(fd, buffer, amount, (off_t)offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        crc = crc32(crc, buffer, (uInt)n);
        offset += n;
        count -= n;
    }
    return (int64_t)crc == expected;
}

int32_t exiftoose_open(ByteSlice path, int64_t *size) {
    char *name = native_path(path);
    if (!name) return -1;
    int fd = open(name, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY);
    int open_error = errno;
    free(name);
    if (fd < 0) return open_error == ENOENT || open_error == ENOTDIR ? -2 : -1;

    struct stat status;
    if (fstat(fd, &status) < 0 || !S_ISREG(status.st_mode) || status.st_size < 0) {
        close(fd);
        return -1;
    }
    *size = (int64_t)status.st_size;
    return fd;
}

char *native_path(ByteSlice path) {
    if (path.len <= 0 || path.len > 1048576 ||
        memchr(path.data, '\0', (size_t)path.len)) {
        return NULL;
    }
    char *name = malloc((size_t)path.len + 1);
    if (!name) return NULL;
    memcpy(name, path.data, (size_t)path.len);
    name[path.len] = '\0';
    return name;
}

void exiftoose_close(int32_t fd) {
    close(fd);
}

/* Classify the target, keeping the symlink bit for directory ignore rules. */
int32_t exiftoose_path_kind(ByteSlice path, uint8_t *link) {
    char *name = native_path(path);
    if (!name) return 0;
    struct stat status;
    int result = lstat(name, &status);
    *link = result == 0 && S_ISLNK(status.st_mode);
    if (*link) result = stat(name, &status);
    free(name);
    if (result < 0) return 0;
    if (S_ISDIR(status.st_mode)) return 2;
    if (S_ISREG(status.st_mode)) return 1;
    return 0;
}

uint64_t exiftoose_open_dir(ByteSlice path, uint64_t *device, uint64_t *inode) {
    char *name = native_path(path);
    if (!name) return 0;
    DIR *dir = opendir(name);
    free(name);
    if (!dir) return 0;
    struct stat status;
    if (fstat(dirfd(dir), &status) < 0) {
        closedir(dir);
        return 0;
    }
    *device = (uint64_t)status.st_dev;
    *inode = (uint64_t)status.st_ino;
    return (uint64_t)(uintptr_t)dir;
}

int32_t exiftoose_next_name(uint64_t handle, ByteSlice output) {
    DIR *dir = (DIR *)(uintptr_t)handle;
    errno = 0;
    const struct dirent *entry = readdir(dir);
    if (!entry) return errno ? -1 : 0;
    size_t len = strlen(entry->d_name);
    if (len > (size_t)output.len) return -1;
    memcpy((uint8_t *)output.data, entry->d_name, len);
    return (int32_t)len;
}

void exiftoose_close_dir(uint64_t handle) {
    closedir((DIR *)(uintptr_t)handle);
}

uint8_t exiftoose_read(int32_t fd, int64_t offset, int64_t count, gs_rref output) {
    uint8_t buffer[65536];
    if (offset < 0 || count < 0 || count > (int64_t)sizeof(buffer) ||
        offset > INT64_MAX - count) {
        return false;
    }

    int64_t total = 0;
    while (total < count) {
        ssize_t n = pread(fd, buffer + total, (size_t)(count - total), (off_t)(offset + total));
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        total += n;
    }
    if (total) gs_bld_append(output, buffer, total);
    return true;
}
