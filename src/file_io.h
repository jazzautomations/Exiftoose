#ifndef EXIFTOOSE_FILE_IO_H
#define EXIFTOOSE_FILE_IO_H

#include <stdint.h>

/* Goose v2026.3 passes a byte slice as its data pointer followed by length. */
typedef struct {
    const uint8_t *data;
    int64_t len;
} ByteSlice;

char *native_path(ByteSlice path);

#endif
