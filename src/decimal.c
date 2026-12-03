#include "goose.h"

#include <math.h>
#include <stdio.h>

/* The CLI keeps the C locale for numeric output, including the decimal point. */
void exiftoose_format_decimal(gs_rref out, double value, int32_t precision, uint8_t fixed) {
    char text[64];
    if (precision < 0 || precision > 17 || !isfinite(value)) {
        gs_bld_append(out, "null", 4);
        return;
    }
    int length = fixed ? snprintf(text, sizeof(text), "%.*f", precision, value)
                       : snprintf(text, sizeof(text), "%.*g", precision, value);
    if (length > 0 && (size_t)length < sizeof(text)) {
        gs_bld_append(out, text, length);
    } else {
        gs_bld_append(out, "null", 4);
    }
}
