// SPDX-License-Identifier: MIT
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include "RuntimeInternal.h"
#include <dlfcn.h>
#include <sys/stat.h>
#include "../common/mfxswitch_home.h"
#include <unistd.h>
#include <cerrno>
#include <memory>
#include <set>
#include <string>
#include <string_view>
#include <vector>

struct MFXSwitchProviderInfo {
    std::string directory, libraryPath, resolvedPath, identifier, name, version, team;
    struct stat file;
};

using Candidate = std::unique_ptr<MFXSwitchProviderInfo>;
struct MFXSwitchProviderList {
    std::vector<Candidate> entries;
};

namespace {
NSString *accountHome() {
    // App Sandbox redirects both NSHomeDirectory and CFFIXED_USER_HOME.
    SecTaskRef task = SecTaskCreateFromSelf(nullptr);
    if (task) {
        id sandbox = CFBridgingRelease(SecTaskCopyValueForEntitlement(
            task, CFSTR("com.apple.security.app-sandbox"), nullptr));
        CFRelease(task);
        if (![sandbox boolValue]) return NSHomeDirectory();
    }
    return mfxswitch::accountHomeDirectory();
}

NSString *registry() {
    NSString *home = accountHome();
    if (!home.isAbsolutePath) return nil;
    NSString *support = [home stringByAppendingPathComponent:@"Library/Application Support"];
#ifdef MFXSWITCH_TEST_REGISTRY
    return [support stringByAppendingPathComponent:@MFXSWITCH_TEST_REGISTRY];
#else
    return [support stringByAppendingPathComponent:@"MFXSwitch"];
#endif
}

std::string stringValue(id value) {
    if (![value isKindOfClass:NSString.class] || ![value UTF8String]) return {};
    std::string text([value UTF8String]);
    return text.size() == [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding] ? text : "";
}

std::string signingTeam(NSString *path) {
    SecStaticCodeRef code = nullptr;
    if (SecStaticCodeCreateWithPath((__bridge CFURLRef)[NSURL fileURLWithPath:path],
                                    kSecCSDefaultFlags, &code) != errSecSuccess) return {};
    CFDictionaryRef info = nullptr;
    SecRequirementRef apple = nullptr;
    if (SecRequirementCreateWithString(CFSTR("anchor apple generic"), kSecCSDefaultFlags, &apple) == errSecSuccess) {
        if (SecStaticCodeCheckValidity(code, kSecCSCheckAllArchitectures, apple) == errSecSuccess)
            SecCodeCopySigningInformation(code, kSecCSSigningInformation, &info);
        CFRelease(apple);
    }
    CFRelease(code);
    NSDictionary *values = CFBridgingRelease(info);
    return stringValue(values[(__bridge NSString *)kSecCodeInfoTeamIdentifier]);
}

Candidate inspect(NSString *directory, NSString *expectedID = nil, bool includeTeam = true) {
    if (!directory.isAbsolutePath) return {};
    directory = directory.stringByResolvingSymlinksInPath;
    NSString *manifest = [directory stringByAppendingPathComponent:@"manifest.json"];
    struct stat metadata;
    if (stat(manifest.fileSystemRepresentation, &metadata) || !S_ISREG(metadata.st_mode)) return {};
    NSData *data = [NSData dataWithContentsOfFile:manifest];
    if (!data) return {};
    NSDictionary *m = [NSJSONSerialization JSONObjectWithData:data options:0 error:nullptr];
    if (![m isKindOfClass:NSDictionary.class]) return {};
    if (![m[@"schemaVersion"] isEqual:@2] ||
        ![m[@"overrides"] isKindOfClass:NSArray.class] ||
        (![m[@"overrides"] containsObject:@"temporal-upscaling"] &&
         ![m[@"overrides"] containsObject:@"denoised-upscaling"] &&
         ![m[@"overrides"] containsObject:@"frame-generation"])) return {};
    NSString *identifier = m[@"id"];
    if (![identifier isKindOfClass:NSString.class] || identifier.length > 255 ||
        ![[NSPredicate predicateWithFormat:@"SELF MATCHES %@", @"[A-Za-z0-9_-]+([.][A-Za-z0-9_-]+)+"]
          evaluateWithObject:identifier] || (expectedID && ![identifier isEqual:expectedID])) return {};
    // Keep the manifest-relative path for reinspection even when the binary lives in Frameworks.
    NSString *library = [directory stringByAppendingPathComponent:@"lib/libMFXSwitchProvider.dylib"];
    NSString *path = library.stringByResolvingSymlinksInPath;
    auto result = std::make_unique<MFXSwitchProviderInfo>();
    result->identifier = stringValue(identifier);
    result->name = stringValue(m[@"name"]);
    result->version = stringValue(m[@"version"]);
    result->directory = directory.fileSystemRepresentation;
    result->libraryPath = library.fileSystemRepresentation;
    result->resolvedPath = path.fileSystemRepresentation;
    if (result->name.empty() || stat(result->resolvedPath.c_str(), &result->file) ||
        !S_ISREG(result->file.st_mode) || access(result->resolvedPath.c_str(), R_OK)) return {};
    if (includeTeam) result->team = signingTeam(path);
    return result;
}

bool unchanged(const MFXSwitchProviderInfo &a, const MFXSwitchProviderInfo &b) {
    return a.identifier == b.identifier && a.name == b.name && a.version == b.version &&
           a.resolvedPath == b.resolvedPath && a.team == b.team &&
           a.file.st_dev == b.file.st_dev && a.file.st_ino == b.file.st_ino &&
           a.file.st_size == b.file.st_size &&
           a.file.st_ctimespec.tv_sec == b.file.st_ctimespec.tv_sec &&
           a.file.st_ctimespec.tv_nsec == b.file.st_ctimespec.tv_nsec;
}
}

MFXSwitchProviderInfo *mfxruntime::defaultProvider() {
    @autoreleasepool {
        return inspect([registry() stringByAppendingPathComponent:@"default"]).release();
    }
}

// Modeless launcher. The provider owns initialization and hook installation.
void mfxruntime::loadDefaultProvider() {
    auto info = inspect([registry() stringByAppendingPathComponent:@"default"], nil, false);
    if (info) dlopen(info->resolvedPath.c_str(), RTLD_FIRST | RTLD_LOCAL | RTLD_NOW);
}

MFXSwitchProviderList *MFXSwitchListProviders() {
    @autoreleasepool {
        auto list = std::make_unique<MFXSwitchProviderList>();
        std::set<std::string> ids, paths;
        auto add = [&](Candidate info) {
            if (!info || ids.count(info->identifier) || paths.count(info->resolvedPath)) return;
            ids.insert(info->identifier);
            paths.insert(info->resolvedPath);
            list->entries.push_back(std::move(info));
        };
        NSString *root = registry();
        if (!root) return list.release();
        add(inspect([root stringByAppendingPathComponent:@"default"]));
        NSString *dir = [root stringByAppendingPathComponent:@"providers"];
        NSArray *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nullptr];
        for (NSString *name in [names sortedArrayUsingSelector:@selector(compare:)])
            add(inspect([dir stringByAppendingPathComponent:name], name));
        return list.release();
    }
}

uint32_t MFXSwitchGetProviderCount(const MFXSwitchProviderList *list) {
    return list ? uint32_t(list->entries.size()) : 0;
}

const MFXSwitchProviderInfo *MFXSwitchGetProvider(const MFXSwitchProviderList *list, uint32_t index) {
    return index < MFXSwitchGetProviderCount(list) ? list->entries[index].get() : nullptr;
}

void MFXSwitchReleaseProviderList(MFXSwitchProviderList *list) { delete list; }
void MFXSwitchReleaseProviderInfo(MFXSwitchProviderInfo *info) { delete info; }

MFXSwitchProviderInfo *MFXSwitchInspectProvider(const char *path) {
    if (!path) return nullptr;
    @autoreleasepool {
        NSString *dir = [NSString stringWithUTF8String:path];
        if ([dir.lastPathComponent isEqual:@"libMFXSwitchProvider.dylib"]) {
            auto info = inspect(dir.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent);
            if (!info || info->resolvedPath != dir.stringByResolvingSymlinksInPath.fileSystemRepresentation) return nullptr;
            return info.release();
        }
        return inspect(dir).release();
    }
}

const char *MFXSwitchProviderID(const MFXSwitchProviderInfo *p) { return p ? p->identifier.c_str() : nullptr; }
const char *MFXSwitchProviderName(const MFXSwitchProviderInfo *p) { return p ? p->name.c_str() : nullptr; }
const char *MFXSwitchProviderVersion(const MFXSwitchProviderInfo *p) {
    return p && !p->version.empty() ? p->version.c_str() : nullptr;
}
const char *MFXSwitchProviderPath(const MFXSwitchProviderInfo *p) { return p ? p->libraryPath.c_str() : nullptr; }
const char *MFXSwitchProviderTeamID(const MFXSwitchProviderInfo *p) {
    return p && !p->team.empty() ? p->team.c_str() : nullptr;
}

static Candidate loadedProvider;

const MFXSwitchProviderInfo *MFXSwitchGetLoadedProvider() { return loadedProvider.get(); }

std::unique_ptr<mfxruntime::Provider> mfxruntime::openProvider(const MFXSwitchProviderInfo *info, ProviderReader read,
                                                               bool delegateHooks, const char *choice) {
    Candidate fresh(MFXSwitchInspectProvider(info->directory.c_str()));
    if (!fresh || !unchanged(*info, *fresh)) return nullptr;
    void *handle = dlopen(info->resolvedPath.c_str(), RTLD_FIRST | RTLD_LOCAL | RTLD_NOW);
    if (!handle) return nullptr;
    auto entry = reinterpret_cast<MFXSwitchProviderEntry>(dlsym(handle, "mfxswitch_get_provider"));
    auto start = delegateHooks ? reinterpret_cast<StartProvider>(dlsym(handle, "mfxswitch_start_provider_v1")) : nullptr;
    auto api = entry && (!delegateHooks || start) ? entry(MFXSWITCH_PROVIDER_ABI, info->directory.c_str()) : nullptr;
    auto provider = read(api);
    if (provider && start) provider->selectModel = start(api, choice);
    if (!provider || (delegateHooks && !provider->selectModel)) {
        dlclose(handle);
        return nullptr;
    }
    // Intentionally retain the successful dlopen reference for process lifetime.
    loadedProvider = std::move(fresh);
    return provider;
}
