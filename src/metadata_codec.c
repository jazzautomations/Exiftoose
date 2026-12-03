#include "file_io.h"
#include "goose.h"

#include <expat.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <zlib.h>

enum { XML_START = 1, XML_END, XML_ATTRIBUTE, XML_TEXT };
enum { MAX_PACKET = 512 * 1024, MAX_EVENTS = 2 * 1024 * 1024, MAX_DEPTH = 32 };

typedef struct {
    XML_Parser parser;
    gs_rref output;
    gs_rref locations;
    bool track_locations;
    size_t used;
    unsigned depth;
    bool failed;
} XmlReader;

static void stop_xml(XmlReader *reader) {
    if (!reader->failed) {
        reader->failed = true;
        XML_StopParser(reader->parser, XML_FALSE);
    }
}

static void event(XmlReader *reader, uint8_t kind, const char *first, size_t first_len,
                  const char *value, size_t value_len) {
    if (reader->failed) return;
    size_t length = first_len + value_len + (value != NULL);
    if (length + 5 > MAX_EVENTS - reader->used) {
        stop_xml(reader);
        return;
    }
    const uint8_t size[] = {kind, (uint8_t)length, (uint8_t)(length >> 8),
                            (uint8_t)(length >> 16), (uint8_t)(length >> 24)};
    gs_bld_append(reader->output, size, sizeof(size));
    if (first_len) gs_bld_append(reader->output, first, (int64_t)first_len);
    if (value) {
        gs_bld_append(reader->output, "", 1);
        gs_bld_append(reader->output, value, (int64_t)value_len);
    }
    reader->used += length + 5;
}

static void xml_location(XmlReader *reader) {
    if (!reader->track_locations || reader->failed) return;
    XML_Index offset = XML_GetCurrentByteIndex(reader->parser);
    int count = XML_GetCurrentByteCount(reader->parser);
    if (offset < 0 || offset > MAX_PACKET || count < 0 || count > MAX_PACKET - offset) {
        stop_xml(reader);
        return;
    }
    uint32_t start = (uint32_t)offset, end = start + (uint32_t)count;
    const uint8_t bytes[] = {(uint8_t)start, (uint8_t)(start >> 8), (uint8_t)(start >> 16),
                             (uint8_t)(start >> 24), (uint8_t)end, (uint8_t)(end >> 8),
                             (uint8_t)(end >> 16), (uint8_t)(end >> 24)};
    gs_bld_append(reader->locations, bytes, sizeof(bytes));
}

static void XMLCALL start(void *context, const char *name, const char **attributes) {
    XmlReader *reader = context;
    if (++reader->depth > MAX_DEPTH) {
        stop_xml(reader);
        return;
    }
    xml_location(reader);
    event(reader, XML_START, name, strlen(name), NULL, 0);
    for (const char **attribute = attributes; *attribute && !reader->failed; attribute += 2) {
        event(reader, XML_ATTRIBUTE, attribute[0], strlen(attribute[0]),
              attribute[1], strlen(attribute[1]));
    }
}

static void XMLCALL end(void *context, const char *name) {
    (void)name;
    XmlReader *reader = context;
    reader->depth--;
    xml_location(reader);
    event(reader, XML_END, NULL, 0, NULL, 0);
}

static void XMLCALL text(void *context, const char *value, int length) {
    event(context, XML_TEXT, value, (size_t)length, NULL, 0);
}

static void XMLCALL reject_doctype(void *context, const char *name, const char *system_id,
                                   const char *public_id, int internal) {
    (void)name;
    (void)system_id;
    (void)public_id;
    (void)internal;
    stop_xml(context);
}

static void XMLCALL require_utf8(void *context, const char *version, const char *encoding,
                                  int standalone) {
    (void)version;
    (void)standalone;
    if (encoding && strcasecmp(encoding, "UTF-8") != 0) stop_xml(context);
}

static uint8_t parse_xml(ByteSlice packet, gs_rref output, bool track_locations, gs_rref locations) {
    if (packet.len <= 0 || packet.len > MAX_PACKET) return false;
    XML_Parser parser = XML_ParserCreateNS(NULL, ' ');
    if (!parser) return false;
    XmlReader reader = { .parser = parser, .output = output, .locations = locations,
                         .track_locations = track_locations };
    XML_SetUserData(parser, &reader);
    XML_SetElementHandler(parser, start, end);
    XML_SetCharacterDataHandler(parser, text);
    XML_SetStartDoctypeDeclHandler(parser, reject_doctype);
    if (track_locations) XML_SetXmlDeclHandler(parser, require_utf8);
    bool success = XML_Parse(parser, (const char *)packet.data, (int)packet.len, XML_TRUE)
                   == XML_STATUS_OK && !reader.failed;
    XML_ParserFree(parser);
    return success;
}

uint8_t exiftoose_xml_events(ByteSlice packet, gs_rref output) {
    return parse_xml(packet, output, false, (gs_rref){0});
}

uint8_t exiftoose_xml_located_events(ByteSlice packet, gs_rref output, gs_rref locations) {
    return parse_xml(packet, output, true, locations);
}

uint8_t exiftoose_inflate_metadata(ByteSlice input, gs_rref output) {
    if (input.len <= 0 || input.len > MAX_PACKET) return false;
    unsigned char *buffer = malloc(MAX_PACKET);
    if (!buffer) return false;
    uLongf output_len = MAX_PACKET;
    uLong input_len = (uLong)input.len;
    int status = uncompress2(buffer, &output_len, input.data, &input_len);
    bool success = status == Z_OK && input_len == (uLong)input.len;
    if (success) gs_bld_append(output, buffer, (int64_t)output_len);
    free(buffer);
    return success;
}

uint8_t exiftoose_deflate_metadata(ByteSlice input, gs_rref output) {
    if (input.len <= 0 || input.len > MAX_PACKET) return false;
    uLongf length = compressBound((uLong)input.len);
    unsigned char *buffer = malloc(length);
    if (!buffer) return false;
    int status = compress(buffer, &length, input.data, (uLong)input.len);
    if (status == Z_OK) gs_bld_append(output, buffer, (int64_t)length);
    free(buffer);
    return status == Z_OK;
}
