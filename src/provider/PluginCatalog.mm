// SPDX-License-Identifier: MIT
#include "PluginCatalog.h"
#include "../../third_party/mfxswitch/src/runtime/MFXSwitchPlugin.h"
#include "../../third_party/mfxswitch/src/common/mfxswitch_weights.h"
#import <Metal/Metal.h>
#import <Security/Security.h>

namespace fsr4_plugins {
namespace {
bool matches(id value, NSString *pattern) {
    return [value isKindOfClass:NSString.class] && [value length] <= 255 &&
        [[NSPredicate predicateWithFormat:@"SELF MATCHES %@", pattern] evaluateWithObject:value];
}
bool bundleID(id value) { return matches(value, @"[A-Za-z0-9_-]+([.][A-Za-z0-9_-]+)+"); }
bool label(id value) {
    return [value isKindOfClass:NSString.class] && [value length] <= 255 &&
        [value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound &&
        [[value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] length];
}

// Source hints are optional. Keep malformed metadata out of the manager's
// inventory without rejecting an otherwise usable plugin.
NSDictionary *dllSources(id sources, NSArray *requirements) {
    if (![sources isKindOfClass:NSDictionary.class]) return nil;
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (NSString *model in [NSSet setWithArray:[requirements valueForKey:@"modelID"]]) {
        NSDictionary *source = sources[model];
        if (![source isKindOfClass:NSDictionary.class] || ![source[@"builds"] isKindOfClass:NSArray.class]) continue;
        NSMutableArray *builds = [NSMutableArray array];
        for (NSDictionary *build in source[@"builds"]) {
            if (![build isKindOfClass:NSDictionary.class]) continue;
            NSString *name = build[@"filename"];
            if (!label(name) || ![name.lowercaseString hasSuffix:@".dll"] || name.length <= 4 ||
                [name containsString:@"/"] || [name containsString:@"\\"]) continue;
            NSMutableDictionary *entry = [@{@"filename": name} mutableCopy];
            if (label(build[@"version"])) entry[@"version"] = build[@"version"];
            if (matches(build[@"sha256"], @"[a-f0-9]{64}")) entry[@"sha256"] = build[@"sha256"];
            [builds addObject:entry];
        }
        if (!builds.count) continue;
        NSMutableDictionary *hint = [@{@"builds": builds} mutableCopy];
        for (NSString *key in @[@"source", @"path"])
            if (label(source[key])) hint[key] = source[key];
        if ([source[@"url"] isKindOfClass:NSString.class]) hint[@"url"] = source[@"url"];
        result[model] = hint;
    }
    return result.count ? result : nil;
}
bool integer(id value, NSUInteger max) {
    if (![value isKindOfClass:NSNumber.class] ||
        CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID() ||
        CFNumberIsFloatType((__bridge CFNumberRef)value)) return false;
    return [value longLongValue] > 0 && [value unsignedLongLongValue] <= max;
}

// Refuse links in the path to executable code and metadata. Shared weights
// have a separate policy and may be links into an app's signed resources.
NSData *readFile(NSString *path, size_t limit) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK);
    if (fd < 0) return nil;
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size <= 0 || uint64_t(st.st_size) > limit) {
        close(fd);
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithLength:st.st_size];
    size_t at = 0;
    while (at < data.length) {
        ssize_t n = read(fd, (char *)data.mutableBytes + at, data.length - at);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        at += n;
    }
    close(fd);
    return at == data.length ? data : nil;
}
NSDictionary *json(NSString *path) {
    NSData *bytes = readFile(path, 256 * 1024);
    id value = bytes ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil] : nil;
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

bool signedBundle(NSString *path, NSString *binary, NSMutableDictionary *info) {
    SecStaticCodeRef code = nullptr;
    NSURL *url = [NSURL fileURLWithPath:path isDirectory:YES];
    if (SecStaticCodeCreateWithPath((__bridge CFURLRef)url, kSecCSDefaultFlags, &code)) return false;
    CFDictionaryRef details = nullptr;
    // Discovery can run in a dyld initializer. A validation worker that calls
    // dlopen would block on the loader lock held by the waiting initializer.
    const auto flags = kSecCSCheckAllArchitectures | kSecCSStrictValidate |
                       kSecCSNoNetworkAccess | kSecCSSingleThreaded;
    bool valid = !SecStaticCodeCheckValidity(code, flags, nullptr) &&
                 !SecCodeCopySigningInformation(code, kSecCSSigningInformation, &details);
    NSDictionary *signing = CFBridgingRelease(details);
    NSURL *executable = signing[(__bridge NSString *)kSecCodeInfoMainExecutable];
    if (!valid || ![executable.path isEqual:binary]) {
        CFRelease(code);
        return false;
    }
    // A team identifier is descriptive. This check does not assert notarization.
    NSString *team = signing[(__bridge NSString *)kSecCodeInfoTeamIdentifier];
    if (team.length) info[@"team"] = team;
    info[@"adHoc"] = @(([signing[(__bridge NSString *)kSecCodeInfoFlags] unsignedIntValue] &
                          kSecCodeSignatureAdhoc) != 0);
    // Publisher identity is informational. Require Apple's Developer ID CA and
    // Developer ID Application leaf for the verified label.
    SecRequirementRef requirement = nullptr;
    bool verified = false;
    if (![info[@"adHoc"] boolValue] && !SecRequirementCreateWithString(
            CFSTR("anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists "
                  "and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"),
            kSecCSDefaultFlags, &requirement)) {
        verified = SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess;
        CFRelease(requirement);
    }
    info[@"verifiedPublisher"] = @(verified);
    CFRelease(code);
    return true;
}
}

bool validModelID(id value) {
    return matches(value, @"[A-Za-z0-9_-]+([.][A-Za-z0-9_-]+)*") && ![value isEqual:@"system"];
}

NSString *weightRegistry() {
#ifdef FSR4_PLUGIN_TEST_REGISTRY
    return @FSR4_PLUGIN_TEST_REGISTRY;
#else
    return mfxswitch::registryDirectory();
#endif
}

NSString *providerID(NSString *directory) {
    NSString *value = json([directory stringByAppendingPathComponent:@"manifest.json"])[@"id"];
    return bundleID(value) ? value : nil;
}
NSString *store(NSString *identifier) {
    if (!bundleID(identifier)) return nil;
#ifdef FSR4_PLUGIN_TEST_ROOT
    NSString *base = @FSR4_PLUGIN_TEST_ROOT;
#else
    NSString *base = @"/Library/Application Support/FSR4Mac/Plugins";
#endif
    return [base stringByAppendingPathComponent:identifier];
}
NSString *bundlePath(NSString *folder, NSString *digest) {
    if (!matches(digest, @"[a-f0-9]{64}")) return nil;
    return [folder stringByAppendingPathComponent:[digest stringByAppendingString:@".mfxplugin"]];
}

NSArray<NSDictionary *> *receipts(NSString *folder, NSUUID **bootSession, NSDictionary **defaults) {
    if (defaults) *defaults = @{};
    if (bootSession) *bootSession = nil;
    if (!folder) return nil;
    NSString *path = [folder stringByAppendingPathComponent:@"active.json"];
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) && errno == ENOENT) return @[];
    NSDictionary *root = json(path);
    NSArray *entries = root[@"plugins"];
    if (!integer(root[@"version"], 1) || ![entries isKindOfClass:NSArray.class] || entries.count > 128) return nil;
    NSMutableSet *ids = [NSMutableSet set], *models = [NSMutableSet set];
    for (NSDictionary *row in entries) {
        if (![row isKindOfClass:NSDictionary.class] || !bundleID(row[@"id"]) ||
            !validModelID(row[@"modelID"]) || !bundlePath(folder, row[@"sha256"]) ||
            [ids containsObject:row[@"id"]] || [models containsObject:row[@"modelID"]]) return nil;
        [ids addObject:row[@"id"]];
        [models addObject:row[@"modelID"]];
    }
    if (defaults && root[@"defaults"]) {
        NSDictionary *seen = root[@"defaults"];
        if (![seen isKindOfClass:NSDictionary.class] || seen.count > 128) return nil;
        for (NSString *key in seen)
            if (!bundleID(key) || !bundlePath(folder, seen[key])) return nil;
        *defaults = seen;
    }
    if (bootSession && [root[@"bootSession"] isKindOfClass:NSString.class])
        *bootSession = [[NSUUID alloc] initWithUUIDString:root[@"bootSession"]];
    return entries;
}

// Runtime paths come exclusively from the versioned store. The app's
// installation media may disappear while the game is still using a plugin.
NSArray<NSDictionary *> *catalog(NSString *provider) {
    NSString *folder = store(providerID(provider));
    NSArray *rows = receipts(folder);
    if (!rows) return nil;
    NSMutableArray *result = [NSMutableArray array];
    for (NSDictionary *row in rows) {
        NSMutableDictionary *entry = [row mutableCopy];
        entry[@"path"] = bundlePath(folder, row[@"sha256"]);
        [result addObject:entry];
    }
    return result;
}

Candidate inspect(NSString *path, NSDictionary *receipt) {
    if (!path.isAbsolutePath || ![path.pathExtension isEqual:@"mfxplugin"]) return {};
    NSString *contents = [path stringByAppendingPathComponent:@"Contents"];
    NSData *bytes = readFile([contents stringByAppendingPathComponent:@"Info.plist"], 65536);
    NSDictionary *plist = bytes ? [NSPropertyListSerialization propertyListWithData:bytes
                                  options:NSPropertyListImmutable format:nil error:nil] : nil;
    if (![plist isKindOfClass:NSDictionary.class] || ![plist[@"CFBundlePackageType"] isEqual:@"BNDL"] ||
        !bundleID(plist[@"CFBundleIdentifier"]) || !label(plist[@"CFBundleVersion"]) ||
        !matches(plist[@"CFBundleExecutable"], @"[A-Za-z0-9_-]+([.][A-Za-z0-9_-]+)*")) return {};
    NSString *resources = [contents stringByAppendingPathComponent:@"Resources"];
    NSDictionary *manifest = json([resources stringByAppendingPathComponent:@"manifest.json"]);
    NSDictionary *model = manifest[@"model"];
    // Plugin manifest schemas 1 and 2 share the same fields and binary ABI.
    if (!integer(manifest[@"schemaVersion"], 2) || !integer(manifest[@"abi"], MFXSWITCH_UPSCALER_ABI) ||
        ![manifest[@"type"] isEqual:@"upscaler"] || ![model isKindOfClass:NSDictionary.class] ||
        !validModelID(model[@"id"]) || !label(model[@"name"]) ||
        (model[@"derivedFrom"] && (!validModelID(model[@"derivedFrom"]) ||
          [model[@"derivedFrom"] isEqual:model[@"id"]]))) return {};

    NSString *binary = [[contents stringByAppendingPathComponent:@"MacOS"]
        stringByAppendingPathComponent:plist[@"CFBundleExecutable"]];
    NSData *image = readFile(binary, 256 * 1024 * 1024);
    if (!image) return {};
    NSString *digest = @(mfxswitch_weights::sha256_bytes(image.bytes, image.length).c_str());
    NSString *identifier = plist[@"CFBundleIdentifier"];
    if (receipt && (![receipt[@"id"] isEqual:identifier] || ![receipt[@"modelID"] isEqual:model[@"id"]] ||
                    ![receipt[@"sha256"] isEqual:digest])) return {};
    NSMutableDictionary *info = [@{@"id": identifier, @"version": plist[@"CFBundleVersion"],
        @"modelID": model[@"id"], @"name": model[@"name"], @"sha256": digest} mutableCopy];
    if (model[@"derivedFrom"]) info[@"derivedFrom"] = model[@"derivedFrom"];
    if (!signedBundle(path, binary, info)) return {};
    // Optional Sparkle metadata is covered by the bundle signature. Only
    // the manager uses it, and malformed settings leave manual installs usable.
    if ([plist[@"SUVerifyUpdateBeforeExtraction"] isEqual:@YES] &&
        [plist[@"SUAllowsKeyRotationBeforeExtraction"] isEqual:@NO] &&
        [plist[@"SUAllowsPackageUpdates"] isEqual:@NO] &&
        [plist[@"SUFeedURL"] isKindOfClass:NSString.class] &&
        [plist[@"SUPublicEDKey"] isKindOfClass:NSString.class]) {
        info[@"feedURL"] = plist[@"SUFeedURL"];
        info[@"publicKey"] = plist[@"SUPublicEDKey"];
    }

    NSNumber *experimental = manifest[@"experimental"];
    if (experimental && (![experimental isKindOfClass:NSNumber.class] ||
        CFGetTypeID((__bridge CFTypeRef)experimental) != CFBooleanGetTypeID())) return {};
    info[@"experimental"] = experimental ?: @NO;

    NSString *os = manifest[@"minimumOSVersion"];
    if (os) {
        if (!matches(os, @"[0-9]{1,3}([.][0-9]{1,3}){0,2}")) return {};
        NSArray *parts = [os componentsSeparatedByString:@"."];
        NSOperatingSystemVersion version = {[parts[0] integerValue],
            parts.count > 1 ? [parts[1] integerValue] : 0, parts.count > 2 ? [parts[2] integerValue] : 0};
        if (![NSProcessInfo.processInfo isOperatingSystemAtLeastVersion:version]) info[@"issue"] = @"os";
        info[@"minimumOSVersion"] = os;
    }
    NSNumber *family = manifest[@"minimumAppleGPUFamily"];
    if (family) {
        if (!integer(family, 99)) return {};
        info[@"minimumAppleGPUFamily"] = family;
        if (!info[@"issue"] && ![MTLCreateSystemDefaultDevice()
            supportsFamily:(MTLGPUFamily)(MTLGPUFamilyApple1 + family.integerValue - 1)]) info[@"issue"] = @"gpu";
    }

    NSArray *files = manifest[@"weights"] ?: @[];
    if (![files isKindOfClass:NSArray.class] || files.count > 128) return {};
    NSString *registry = weightRegistry();
    NSMutableDictionary *weights = [NSMutableDictionary dictionary];
    NSMutableArray *missing = [NSMutableArray array];
    NSMutableArray *requirements = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    size_t remaining = 512 * 1024 * 1024;
    for (NSDictionary *file in files) {
        if (![file isKindOfClass:NSDictionary.class] || !validModelID(file[@"modelID"]) ||
            !matches(file[@"sha256"], @"[a-f0-9]{64}") || !integer(file[@"bytes"], remaining) ||
            (file[@"fingerprint"] && !matches(file[@"fingerprint"], @"[a-f0-9]{16}")) ||
            (file[@"name"] && !label(file[@"name"])) || [seen containsObject:file[@"sha256"]]) return {};
        [seen addObject:file[@"sha256"]];
        size_t size = [file[@"bytes"] unsignedIntegerValue];
        remaining -= size;
        NSString *sha = file[@"sha256"];
        NSMutableDictionary *requirement = [file mutableCopy];
        std::string marker = [file[@"fingerprint"] UTF8String] ?: "";
        requirement[@"filename"] = @(mfxswitch_weights::weightName(sha.UTF8String, marker).c_str());
        [requirements addObject:requirement];
        NSData *data = mfxswitch_weights::resolve(nil, [file[@"modelID"] UTF8String], size, sha.UTF8String, registry, marker);
        if (data) weights[sha] = data;
        else [missing addObject:sha];
    }
    info[@"weights"] = requirements;
    info[@"dllSources"] = dllSources(manifest[@"dllSources"], requirements);
    info[@"missing"] = missing;
    if (!info[@"issue"] && missing.count) info[@"issue"] = @"weights";
    return {binary, resources, weights, info};
}
}
