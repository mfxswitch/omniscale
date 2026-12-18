// SPDX-License-Identifier: MIT
// Objective-C++ reader for MFXSwitch weights. No registration or writes.
#pragma once
#import <Foundation/Foundation.h>
#include <CommonCrypto/CommonDigest.h>
#include <cerrno>
#include <fcntl.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>

#if TARGET_OS_OSX
#include "mfxswitch_registry.h"
#endif

namespace mfxswitch_weights {

static inline std::string sha256_bytes(const void *bytes, size_t length) {
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    auto p = static_cast<const unsigned char *>(bytes);
    while (length) {
        CC_LONG n = length > UINT32_MAX ? UINT32_MAX : CC_LONG(length);
        CC_SHA256_Update(&context, p, n);
        p += n;
        length -= n;
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &context);
    const char *hex = "0123456789abcdef";
    std::string result;
    result.reserve(64);
    for (unsigned char byte : digest) {
        result += hex[byte >> 4];
        result += hex[byte & 15];
    }
    return result;
}

// First three 11-bit groups, most significant bit first. The full digest
// remains the identity. No additional checksum or hashing step is involved.
static inline std::string legacyWeightName(const std::string &digest) {
    if (digest.size() != 64 || digest.find_first_not_of("0123456789abcdef") != std::string::npos)
        return {};
    static constexpr const char *words[] = {
#include "bip39_english.inc"
    };
    static_assert(sizeof(words) / sizeof(*words) == 2048);
    uint64_t prefix = 0;
    for (size_t i = 0; i < 9; ++i) {
        char c = digest[i];
        prefix = (prefix << 4) | (c <= '9' ? c - '0' : c - 'a' + 10);
    }
    std::string name;
    for (int shift : {25, 14, 3}) {
        name += words[(prefix >> shift) & 2047];
        name += '-';
    }
    return name + digest;
}

static inline std::string weightName(const std::string &digest, std::string fingerprint = {}) {
    auto name = legacyWeightName(digest);
    if (name.empty()) return {};
    if (fingerprint.empty()) return name;
    if (fingerprint.size() != 16 || fingerprint.find_first_not_of("0123456789abcdef") != std::string::npos)
        return {};
    return name.insert(name.size() - 64, fingerprint + "-");
}

// Read from one descriptor and hash the actual bytes the caller will use.
// Bound allocation by the model's expected size even for an untrusted store.
static inline NSData *readAndClose(int fd, size_t size, const std::string &digest) {
    if (fd < 0) return nil;
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size != off_t(size)) {
        close(fd);
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithLength:size];
    size_t offset = 0;
    while (offset < size) {
        ssize_t n = read(fd, static_cast<char *>(data.mutableBytes) + offset, size - offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        offset += n;
    }
    close(fd);
    return offset == size && sha256_bytes(data.bytes, size) == digest ? data : nil;
}

static inline NSData *resolve(NSString *local, const std::string &modelID, size_t size,
                              const std::string &digest, NSString *testRegistry = nil,
                              const std::string &fingerprint = {}) {
    if (digest.size() != 64 || digest.find_first_not_of("0123456789abcdef") != std::string::npos)
        return nil;
    if (local) {
        int fd = open(local.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
        if (NSData *bytes = readAndClose(fd, size, digest)) return bytes;
    }
#if TARGET_OS_OSX
    if (modelID.empty() || modelID == "." || modelID == ".." ||
        modelID.find_first_of("/\\") != std::string::npos || modelID.find('\0') != std::string::npos)
        return nil;
    NSString *model = [NSString stringWithUTF8String:modelID.c_str()];
    if (!model) return nil;
    NSString *registry = testRegistry ?: mfxswitch::registryDirectory();
    if (!registry.isAbsolutePath) return nil;
    NSString *root = [registry stringByAppendingPathComponent:@"weights/sha256"];
    NSString *folder = [root stringByAppendingPathComponent:model];
    // A sandbox can allow the final target without allowing access to the
    // model directory. Reject a visible directory link, but never require
    // directory access to read a known digest.
    struct stat st;
    if (lstat(folder.fileSystemRepresentation, &st) == 0 && !S_ISDIR(st.st_mode)) return nil;
    const auto current = weightName(digest, fingerprint);
    if (current.empty()) return nil;
    const auto legacy = legacyWeightName(digest);
    const std::string names[] = {current, legacy, digest};
    for (int i = current == legacy ? 1 : 0; i < 3; ++i) {
        const auto &name = names[i];
        NSString *path = [folder stringByAppendingPathComponent:@(name.c_str())];
        int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY);
        if (fd >= 0) return readAndClose(fd, size, digest);
        if (errno != ENOENT) return nil;
    }
    // Pre-fingerprint plugins can also use a modern backup restored before
    // installation. Direct opens above still work where listing is denied.
    if (fingerprint.empty()) {
        NSString *prefix = @(legacy.substr(0, legacy.size() - 64).c_str());
        NSString *suffix = [@"-" stringByAppendingString:@(digest.c_str())];
        for (NSString *entry in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
            if (entry.length != prefix.length + 16 + suffix.length ||
                ![entry hasPrefix:prefix] || ![entry hasSuffix:suffix]) continue;
            NSString *marker = [entry substringWithRange:NSMakeRange(prefix.length, 16)];
            if (weightName(digest, marker.UTF8String) != entry.UTF8String) continue;
            NSString *path = [folder stringByAppendingPathComponent:entry];
            int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY);
            if (fd >= 0) return readAndClose(fd, size, digest);
            if (errno != ENOENT) return nil;
        }
    }
    return nil;
#else
    (void)fingerprint;
    (void)testRegistry;
    (void)modelID;
    return nil;
#endif
}

} // namespace mfxswitch_weights
