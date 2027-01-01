#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/// Takes the next piece of the result. Returning false ends the whole thing.
typedef bool (*CDecompressOutput)(void *context, const uint8_t *bytes, size_t count);

// All of these go through the input once and hand over the result piece by piece, so its size does not matter for
// memory. They return false when the input is damaged or cut short, or when the output has had enough.
bool CDecompressGzip(const uint8_t *input, size_t size, CDecompressOutput output, void *context);
bool CDecompressBzip2(const uint8_t *input, size_t size, CDecompressOutput output, void *context);
bool CDecompressZstd(const uint8_t *input, size_t size, CDecompressOutput output, void *context);
