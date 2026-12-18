// SPDX-License-Identifier: MIT
// Read-only extraction. Offsets change between DLL builds. Short signatures
// locate candidates only. Verify every output against the catalog or installed plugin manifest.
#pragma once
#include "../../third_party/mfxswitch/src/common/mfxswitch_weights.h"

namespace weight_dll {
constexpr uint64_t base = 1000003;

inline uint64_t fingerprint(const uint8_t *p, size_t n) {
    uint64_t value = 0;
    for (size_t i = 0; i < n; ++i) value = value * base + p[i];
    return value;
}

inline NSString *marker(NSData *bytes) {
    uint64_t h = fingerprint(static_cast<const uint8_t *>(bytes.bytes), MIN(bytes.length, 64));
    return [NSString stringWithFormat:@"%016llx", (unsigned long long)h];
}

// A rolling hit is only a candidate. Shared prefixes are common, so keep
// looking after a false match. Bound the total amount hashed on hostile input.
inline NSData *verbatim(NSData *dll, NSDictionary *file) {
    const size_t size = [file[@"bytes"] unsignedIntegerValue];
    if (!size || size > dll.length) return nil;
    const size_t window = MIN(size, 64);
    const uint64_t target = strtoull([file[@"fingerprint"] UTF8String], nullptr, 16);
    auto p = static_cast<const uint8_t *>(dll.bytes);
    uint64_t factor = 1;
    for (size_t i = 0; i < window; ++i) factor *= base;
    uint64_t h = fingerprint(p, window);
    size_t budget = dll.length;
    for (size_t pos = 0; ; ++pos) {
        if (h == target) {
            if (budget < size) return nil;
            budget -= size;
            if (mfxswitch_weights::sha256_bytes(p + pos, size) == [file[@"sha256"] UTF8String])
                return [dll subdataWithRange:NSMakeRange(pos, size)];
        }
        if (pos == dll.length - size) return nil;
        h = h * base + p[pos + window] - p[pos] * factor;
    }
}

// The optional X4R plugin declares its contiguous model bank in its
// manifest. Only accept the known XeSS bank for this uncataloged model.
inline bool supported(NSDictionary *file) {
    return [file[@"known"] boolValue] ||
        ([file[@"modelID"] isEqual:@"x4r.xess.simd"] &&
         [file[@"sha256"] isEqual:@"cd2184bc24e866b9fec40cfcde65ccaf73928d9a39ebd1efdbfffa6d528aec5f"]);
}

inline NSDictionary *extract(NSData *dll, NSArray *requirements) {
    auto p = static_cast<const uint8_t *>(dll.bytes);
    if (dll.length < 2 || p[0] != 'M' || p[1] != 'Z') return nil;
    NSMutableDictionary *files = [NSMutableDictionary dictionary];
    for (NSDictionary *file in requirements) {
        if (!supported(file) || !file[@"fingerprint"]) continue;
        if (NSData *bytes = verbatim(dll, file)) files[file[@"sha256"]] = bytes;
    }
    return files;
}
}
