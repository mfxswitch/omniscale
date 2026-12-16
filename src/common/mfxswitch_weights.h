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
#include "mfxswitch_home.h"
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
                              const std::string &digest, NSString *(*homeDirectory)() = nullptr) {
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
    NSString *home = homeDirectory ? homeDirectory() : mfxswitch::accountHomeDirectory();
    if (!home.isAbsolutePath) return nil;
    NSString *root = [home stringByAppendingPathComponent:
                      @"Library/Application Support/MFXSwitch/weights/sha256"];
    NSString *folder = [root stringByAppendingPathComponent:model];
    int directory = open(folder.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
    if (directory < 0) return nil;
    int fd = openat(directory, digest.c_str(), O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW);
    close(directory);
    return readAndClose(fd, size, digest);
#else
    (void)homeDirectory;
    (void)modelID;
    return nil;
#endif
}

} // namespace mfxswitch_weights
