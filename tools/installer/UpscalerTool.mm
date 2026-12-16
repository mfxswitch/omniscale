// SPDX-License-Identifier: MIT
// Unprivileged manager helper. Never loads plugin binaries. Keep enabled
// versions in a small atomic index and retain old resources for running games.
#include "../../src/provider/PluginCatalog.h"
#include "../../third_party/mfxswitch/src/common/mfxswitch_weights.h"
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

using namespace fsr4_plugins;
namespace {
int fail(const char *reason) {
    fprintf(stderr, "%s\n", reason);
    return 1;
}
int output(id value) {
    NSData *data = value ? [NSJSONSerialization dataWithJSONObject:value options:0 error:nil] : nil;
    if (!data) return fail("invalid");
    return fwrite(data.bytes, 1, data.length, stdout) == data.length ? 0 : 1;
}

NSString *canonical(const char *path) {
    char resolved[PATH_MAX];
    return realpath(path, resolved) ? @(resolved) : nil;
}

int list(NSString *provider) {
    NSArray *entries = catalog(provider);
    if (!entries) return fail("catalog");
    NSMutableArray *models = [NSMutableArray array];
    for (NSDictionary *row in entries) @autoreleasepool {
        auto item = inspect(row[@"path"], row);
        NSMutableDictionary *info = [item.info ?: @{@"id": row[@"id"], @"sha256": row[@"sha256"],
            @"modelID": row[@"modelID"], @"name": row[@"modelID"], @"issue": @"invalid"} mutableCopy];
        info[@"bundled"] = row[@"bundled"];
        info[@"overridesBundle"] = row[@"overridesBundle"];
        [models addObject:info];
    }
    return output(models);
}

// Reject links and special files before copying. Keep the installed bundle
// readable by other accounts without propagating writable source permissions.
bool tree(NSString *bundle, bool normalize = false) {
    __block bool failed = false;
    NSURL *root = [NSURL fileURLWithPath:bundle isDirectory:YES];
    auto entries = [NSFileManager.defaultManager enumeratorAtURL:root includingPropertiesForKeys:nil
        options:0 errorHandler:^BOOL(NSURL *, NSError *) { failed = true; return NO; }];
    if (!entries) return false;
    NSUInteger count = 0;
    for (NSURL *url in entries) {
        struct stat st;
        if (++count > 50000 || lstat(url.fileSystemRepresentation, &st) ||
            (!S_ISDIR(st.st_mode) && !S_ISREG(st.st_mode))) return false;
        if (normalize && chmod(url.fileSystemRepresentation,
                S_ISDIR(st.st_mode) || (st.st_mode & 0111) ? 0755 : 0644)) return false;
    }
    return !failed && (!normalize || !chmod(bundle.fileSystemRepresentation, 0755));
}

bool stage(NSString *source, NSString *folder, NSDictionary *row) {
    NSString *to = bundlePath(folder, row[@"sha256"]);
    if (inspect(to, row).info) return true; // re-enable a retained build
    NSString *stage = [folder stringByAppendingPathComponent:
        [NSString stringWithFormat:@".%@.mfxplugin", NSUUID.UUID.UUIDString]];
    auto fm = NSFileManager.defaultManager;
    if (![fm copyItemAtPath:source toPath:stage error:nil]) {
        [fm removeItemAtPath:stage error:nil];
        return false;
    }
    // Check the actual copy against the exact executable the user approved.
    bool ok = tree(stage, true) && inspect(stage, row).info &&
              renamex_np(stage.fileSystemRepresentation, to.fileSystemRepresentation, RENAME_EXCL) == 0;
    if (!ok) [fm removeItemAtPath:stage error:nil];
    return ok;
}

// Ask for a single literal SHA-256 member on stdout. Never extract archive
// paths. Bound decompression by the reviewed plugin's declared byte count.
NSData *member(NSString *source, NSString *name, NSString *digest, NSUInteger size) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/unzip"];
    task.arguments = @[@"-p", source, name];
    task.environment = @{};
    task.standardInput = task.standardError = NSFileHandle.fileHandleWithNullDevice;
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    if (![task launchAndReturnError:nil]) return nil;
    NSFileHandle *reader = pipe.fileHandleForReading;
    NSMutableData *data = [NSMutableData data];
    while (data.length <= size) {
        NSData *part = [reader readDataUpToLength:MIN(65536, size + 1 - data.length) error:nil];
        if (!part.length) break;
        [data appendData:part];
    }
    [reader closeFile];
    [task waitUntilExit];
    if (task.terminationStatus || data.length != size ||
        mfxswitch_weights::sha256_bytes(data.bytes, size) != digest.UTF8String) return nil;
    return data;
}

// Publish only complete files under an already validated manifest's model ID.
// No overwrites, including broken symlinks and destinations changed mid-import.
bool publish(int root, NSDictionary *file, NSData *bytes) {
    const char *model = [file[@"modelID"] UTF8String];
    if (mkdirat(root, model, 0775) && errno != EEXIST) return false;
    int dir = openat(root, model, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (dir < 0) return false;
    NSString *stage = [@"." stringByAppendingString:NSUUID.UUID.UUIDString];
    int fd = openat(dir, stage.UTF8String, O_WRONLY | O_EXCL | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
    bool ok = false;
    if (fd >= 0) {
        size_t offset = 0;
        while (offset < bytes.length) {
            ssize_t n = write(fd, static_cast<const char *>(bytes.bytes) + offset, bytes.length - offset);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) break;
            offset += n;
        }
        ok = offset == bytes.length && fchmod(fd, 0644) == 0;
        if (close(fd)) ok = false;
        if (ok) ok = !renameatx_np(dir, stage.UTF8String, dir, [file[@"filename"] UTF8String], RENAME_EXCL);
        if (!ok) unlinkat(dir, stage.UTF8String, 0);
    }
    close(dir);
    return ok;
}

int importWeights(NSString *provider, NSString *approved, NSString *source) {
    struct stat st;
    if (!source || stat(source.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode) ||
        st.st_size <= 0 || st.st_size > 600 * 1024 * 1024) return fail("weight");
    NSDictionary *info = nil;
    for (NSDictionary *row in catalog(provider)) {
        if (![row[@"sha256"] isEqual:approved]) continue;
        info = inspect(row[@"path"], row).info;
        break;
    }
    if (!info) return fail("changed");
    NSString *root = [weightRegistry() stringByAppendingPathComponent:@"weights/sha256"];
    int dir = open(root.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
    if (dir < 0) return fail("weightStore");
    bool archive = [@[@"zip", @"weightset"] containsObject:source.pathExtension.lowercaseString];
    bool found = false, conflict = false;
    for (NSDictionary *file in info[@"weights"]) @autoreleasepool {
        NSString *sha = file[@"sha256"];
        if (![info[@"missing"] containsObject:sha]) continue;
        NSUInteger size = [file[@"bytes"] unsignedIntegerValue];
        NSData *data = nil;
        if (archive) {
            data = member(source, file[@"filename"], sha, size) ?: member(source, sha, sha, size);
        } else {
            data = mfxswitch_weights::readAndClose(
                open(source.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK),
                size, sha.UTF8String);
        }
        if (!data) continue;
        found = true;
        if (!publish(dir, file, data)) conflict = true;
        if (!archive) break;
    }
    close(dir);
    if (conflict) return fail("weightStore");
    return found ? 0 : fail("weight");
}

int change(NSString *provider, bool install, const char *argument, NSString *approved) {
    NSString *folder = store(providerID(provider));
    if (!folder) return fail("provider");
    if (!bundlePath(folder, approved)) return fail("invalid");
    NSString *source = install ? canonical(argument) : nil;
    NSDictionary *info = nil;
    if (install) {
        if (!source || !tree(source)) return fail("invalid");
        info = inspect(source).info;
        if (![info[@"sha256"] isEqual:approved]) return fail("changed");
        for (NSDictionary *row in receipts([provider stringByAppendingPathComponent:@"Upscalers"])) {
            bool sameID = [row[@"id"] isEqual:info[@"id"]];
            bool sameModel = [row[@"modelID"] isEqual:info[@"modelID"]];
            if (sameID != sameModel) return fail(sameID ? "identity" : "duplicate");
        }
    }
    if (mkdir(folder.fileSystemRepresentation, 0775) && errno != EEXIST) return fail("permissions");
    // Serialize with other manager instances. All file descriptors close at helper exit.
    int dir = open(folder.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
    if (dir < 0) return fail("permissions");
    if (openat(dir, ".lock", O_CREAT | O_WRONLY | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0664) < 0)
        return fail("locked");
    NSMutableArray *rows = [receipts(folder) mutableCopy];
    if (!rows) return fail("catalog");
    NSString *identifier = install ? info[@"id"] : @(argument);
    NSDictionary *previous = nil;
    for (NSDictionary *row in rows) {
        if ([row[@"id"] isEqual:identifier]) previous = row;
        else if (install && [row[@"modelID"] isEqual:info[@"modelID"]]) return fail("duplicate");
    }
    if (previous) [rows removeObject:previous];
    if (install) {
        if (previous && ![previous[@"modelID"] isEqual:info[@"modelID"]]) return fail("identity");
        if (rows.count >= 128) return fail("limit");
        NSDictionary *row = @{@"id": identifier, @"modelID": info[@"modelID"], @"sha256": approved};
        if (!stage(source, folder, row)) return fail("copy");
        [rows addObject:row];
    } else if (![previous[@"sha256"] isEqual:approved]) return fail("changed");
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"version": @1, @"plugins": rows}
                                                    options:NSJSONWritingSortedKeys error:nil];
    if (!data || ![data writeToFile:[folder stringByAppendingPathComponent:@"active.json"]
                            options:NSDataWritingAtomic error:nil]) return fail("permissions");
    return 0;
}
}

int main(int argc, char **argv) {
    @autoreleasepool {
        umask(0002);
        if (argc == 3 && !strcmp(argv[1], "inspect")) {
            NSString *source = canonical(argv[2]);
            if (!source || !tree(source)) return fail("invalid");
            return output(inspect(source).info);
        }
        if (argc < 3) return fail("usage");
        NSString *provider = canonical(argv[2]);
        NSString *folder = provider ? store(providerID(provider)) : nil;
        if (!folder) return fail("provider");
        if (argc == 3 && !strcmp(argv[1], "list")) return list(provider);
        if (argc == 5 && !strcmp(argv[1], "weights"))
            return importWeights(provider, @(argv[3]), canonical(argv[4]));
        if (argc == 5 && (!strcmp(argv[1], "install") || !strcmp(argv[1], "remove")))
            return change(provider, !strcmp(argv[1], "install"), argv[3], @(argv[4]));
        return fail("usage");
    }
}
