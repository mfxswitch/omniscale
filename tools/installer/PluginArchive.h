// SPDX-License-Identifier: MIT
#pragma once
#include <memory>

// macOS ships libarchive and its man pages but omits the C headers in some
// SDKs. Use only the public ZIP reader ABI, never archive_write_disk.
#if __has_include(<archive.h>) && __has_include(<archive_entry.h>)
#include <archive.h>
#include <archive_entry.h>
#else
extern "C" {
struct archive;
struct archive_entry;
archive *archive_read_new(void);
int archive_read_free(archive *);
int archive_read_support_format_zip_seekable(archive *);
int archive_read_open_filename(archive *, const char *, size_t);
int archive_read_next_header(archive *, archive_entry **);
ssize_t archive_read_data(archive *, void *, size_t);
const char *archive_entry_pathname(archive_entry *);
const char *archive_entry_hardlink(archive_entry *);
const char *archive_entry_symlink(archive_entry *);
mode_t archive_entry_mode(archive_entry *);
int64_t archive_entry_size(archive_entry *);
}
#endif

// The caller owns a private, disposable directory. Never honor permissions,
// links or extended attributes supplied by the archive.
static NSString *unpackPlugin(NSString *zip, NSString *folder) {
    if (!zip || !folder || mkdir(folder.fileSystemRepresentation, 0700)) return nil;
    std::unique_ptr<archive, decltype(&archive_read_free)> reader(archive_read_new(), archive_read_free);
    auto a = reader.get();
    if (!a || archive_read_support_format_zip_seekable(a) ||
        archive_read_open_filename(a, zip.fileSystemRepresentation, 65536)) return nil;
    NSString *root = nil;
    NSMutableSet *seen = [NSMutableSet set];
    int64_t budget = 512 * 1024 * 1024;
    for (;;) @autoreleasepool {
        archive_entry *entry = nullptr;
        int result = archive_read_next_header(a, &entry);
        if (result == 1) break; // ARCHIVE_EOF
        if (result || seen.count >= 50000 || archive_entry_hardlink(entry) || archive_entry_symlink(entry)) return nil;
        const char *raw = archive_entry_pathname(entry);
        if (!raw || strlen(raw) >= PATH_MAX) return nil;
        NSString *name = [NSString stringWithUTF8String:raw];
        mode_t mode = archive_entry_mode(entry);
        if (S_ISDIR(mode) && [name hasSuffix:@"/"]) name = [name substringToIndex:name.length - 1];
        NSArray<NSString *> *parts = [name componentsSeparatedByString:@"/"];
        if (!name.length || parts.count > 64 || [name containsString:@"\\"] ||
            [parts containsObject:@""] || [parts containsObject:@"."] || [parts containsObject:@".."] ||
            [seen containsObject:name.lowercaseString]) return nil;
        [seen addObject:name.lowercaseString];
        if (!root) root = parts.firstObject;
        if (![root.pathExtension isEqual:@"mfxplugin"] || ![root isEqual:parts.firstObject] ||
            (parts.count > 1 && ![parts[1] isEqual:@"Contents"])) return nil;
        NSString *path = [folder stringByAppendingPathComponent:name];
        int64_t size = archive_entry_size(entry);
        if (size < 0 || size > budget || (S_ISDIR(mode) ? size != 0 : !S_ISREG(mode) || parts.count < 3)) return nil;
        NSString *dir = S_ISDIR(mode) ? path : path.stringByDeletingLastPathComponent;
        if (![NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES
                attributes:@{NSFilePosixPermissions:@0700} error:nil]) return nil;
        if (S_ISDIR(mode)) continue;
        int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode & 0111 ? 0700 : 0600);
        if (fd < 0) return nil;
        budget -= size;
        char buffer[65536];
        ssize_t n;
        while ((n = archive_read_data(a, buffer, sizeof(buffer))) > 0) {
            if (n > size || write(fd, buffer, n) != n) break;
            size -= n;
        }
        if (close(fd) || n != 0 || size != 0) return nil;
    }
    return root ? [folder stringByAppendingPathComponent:root] : nil;
}
