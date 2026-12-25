// SPDX-License-Identifier: MIT
// Unprivileged manager helper. Never loads plugin binaries. Keep enabled
// versions in a small atomic index and retain old resources for running games.
#include "../../src/provider/PluginCatalog.h"
#include "../../third_party/mfxswitch/src/common/mfxswitch_weights.h"
#include "WeightDLL.h"
#include <copyfile.h>
#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/xattr.h>
#include <unistd.h>
#include "PluginArchive.h"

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

NSArray *plugins(NSString *provider) {
    NSArray *entries = catalog(provider);
    if (!entries) return nil;
    NSMutableArray *models = [NSMutableArray array];
    for (NSDictionary *row in entries) @autoreleasepool {
        auto item = inspect(row[@"path"], row);
        NSMutableDictionary *info = [item.info ?: @{@"id": row[@"id"], @"sha256": row[@"sha256"],
            @"modelID": row[@"modelID"], @"name": row[@"modelID"], @"issue": @"invalid"} mutableCopy];
        info[@"path"] = row[@"path"];
        [models addObject:info];
    }
    return models;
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

// Only the reviewed filesystem import approves running this exact executable.
// Leave the source, other bundled files and unrelated metadata alone.
bool approveInstalledFile(NSString *path) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK);
    if (fd < 0) return false;
    struct stat st;
    bool ok = !fstat(fd, &st) && (S_ISDIR(st.st_mode) || (S_ISREG(st.st_mode) && st.st_nlink == 1)) &&
              (fgetxattr(fd, "com.apple.quarantine", nullptr, 0, 0, 0) < 0
                  ? errno == ENOATTR : !fremovexattr(fd, "com.apple.quarantine", 0));
    close(fd);
    return ok;
}

bool stage(NSString *source, NSString *folder, NSDictionary *row, bool reviewedFile = false) {
    NSString *to = bundlePath(folder, row[@"sha256"]);
    auto verified = [&](NSString *path) {
        auto candidate = inspect(path, row);
        return candidate.info && (!reviewedFile ||
            (approveInstalledFile(candidate.binary) && approveInstalledFile(path)));
    };
    if (verified(to)) return true; // re-enable a retained build
    NSString *stage = [folder stringByAppendingPathComponent:
        [NSString stringWithFormat:@".%@.mfxplugin", NSUUID.UUID.UUIDString]];
    auto fm = NSFileManager.defaultManager;
    // Clone regular files on APFS. copyfile falls back to ordinary copies
    // across volumes. Only publish the private tree after verification.
    if (copyfile(source.fileSystemRepresentation, stage.fileSystemRepresentation, nullptr,
                 COPYFILE_RECURSIVE | COPYFILE_CLONE) != 0) {
        [fm removeItemAtPath:stage error:nil];
        return false;
    }
    // Check the actual copy against the exact executable the user approved.
    bool ok = tree(stage, true) && verified(stage) &&
              renamex_np(stage.fileSystemRepresentation, to.fileSystemRepresentation, RENAME_EXCL) == 0;
    if (!ok) [fm removeItemAtPath:stage error:nil];
    return ok;
}

// Only read stdout. Never extract archive paths or follow archive links.
NSData *unzip(NSArray *arguments, NSUInteger limit, NSUInteger *budget = nullptr) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/unzip"];
    task.arguments = arguments;
    task.environment = @{};
    task.standardInput = task.standardError = NSFileHandle.fileHandleWithNullDevice;
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    if (![task launchAndReturnError:nil]) return nil;
    NSFileHandle *reader = pipe.fileHandleForReading;
    NSMutableData *data = [NSMutableData data];
    while (data.length <= limit) {
        NSData *part = [reader readDataUpToLength:MIN(65536, limit + 1 - data.length) error:nil];
        if (!part.length) break;
        [data appendData:part];
    }
    [reader closeFile];
    [task waitUntilExit];
    if (budget) *budget -= MIN(*budget, data.length);
    return task.terminationStatus || data.length > limit ? nil : data;
}

// Publish verified bytes under a validated model ID and generated filename.
// Stage in the sticky parent so another account cannot swap in a different file.
// The final rename repairs bad entries without writing through a symlink.
bool publish(int root, NSDictionary *file, NSData *bytes) {
    const char *model = [file[@"modelID"] UTF8String];
    const bool created = mkdirat(root, model, 0777) == 0;
    if (!created && errno != EEXIST) return false;
    int dir = openat(root, model, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (dir < 0) return false;
    // The process umask can strip write permissions from newly created folders.
    if (created && fchmod(dir, 0777)) { close(dir); return false; }
    NSString *stage = [@"." stringByAppendingString:NSUUID.UUID.UUIDString];
    int fd = openat(root, stage.UTF8String, O_WRONLY | O_EXCL | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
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
        if (ok) ok = !renameat(root, stage.UTF8String, dir, [file[@"filename"] UTF8String]);
        if (!ok) unlinkat(root, stage.UTF8String, 0);
    }
    close(dir);
    return ok;
}

NSData *stored(NSDictionary *file) {
    return mfxswitch_weights::resolve(nil, [file[@"modelID"] UTF8String],
        [file[@"bytes"] unsignedIntegerValue], [file[@"sha256"] UTF8String], weightRegistry(),
        [file[@"fingerprint"] UTF8String] ?: "");
}

// Only validated, installed manifests can request shared weights.
NSArray *inventory(NSArray *models) {
    NSMutableDictionary *items = [NSMutableDictionary dictionary];
    for (NSDictionary *plugin in models) {
        for (NSDictionary *file in plugin[@"weights"]) {
            NSString *key = [file[@"modelID"] stringByAppendingPathComponent:file[@"sha256"]];
            NSMutableDictionary *prior = items[key];
            if (!prior) {
                items[key] = [file mutableCopy];
                continue;
            }
            if (![prior[@"bytes"] isEqual:file[@"bytes"]]) return nil;
            if (file[@"fingerprint"]) {
                if (prior[@"fingerprint"] && ![prior[@"fingerprint"] isEqual:file[@"fingerprint"]]) return nil;
                prior[@"fingerprint"] = file[@"fingerprint"];
                prior[@"filename"] = file[@"filename"];
            }
            if (!prior[@"name"] && file[@"name"]) prior[@"name"] = file[@"name"];
        }
    }
    NSMutableArray *result = [NSMutableArray array];
    for (NSString *key in [items.allKeys sortedArrayUsingSelector:@selector(compare:)]) @autoreleasepool {
        NSMutableDictionary *file = items[key];
        file[@"available"] = @(stored(file) != nil);
        [result addObject:file];
    }
    return result;
}

constexpr NSUInteger maxSetBytes = 2ULL * 1024 * 1024 * 1024;
constexpr NSUInteger maxSetFiles = 4096;
constexpr NSUInteger maxWeightBytes = 512UL * 1024 * 1024;

NSPredicate *weightFilename() {
    return [NSPredicate predicateWithFormat:@"SELF MATCHES %@",
        @"([a-z]+-[a-z]+-[a-z]+-([0-9a-f]{16}-)?)?[0-9a-f]{64}"];
}

// Walk only real model directories. Final weight links are supported, but
// their targets must be regular files whose bytes match the link name.
template <typename Visit>
bool visitDirectory(int fd, Visit visit) {
    if (fd < 0) return false;
    DIR *dir = fdopendir(fd);
    if (!dir) { close(fd); return false; }
    bool ok = true;
    while (ok) @autoreleasepool {
        errno = 0;
        dirent *entry = readdir(dir);
        if (!entry) { ok = errno == 0; break; }
        NSString *name = [NSString stringWithUTF8String:entry->d_name];
        if (name && ![name hasPrefix:@"."]) ok = visit(dirfd(dir), name);
    }
    closedir(dir);
    return ok;
}

template <typename Stage>
bool exportStore(Stage stage) {
    NSString *root = [weightRegistry() stringByAppendingPathComponent:@"weights/sha256"];
    NSPredicate *validName = weightFilename();
    int fd = open(root.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
    return visitDirectory(fd, [&](int parent, NSString *model) {
        if (!validModelID(model)) return true;
        int dir = openat(parent, model.UTF8String, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        if (dir < 0) return errno == ENOTDIR || errno == ELOOP || errno == ENOENT;
        return visitDirectory(dir, [&](int folder, NSString *name) {
            if (![validName evaluateWithObject:name]) return true;
            NSString *sha = [name substringFromIndex:name.length - 64];
            int file = openat(folder, name.UTF8String, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC);
            if (file < 0) return errno == ENOENT || errno == ELOOP;
            struct stat st;
            if (fstat(file, &st) || !S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > (off_t)maxWeightBytes) {
                close(file);
                return true;
            }
            NSData *bytes = mfxswitch_weights::readAndClose(file, st.st_size, sha.UTF8String);
            if (!bytes) return true;
            NSString *current = @(mfxswitch_weights::weightName(sha.UTF8String, weight_dll::marker(bytes).UTF8String).c_str());
            if (![name isEqual:current] && ![name isEqual:sha] &&
                ![name isEqual:@(mfxswitch_weights::legacyWeightName(sha.UTF8String).c_str())]) return true;
            return stage(model, current, bytes);
        });
    });
}

int exportWeights(NSArray *files, NSString *folder) {
    if (!folder) return fail("export");
    NSTask *zip = [NSTask new];
    zip.executableURL = [NSURL fileURLWithPath:@"/usr/bin/zip"];
    zip.environment = @{};
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *stage = [folder stringByAppendingPathComponent:@"weights"];
    if (![fm createDirectoryAtPath:stage withIntermediateDirectories:NO attributes:nil error:nil])
        return fail("export");
    zip.currentDirectoryURL = [NSURL fileURLWithPath:stage];
    NSMutableSet *included = [NSMutableSet set];
    NSMutableSet *directories = [NSMutableSet set];
    NSUInteger remaining = maxSetBytes;
    auto add = [&](NSString *model, NSString *name, NSData *bytes) {
        NSString *dir = [stage stringByAppendingPathComponent:model];
        NSString *path = [dir stringByAppendingPathComponent:name];
        if ([included containsObject:path]) return true;
        if (included.count >= maxSetFiles || bytes.length > remaining) return false;
        if (![directories containsObject:model]) {
            if (![fm createDirectoryAtPath:dir withIntermediateDirectories:NO attributes:nil error:nil]) return false;
            [directories addObject:model];
        }
        if (![bytes writeToFile:path options:NSDataWritingWithoutOverwriting error:nil]) return false;
        [included addObject:path];
        remaining -= bytes.length;
        return true;
    };
    if (!files) {
        if (!exportStore(add)) return fail("export");
    } else {
        for (NSDictionary *file in files) @autoreleasepool {
            if (![file[@"available"] boolValue]) continue;
            NSData *bytes = stored(file);
            if (!bytes) return fail("export");
            NSString *name = @(mfxswitch_weights::weightName([file[@"sha256"] UTF8String],
                weight_dll::marker(bytes).UTF8String).c_str());
            if (!add(file[@"modelID"], name, bytes)) return fail("export");
        }
    }
    if (!included.count) return fail("empty");
    if ([fm fileExistsAtPath:[folder stringByAppendingPathComponent:@"set.zip"]]) return fail("export");
    zip.arguments = @[@"-q", @"-0", @"-X", @"-D", @"-r", @"../set.zip", @"."];
    zip.standardOutput = zip.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![zip launchAndReturnError:nil]) return fail("export");
    [zip waitUntilExit];
    return zip.terminationStatus ? fail("export") : 0;
}

// Flat archives have no destination information and require matching manifests.
// A model directory makes a backup self-contained, even on a fresh installation.
int restoreWeights(int dir, NSString *source, NSArray *files, bool scoped) {
    NSData *listing = unzip(@[@"-Z", @"-1", source], 4 * 1024 * 1024);
    NSString *names = listing ? [[NSString alloc] initWithData:listing encoding:NSISOLatin1StringEncoding] : nil;
    if (!names.length) return fail("weight");
    NSMutableDictionary<NSString *, NSMutableArray *> *byDigest = [NSMutableDictionary dictionary];
    for (NSDictionary *file in files) {
        NSString *sha = file[@"sha256"];
        if (!byDigest[sha]) byDigest[sha] = [NSMutableArray array];
        [byDigest[sha] addObject:file];
    }
    bool found = false, conflict = false;
    NSUInteger remaining = maxSetBytes;
    NSUInteger count = 0;
    NSPredicate *validName = weightFilename();
    for (NSString *path in [names componentsSeparatedByString:@"\n"]) @autoreleasepool {
        if (path.length < 64 || path.length > 512) continue;
        NSArray *parts = [path componentsSeparatedByString:@"/"];
        if (parts.count > 2) continue;
        NSString *model = parts.count == 2 ? parts.firstObject : nil;
        if (model && !validModelID(model)) continue;
        NSString *name = parts.lastObject;
        if (![validName evaluateWithObject:name]) continue;
        NSString *sha = [name substringFromIndex:name.length - 64];
        NSMutableArray *targets = [NSMutableArray array];
        for (NSDictionary *file in byDigest[sha])
            if (!model || [model isEqual:file[@"modelID"]]) [targets addObject:file];
        if (!targets.count && (!model || scoped)) continue;

        // Limit both the number of subprocesses and expanded archive data.
        if (++count > maxSetFiles || !remaining) return fail("weight");
        NSUInteger limit = MIN(remaining, maxWeightBytes);
        if (targets.count) limit = MIN(limit, [targets.firstObject[@"bytes"] unsignedIntegerValue]);
        NSData *data = unzip(@[@"-p", source, path], limit, &remaining);
        if (!data) continue;
        if (!data.length || mfxswitch_weights::sha256_bytes(data.bytes, data.length) != sha.UTF8String) continue;
        NSString *marker = weight_dll::marker(data);
        NSString *canonicalName = @(mfxswitch_weights::weightName(sha.UTF8String, marker.UTF8String).c_str());
        if (![name isEqual:canonicalName] && ![name isEqual:sha] &&
            ![name isEqual:@(mfxswitch_weights::legacyWeightName(sha.UTF8String).c_str())]) continue;
        if (!targets.count) {
            [targets addObject:@{@"modelID": model, @"sha256": sha, @"bytes": @(data.length),
                                 @"filename": canonicalName, @"fingerprint": marker}];
        }
        for (NSDictionary *file in targets) {
            if (data.length != [file[@"bytes"] unsignedIntegerValue] ||
                (file[@"fingerprint"] && ![file[@"fingerprint"] isEqual:marker])) continue;
            found = true;
            if (!stored(file) && !publish(dir, file, data)) conflict = true;
        }
    }
    if (conflict) return fail("weightStore");
    return found ? 0 : fail("weight");
}

// Match only the basename chosen by the user. Patterns never enumerate paths.
NSArray *scanTargets(NSArray *models, NSArray *files, NSString *name) {
    NSMutableSet *matches = [NSMutableSet set];
    for (NSDictionary *plugin in models) {
        NSDictionary *sources = plugin[@"dllSources"];
        for (NSString *model in sources) {
            for (NSDictionary *build in sources[model][@"builds"]) {
                NSPredicate *pattern = [NSPredicate predicateWithFormat:@"SELF LIKE[c] %@", build[@"filename"]];
                if ([pattern evaluateWithObject:name]) {
                    [matches addObject:model];
                    break;
                }
            }
        }
    }
    return [files filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"modelID IN %@", matches]];
}

// The app hands off an open descriptor so the selected file need not be reopened.
NSData *readSource(int fd, NSArray *files, bool scan) {
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size <= 0 ||
        st.st_size > 600 * 1024 * 1024) return nil;
    if (!scan && ![[files valueForKey:@"bytes"] containsObject:@(st.st_size)]) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:st.st_size];
    for (off_t pos = 0; pos < st.st_size;) {
        ssize_t n = pread(fd, static_cast<char *>(data.mutableBytes) + pos, st.st_size - pos, pos);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return nil;
        pos += n;
    }
    return data;
}

int importWeights(NSArray *models, NSArray *files, NSString *source, bool scoped = false, int input = -1) {
    if (!source) return fail("weight");
    bool archive = [@[@"zip", @"weightset"] containsObject:source.pathExtension.lowercaseString];
    bool dll = [source.pathExtension.lowercaseString isEqual:@"dll"];
    NSDictionary *extracted = nil;
    NSData *raw = nil;
    NSString *digest = nil;
    if (archive) {
        struct stat st;
        if (input >= 0 || stat(source.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode) || st.st_size <= 0)
            return fail("weight");
    } else {
        NSArray *targets = dll ? files : scanTargets(models, files, source.lastPathComponent);
        int fd = input >= 0 ? input : open(source.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
        NSData *data = readSource(fd, files, dll || targets.count);
        if (input < 0 && fd >= 0) close(fd);
        if (!data) return fail(dll ? "dllRead" : "weight");
        // A broad pattern such as *.bin must not break individual weight imports.
        if (!dll && [[files valueForKey:@"bytes"] containsObject:@(data.length)]) {
            digest = @(mfxswitch_weights::sha256_bytes(data.bytes, data.length).c_str());
            if ([[files valueForKey:@"sha256"] containsObject:digest]) raw = data;
        }
        if (!raw) {
            if (!dll && !targets.count) return fail("weight");
            files = targets;
            if (![files filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"fingerprint != nil"]].count)
                return fail(dll ? "dllPlugins" : "weight");
            extracted = weight_dll::extract(data, files, dll);
        }
    }
    if (!archive && !raw) {
        // Verify a complete model set before publishing any of its files.
        NSMutableSet *complete = [NSMutableSet set], *incomplete = [NSMutableSet set];
        for (NSDictionary *file in files) {
            NSData *bytes = extracted[file[@"sha256"]];
            if (bytes && bytes.length == [file[@"bytes"] unsignedIntegerValue] &&
                (!file[@"fingerprint"] || [weight_dll::marker(bytes) isEqual:file[@"fingerprint"]]))
                [complete addObject:file[@"modelID"]];
            else [incomplete addObject:file[@"modelID"]];
        }
        [complete minusSet:incomplete];
        if (!complete.count) return fail(dll ? "dll" : "weight");
        files = [files filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"modelID IN %@", complete]];
    }
    NSString *root = [weightRegistry() stringByAppendingPathComponent:@"weights/sha256"];
    int dir = open(root.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
    if (dir < 0) return fail("weightStore");
    if (archive) {
        int result = restoreWeights(dir, source, files, scoped);
        close(dir);
        return result;
    }
    bool found = false, conflict = false;
    for (NSDictionary *file in files) @autoreleasepool {
        NSString *sha = file[@"sha256"];
        if (stored(file)) {
            if (extracted) found = true;
            continue;
        }
        NSUInteger size = [file[@"bytes"] unsignedIntegerValue];
        NSData *data = extracted ? extracted[sha] : ([sha isEqual:digest] ? raw : nil);
        if (!data || data.length != size ||
            (file[@"fingerprint"] && ![weight_dll::marker(data) isEqual:file[@"fingerprint"]])) continue;
        found = true;
        if (!publish(dir, file, data)) conflict = true;
    }
    close(dir);
    if (conflict) return fail("weightStore");
    return found ? 0 : fail("weight");
}

NSUUID *currentBoot() {
    char uuid[64] = {};
    size_t size = sizeof(uuid) - 1;
    if (sysctlbyname("kern.bootsessionuuid", uuid, &size, nullptr, 0)) return nil;
    return [[NSUUID alloc] initWithUUIDString:@(uuid)];
}

// The index and the boot in which it was published change atomically. If
// the index predates this boot, no inactive version could have been loaded
// from it during this boot. Always collect BEFORE changing the active set.
void collectInactive(NSString *folder, NSArray *rows, NSString *incoming) {
    NSMutableSet *keep = [NSMutableSet setWithArray:[rows valueForKey:@"sha256"]];
    if (incoming) [keep addObject:incoming];
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *name in [fm contentsOfDirectoryAtPath:folder error:nil]) @autoreleasepool {
        if (![name.pathExtension isEqual:@"mfxplugin"]) continue;
        NSString *digest = name.stringByDeletingPathExtension;
        NSString *path = bundlePath(folder, digest);
        if (!path || [keep containsObject:digest]) continue;
        // Leave links, unknown folders and unverified bundles alone.
        struct stat st;
        if (lstat(path.fileSystemRepresentation, &st) || !S_ISDIR(st.st_mode) ||
            ![inspect(path).info[@"sha256"] isEqual:digest]) continue;
        [fm removeItemAtPath:path error:nil];
    }
}

int publishIndex(NSString *folder, NSArray *rows, NSUUID *boot, NSDictionary *defaults) {
    if (defaults.count > 128) return fail("limit");
    NSMutableDictionary *index = [@{@"version": @1, @"plugins": rows} mutableCopy];
    if (defaults.count) index[@"defaults"] = defaults;
    if (boot) index[@"bootSession"] = boot.UUIDString;
    NSData *data = [NSJSONSerialization dataWithJSONObject:index options:NSJSONWritingSortedKeys error:nil];
    if (!data || ![data writeToFile:[folder stringByAppendingPathComponent:@"active.json"]
                            options:NSDataWritingAtomic error:nil]) return fail("permissions");
    return 0;
}

// Remember which defaults have been offered in the same atomic index as
// activation. An absent row with a remembered ID is a deliberate removal.
int seedDefaults(NSString *provider, NSString *folder, NSMutableArray *rows,
                 NSDictionary *defaults, NSUUID *boot, bool restore) {
    NSString *media = [provider stringByAppendingPathComponent:@"Upscalers"];
    NSArray *included = receipts(media);
    if (!included) return fail("catalog");
    NSMutableDictionary *seen = [defaults mutableCopy];
    NSMutableArray *bundled = [NSMutableArray array];
    bool changed = false;
    for (NSDictionary *row in included) @autoreleasepool {
        NSString *key = row[@"id"], *digest = row[@"sha256"];
        NSString *source = bundlePath(media, digest);
        NSDictionary *info = inspect(source, row).info;
        if (!info) return fail("invalid");
        [bundled addObject:info];
        NSDictionary *active = nil;
        for (NSDictionary *entry in rows)
            if ([entry[@"id"] isEqual:key] || [entry[@"modelID"] isEqual:row[@"modelID"]]) {
                active = entry;
                break;
            }
        if (active) {
            // Only upgrade our own unchanged seed. A manual install or a
            // Sparkle update always wins, even across app upgrades.
            if (![active[@"id"] isEqual:key] || ![active[@"modelID"] isEqual:row[@"modelID"]] ||
                ![active[@"sha256"] isEqual:defaults[key]] || [digest isEqual:defaults[key]]) continue;
            NSDictionary *old = inspect(bundlePath(folder, defaults[key]), active).info;
            if (!old || [info[@"version"] compare:old[@"version"] options:NSNumericSearch] != NSOrderedDescending) continue;
            [rows removeObject:active];
        } else if (defaults[key] && !restore) continue;
        if (rows.count >= 128) return fail("limit");
        if (!tree(source) || !stage(source, folder, row)) return fail("copy");
        [rows addObject:@{@"id": key, @"modelID": row[@"modelID"], @"sha256": digest}];
        seen[key] = digest;
        changed = true;
    }
    if (changed && publishIndex(folder, rows, boot, seen)) return 1;
    return output(bundled);
}

int change(NSString *provider, bool install, const char *argument, NSString *approved, NSString *expected = nil, const char *seed = nullptr,
           NSString *fileReview = nil) {
    NSString *folder = store(providerID(provider));
    if (!folder) return fail("provider");
    const bool cleanup = !argument && !seed;
    if (argument && !bundlePath(folder, approved)) return fail("invalid");
    NSString *source = install ? canonical(argument) : nil;
    NSDictionary *info = nil;
    if (install) {
        if (!source || !tree(source)) return fail("invalid");
        info = inspect(source).info;
        if (![info[@"sha256"] isEqual:approved]) return fail("changed");
        for (NSDictionary *row in receipts([provider stringByAppendingPathComponent:@"Upscalers"])) {
            bool sameID = [row[@"id"] isEqual:info[@"id"]];
            bool sameModel = [row[@"modelID"] isEqual:info[@"modelID"]];
            if (sameID != sameModel && !(sameID && fileReview.length)) return fail(sameID ? "identity" : "duplicate");
        }
    }
    if (!cleanup && mkdir(folder.fileSystemRepresentation, 0775) && errno != EEXIST) return fail("permissions");
    // Serialize with other manager instances. All file descriptors close at helper exit.
    int dir = open(folder.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
    if (dir < 0) return cleanup && errno == ENOENT ? 0 : fail("permissions");
    if (cleanup && faccessat(dir, "active.json", F_OK, AT_SYMLINK_NOFOLLOW) != 0) return 0;
    if (openat(dir, ".lock", O_CREAT | O_WRONLY | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0664) < 0)
        return fail("locked");
    NSUUID *previousBoot = nil;
    NSDictionary *defaults = nil;
    NSMutableArray *rows = [receipts(folder, &previousBoot, &defaults) mutableCopy];
    if (!rows) return fail("catalog");
    NSUUID *boot = currentBoot();
    if (seed) return seedDefaults(provider, folder, rows, defaults, boot, !strcmp(seed, "restore"));
    if (previousBoot && boot && ![previousBoot isEqual:boot])
        collectInactive(folder, rows, approved);
    // An older manager may have written an index without a boot ID.
    // Establish a baseline and wait for another boot in that case.
    if (cleanup) return !boot || [previousBoot isEqual:boot] ? 0 : publishIndex(folder, rows, boot, defaults);
    NSString *identifier = install ? info[@"id"] : @(argument);
    NSDictionary *previous = nil;
    for (NSDictionary *row in rows) {
        if ([row[@"id"] isEqual:identifier]) previous = row;
        else if (install && [row[@"modelID"] isEqual:info[@"modelID"]]) return fail("duplicate");
    }
    // A file review approves a particular installed bundle, or an empty slot.
    // Check under the publication lock, including when only the model ID changed.
    if (fileReview && (previous ? ![previous[@"sha256"] isEqual:fileReview] : fileReview.length != 0))
        return fail("changed");
    if (expected) {
        // Compare the effective version under the same lock as publication.
        // A manual replacement or removal while downloading wins.
        NSDictionary *current = nil;
        for (NSDictionary *row in catalog(provider))
            if ([row[@"id"] isEqual:identifier]) current = row;
        if (![current[@"sha256"] isEqual:expected] ||
            ![current[@"modelID"] isEqual:info[@"modelID"]]) return fail("changed");
    }
    if (previous) [rows removeObject:previous];
    // Remember a removal even if this was a pre-migration manual install.
    if (!install && previous && !defaults[identifier]) {
        for (NSDictionary *row in receipts([provider stringByAppendingPathComponent:@"Upscalers"])) {
            if ([row[@"id"] isEqual:identifier]) {
                NSMutableDictionary *seen = [defaults mutableCopy];
                seen[identifier] = row[@"sha256"];
                defaults = seen;
            }
        }
    }
    if (install) {
        if (previous && !fileReview && ![previous[@"modelID"] isEqual:info[@"modelID"]]) return fail("identity");
        if (rows.count >= 128) return fail("limit");
        NSDictionary *row = @{@"id": identifier, @"modelID": info[@"modelID"], @"sha256": approved};
        if (!stage(source, folder, row, fileReview != nil)) return fail("copy");
        [rows addObject:row];
    } else if (![previous[@"sha256"] isEqual:approved]) return fail("changed");
    return publishIndex(folder, rows, boot, defaults);
}
}

int main(int argc, char **argv) {
    @autoreleasepool {
        umask(0002);
        if (argc == 4 && !strcmp(argv[1], "unpack")) {
            NSString *unpacked = unpackPlugin(canonical(argv[2]), @(argv[3]));
            // macOS can return /var/folders for a private /private/var/folders
            // path. Resolve the system prefix before the no-follow validator.
            NSString *source = unpacked ? canonical(unpacked.fileSystemRepresentation) : nil;
            if (!source || !tree(source)) return fail("invalid");
            return output(inspect(source).info);
        }
        if (argc == 3 && !strcmp(argv[1], "inspect")) {
            NSString *source = canonical(argv[2]);
            if (!source || !tree(source)) return fail("invalid");
            return output(inspect(source).info);
        }
        if (argc < 3) return fail("usage");
        NSString *provider = canonical(argv[2]);
        NSString *folder = provider ? store(providerID(provider)) : nil;
        if (!folder) return fail("provider");
        if (argc == 3 && (!strcmp(argv[1], "seed") || !strcmp(argv[1], "restore"))) {
            if (![NSFileManager.defaultManager fileExistsAtPath:[provider stringByAppendingPathComponent:@"Upscalers/active.json"]])
                return output(@[]);
            return change(provider, false, nullptr, nil, nil, argv[1]);
        }
        if (argc == 3 && !strcmp(argv[1], "cleanup"))
            return change(provider, false, nullptr, nil);
        if (argc == 4 && !strcmp(argv[1], "weight-export-all"))
            return exportWeights(nil, canonical(argv[3]));
        if (!strcmp(argv[1], "list") || !strncmp(argv[1], "weight", 6)) {
            NSArray *models = plugins(provider);
            if (!models) return fail("catalog");
            if (argc == 3 && !strcmp(argv[1], "list")) return output(models);
            if (argc == 5 && !strcmp(argv[1], "weights")) {
                for (NSDictionary *item in models)
                    if ([item[@"sha256"] isEqual:@(argv[3])] && item[@"weights"])
                        return importWeights(@[item], item[@"weights"], canonical(argv[4]), true);
                return fail("changed");
            }
            NSArray *files = inventory(models);
            if (!files) return fail("catalog");
            if (argc == 3 && !strcmp(argv[1], "weight-list"))
                return output(@{@"plugins": models, @"weights": files});
            if (argc == 3 && !strcmp(argv[1], "weight-import-dll"))
                return importWeights(models, files, @"selected.dll", false, STDIN_FILENO);
            if (argc == 4 && !strcmp(argv[1], "weight-import-file"))
                return importWeights(models, files, @(argv[3]), false, STDIN_FILENO);
            if (argc == 4 && !strcmp(argv[1], "weight-import"))
                return importWeights(models, files, canonical(argv[3]));
            if (argc == 4 && !strcmp(argv[1], "weight-export"))
                return exportWeights(files, canonical(argv[3]));
        }
        if (argc == 6 && !strcmp(argv[1], "install-file"))
            return change(provider, true, argv[3], @(argv[4]), nil, nullptr, @(argv[5]));
        if (argc == 6 && !strcmp(argv[1], "update"))
            return change(provider, true, argv[3], @(argv[4]), @(argv[5]));
        if (argc == 5 && (!strcmp(argv[1], "install") || !strcmp(argv[1], "remove")))
            return change(provider, !strcmp(argv[1], "install"), argv[3], @(argv[4]));
        return fail("usage");
    }
}
