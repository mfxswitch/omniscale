// SPDX-License-Identifier: MIT
import Darwin
import Foundation

// Sparkle checks the bundle directory and its parent, then preserves ownership.
// Give the console administrator the directories needed to replace and clean up
// this bundle. Leave files, links, the registry and its helper alone.
struct UpdateOwnership {
    let command: String

    var appleScriptCommand: String {
        command.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    static func candidate(for app: URL) -> Self? {
        var console = stat()
        guard lstat("/dev/console", &console) == 0, console.st_uid != 0,
              geteuid() == 0 || (geteuid() == console.st_uid && access("/Applications", W_OK) == 0),
              let account = getpwuid(console.st_uid)?.pointee else { return nil }
        var groups = [Int32](repeating: 0, count: 128)
        var count = Int32(groups.count)
        guard getgrouplist(account.pw_name, Int32(bitPattern: account.pw_gid), &groups, &count) == 0,
              groups.prefix(Int(count)).contains(80) else { return nil } // macOS admin
        var info = stat()
        guard lstat(app.path, &info) == 0 else { return nil }
        return plan(path: app.path, info: info, uid: console.st_uid, gid: account.pw_gid)
    }

    static func plan(path: String, info: stat, uid: uid_t, gid: gid_t) -> Self? {
        guard path == "/Applications/OmniScale.app" || path == "/Applications/OmniScale Local.app",
              uid != 0, info.st_uid == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_mode & 0o722 == 0o700 else { return nil }
        // Only fixed paths and numeric values enter the privileged shell. Pin
        // its working directory across the prompt and reject redirected paths.
        // Visit parents last so a newly writable directory is never traversed.
        return Self(command: """
        set -eu
        cd -P '\(path)'
        [ "$(/bin/pwd -P)" = '\(path)' ]
        [ "$(/usr/bin/stat -f '%d:%i:%u' .)" = '\(info.st_dev):\(info.st_ino):0' ]
        [ "$(/usr/bin/stat -f %u /dev/console)" = '\(uid)' ]
        unsafe=$(/usr/bin/find -P -x . -type d \\( ! -user root -o -perm -020 -o -perm -002 -o -acl \\) -print)
        [ -z "$unsafe" ]
        /usr/bin/find -P -x . -depth -type d -exec /usr/sbin/chown -h \(uid):\(gid) {} +
        """)
    }
}
