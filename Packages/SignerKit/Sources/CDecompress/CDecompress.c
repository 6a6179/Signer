#include "CDecompress.h"

#include <bzlib.h>
#include <limits.h>
#include <zlib.h>

// The official decoder in one file, from the 1.5.7 release. iOS has none. See zstd/LICENSE.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Weverything"
#include "zstd/zstddeclib.c"
#pragma clang diagnostic pop

enum { pieceSize = 128 * 1024 };

/// How much of the input to offer at a time. The counters of zlib and bzip2 are only 32 bits wide.
static unsigned nextPiece(size_t rest) { return rest > INT_MAX ? INT_MAX : (unsigned)rest; }

bool CDecompressGzip(const uint8_t *input, size_t size, CDecompressOutput output, void *context) {
    z_stream stream = {0};
    // The largest window, and 16 more to say that there is a gzip header.
    if (inflateInit2(&stream, 15 + 16) != Z_OK) return false;
    uint8_t piece[pieceSize];
    size_t position = 0;
    int status = Z_OK;
    while (status == Z_OK) {
        if (stream.avail_in == 0) {
            stream.next_in = (uint8_t *)input + position;
            stream.avail_in = nextPiece(size - position);
            position += stream.avail_in;
        }
        stream.next_out = piece;
        stream.avail_out = pieceSize;
        // At the end of the input this reports an error, unless the end of the contents was reached as well.
        status = inflate(&stream, Z_NO_FLUSH);
        size_t count = pieceSize - stream.avail_out;
        if (count > 0 && !output(context, piece, count)) break;
    }
    inflateEnd(&stream);
    return status == Z_STREAM_END;
}

bool CDecompressBzip2(const uint8_t *input, size_t size, CDecompressOutput output, void *context) {
    bz_stream stream = {0};
    if (BZ2_bzDecompressInit(&stream, 0, 0) != BZ_OK) return false;
    char piece[pieceSize];
    size_t position = 0;
    int status = BZ_OK;
    while (status == BZ_OK) {
        if (stream.avail_in == 0) {
            stream.next_in = (char *)input + position;
            stream.avail_in = nextPiece(size - position);
            position += stream.avail_in;
        }
        unsigned before = stream.avail_in;
        stream.next_out = piece;
        stream.avail_out = pieceSize;
        status = BZ2_bzDecompress(&stream);
        size_t count = pieceSize - stream.avail_out;
        if (count > 0 && !output(context, (const uint8_t *)piece, count)) break;
        // It does not mind being asked again and again without getting anywhere.
        if (status == BZ_OK && count == 0 && before == stream.avail_in) break;
    }
    BZ2_bzDecompressEnd(&stream);
    return status == BZ_STREAM_END;
}

bool CDecompressZstd(const uint8_t *input, size_t size, CDecompressOutput output, void *context) {
    ZSTD_DStream *stream = ZSTD_createDStream();
    if (stream == NULL) return false;
    // The file says how much memory it needs. Nothing that makes packages asks for more than 8 MB.
    ZSTD_DCtx_setParameter(stream, ZSTD_d_windowLogMax, 26);
    uint8_t piece[pieceSize];
    ZSTD_inBuffer in = {input, size, 0};
    // What it still expects, and zero at the end of the contents.
    size_t status = 1;
    while (status != 0) {
        ZSTD_outBuffer out = {piece, pieceSize, 0};
        size_t before = in.pos;
        status = ZSTD_decompressStream(stream, &out, &in);
        if (ZSTD_isError(status)) break;
        if (out.pos > 0 && !output(context, piece, out.pos)) { status = 1; break; }
        if (status != 0 && out.pos == 0 && in.pos == before) break;
    }
    ZSTD_freeDStream(stream);
    return status == 0;
}
