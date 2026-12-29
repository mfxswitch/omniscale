// SPDX-License-Identifier: MIT
#pragma once
#include "../../third_party/mfxswitch/src/runtime/MFXSwitchFrameGenerator.h"
#include "ANRPluginPrivate.h"
#import <Foundation/Foundation.h>
#import <CommonCrypto/CommonDigest.h>
#include <algorithm>
#include <dlfcn.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

namespace fsr4_fg {
inline bool valid_key(const std::string &key) {
    return key.size() == 64 && key.find_first_not_of("0123456789abcdef") == std::string::npos;
}
inline std::string hex(const unsigned char (&hash)[CC_SHA256_DIGEST_LENGTH]) {
    std::string out;
    for (auto b : hash) {
        out += "0123456789abcdef"[b >> 4];
        out += "0123456789abcdef"[b & 15];
    }
    return out;
}

// SHA-256 over "<relative path>\0<SHA-256 of contents>\n" for every file, in
// byte order. Resources select shaders and models, so a hash of the executable
// alone would not identify a build. FrameGeneratorPlugin.swift must match.
inline std::string bundle_digest(NSString *bundle) {
    std::vector<std::string> files;
    size_t total = 0;
    for (NSString *path in [NSFileManager.defaultManager enumeratorAtPath:bundle]) {
        if ([path.lastPathComponent isEqual:@".DS_Store"]) continue;
        struct stat st = {};
        if (lstat([bundle stringByAppendingPathComponent:path].fileSystemRepresentation, &st)) return {};
        if (S_ISDIR(st.st_mode)) continue;
        total += size_t(st.st_size);
        if (!S_ISREG(st.st_mode) || files.size() == 4096 || total > 256u * 1024 * 1024) return {};
        files.push_back(path.UTF8String);
    }
    std::sort(files.begin(), files.end());
    CC_SHA256_CTX sum;
    CC_SHA256_Init(&sum);
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    for (const auto &file : files) {
        @autoreleasepool {
            NSData *data = [NSData dataWithContentsOfFile:[bundle stringByAppendingPathComponent:@(file.c_str())]
                                                 options:NSDataReadingMappedIfSafe error:nil];
            if (!data) return {};
            CC_SHA256(data.bytes, (CC_LONG)data.length, hash);
        }
        const auto line = file + '\0' + hex(hash) + '\n';
        CC_SHA256_Update(&sum, line.data(), (CC_LONG)line.size());
    }
    CC_SHA256_Final(hash, &sum);
    return hex(hash);
}

// The manager's pointer to the ANR build it assembled. Empty when not set up.
inline std::string anr_key(const std::string &link) {
    char target[65];
    const auto n = readlink(link.c_str(), target, sizeof(target));
    const std::string key(target, n > 0 ? size_t(n) : 0);
    return valid_key(key) ? key : std::string{};
}

inline bool prepares(const MFXSwitchFrameGenerator *api) {
    return api->structSize >= MFXSWITCH_FIELD_END(MFXSwitchFrameGenerator, prepare) && api->prepare;
}

struct Generator {
    const MFXSwitchFrameGenerator *api = nullptr;
    OmniScaleANRSelect select = nullptr; // only for the build OmniScale assembled
};

// Only a content-addressed bundle approved by this user's manager can be
// selected. No directory scanning, metadata-controlled paths or dependencies
// on the render thread. Retain loaded images for outstanding stream callbacks.
inline Generator load_generator(NSString *root, const std::string &key, bool anr = false) {
    if (!valid_key(key)) return {};
    NSString *bundle = [[root.stringByResolvingSymlinksInPath stringByAppendingPathComponent:@"FrameGenerators"]
        stringByAppendingPathComponent:@(key.c_str())];
    NSString *path = [bundle stringByAppendingPathComponent:@"Contents/MacOS/Generator"];
    if (![path.stringByResolvingSymlinksInPath isEqual:path] || bundle_digest(bundle) != key) return {};
    void *image = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL | RTLD_FIRST);
    if (!image) return {};
    auto entry = (MFXSwitchFrameGeneratorEntry)dlsym(image, "mfxswitch_get_frame_generator");
    auto api = entry ? entry(MFXSWITCH_FRAME_GENERATOR_ABI) : nullptr;
    if (!api || api->structSize < MFXSWITCH_FIELD_END(MFXSwitchFrameGenerator, releaseState) || api->abiVersion != MFXSWITCH_FRAME_GENERATOR_ABI ||
        !api->identifier || !*api->identifier || !api->encode || !api->releaseState) {
        dlclose(image);
        return {};
    }
    return {api, anr ? (OmniScaleANRSelect)dlsym(image, "omniscale_anr_select") : nullptr};
}
}
