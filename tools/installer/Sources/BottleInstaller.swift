// SPDX-License-Identifier: MIT
// Shared by the launcher and the standalone CrossOver release. No developer tools at install time.
import Foundation
import Darwin

struct InstallFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct FrameworkAccessError: LocalizedError {
    let directory: URL
    let reason: String

    var errorDescription: String? {
        "Cannot write to \(directory.path) (\(reason)). Check Privacy & Security → App Management for the app running the installer."
    }

    // A successful probe doesn't guarantee macOS will allow the actual copy or swap.
    static func withGuidance(in directory: URL, _ operation: () throws -> Void) throws {
        do {
            try operation()
        } catch {
            var cause: NSError? = error as NSError
            while let current = cause {
                if (current.domain == NSCocoaErrorDomain &&
                    [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(current.code)) ||
                   (current.domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM)].contains(current.code)) {
                    throw FrameworkAccessError(directory: directory, reason: error.localizedDescription)
                }
                cause = current.userInfo[NSUnderlyingErrorKey] as? NSError
            }
            throw error
        }
    }

    static func check(_ directory: URL) throws {
        // File mode bits cannot tell us whether App Management permits a write.
        // Use an exclusive, empty file in the exact directory we will modify.
        let file = directory.appendingPathComponent(".fsr4-write-test-" + UUID().uuidString)
        let descriptor = open(file.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        if descriptor < 0 {
            let code = errno
            if code == EACCES || code == EPERM {
                throw FrameworkAccessError(directory: directory, reason: String(cString: strerror(code)))
            }
            throw InstallFailure("Cannot write to \(directory.path) (\(String(cString: strerror(code)))).")
        }
        defer { close(descriptor) }
        try withGuidance(in: directory) { try FileManager.default.removeItem(at: file) }
    }
}

// Stage every replacement next to its destination. Keep the previous file until
// the loader probe and bottle write succeed, including on a shared-hook update.
private final class Changes {
    let fm = FileManager.default
    private var undo: [() -> Void] = []
    private var garbage: [URL] = []

    func finish(commit: Bool) {
        if !commit { for revert in undo.reversed() { revert() } }
        if commit { for url in garbage { try? fm.removeItem(at: url) } }
    }

    func replaceFrameworkFile(_ destination: URL, with source: URL?) throws {
        try FrameworkAccessError.withGuidance(in: destination.deletingLastPathComponent()) {
            try replace(destination, with: source)
        }
    }

    func replace(_ destination: URL, with source: URL?) throws {
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let temp = parent.appendingPathComponent(".fsr4-" + UUID().uuidString)
        if let source {
            do { try fm.copyItem(at: source, to: temp) }
            catch {
                try? fm.removeItem(at: temp)
                throw error
            }
        }
        let exists = fm.fileExists(atPath: destination.path)
        if exists && source != nil {
            guard renamex_np(temp.path, destination.path, UInt32(RENAME_SWAP)) == 0 else {
                let code = errno
                try? fm.removeItem(at: temp)
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                              userInfo: [NSLocalizedDescriptionKey: "Could not replace \(destination.path) (\(String(cString: strerror(code))))."])
            }
            undo.append {
                if renamex_np(temp.path, destination.path, UInt32(RENAME_SWAP)) != 0 {
                    print("Rollback failed. Previous version retained at \(temp.path)")
                    return
                }
                try? FileManager.default.removeItem(at: temp)
            }
        } else if exists {
            try fm.moveItem(at: destination, to: temp)
            undo.append { try? FileManager.default.moveItem(at: temp, to: destination) }
        } else if source != nil {
            try fm.moveItem(at: temp, to: destination)
            undo.append { try? FileManager.default.removeItem(at: destination) }
        }
        if exists { garbage.append(temp) }
    }
}

struct BottleInstaller {
    private let hook = "libMFXSwitchRuntimeOptIn.dylib"
    private var load: Data { Data("@loader_path/\(hook)".utf8) }
    private let legacyHooks = ["libfsr4hook.dylib", "libMFXSwitchHostOptIn.dylib"]
    private func previousHook(in bytes: Data) -> String? {
        legacyHooks.first { bytes.range(of: Data("@loader_path/\($0)".utf8)) != nil }
    }

    private let fm = FileManager.default
    private let root = Payload.installRoot.resolvingSymlinksInPath()
    private var dist: URL { root.appendingPathComponent("dist/crossover") }
    // The standalone CLI carries the same runtime beside the probe.
    private var runtime: URL {
        let adjacent = tools.appendingPathComponent(hook)
        if fm.fileExists(atPath: adjacent.path) { return adjacent }
        return tools.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Frameworks/libMFXSwitchRuntime.dylib")
    }
    let tools: URL
    var intelAvailable = SystemCheck.canLoadIntelCode()
    let log: (String) -> Void
    private let frameworkKey = "MFXSWITCH_FRAMEWORK"
    private func frameworkPath(_ values: [String: String]) -> String? {
        values[frameworkKey] ?? values["FSR4_FRAMEWORK"]
    }
    // Older installers can record /private/var where Foundation uses /var.
    // Compare destinations without changing the path validated during restore.
    private func sameFramework(_ first: String?, _ second: String?) -> Bool {
        guard let first, let second else { return false }
        return URL(fileURLWithPath: first).resolvingSymlinksInPath().path ==
            URL(fileURLWithPath: second).resolvingSymlinksInPath().path
    }

    private let redirectKey = "D3DMETAL_FRAMEWORK_PATH"

    private func run(_ path: String, _ args: [String]) throws {
        log("+ " + ([path] + args).joined(separator: " "))
        let result = runCommand(path, args)
        guard result.ok else { throw InstallFailure(result.output.isEmpty ? "\(path) failed" : result.output) }
    }

    // Only edit a private staging copy.
    private func patch(_ url: URL) throws {
        let bytes = try patchedFramework(Data(contentsOf: url))
        try bytes.write(to: url)
        try run("/usr/bin/codesign", ["--force", "--sign", "-", "--timestamp=none", url.path])
    }

    // Preview ships both architectures in one framework. Mach-O section
    // offsets are relative to the start of each slice, not the fat header.
    func patchedFramework(_ input: Data) throws -> Data {
        let invalid = InstallFailure("Unsupported D3DMetal layout. No changes made.")
        let intel = 0x01000007, arm = 0x0100000c
        func big(_ offset: Int) -> Int {
            input.withUnsafeBytes { Int(UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
        }
        guard input.count >= 32, input.range(of: load) == nil else { throw invalid }
        if big(0) != 0xcafebabe {
            return try patchedSlice(input, cpu: intel)
        }
        // Support the two-slice FAT_MAGIC layout only. Validate both records
        // before changing either slice and preserve all container offsets.
        guard input.count >= 48, big(4) == 2 else { throw invalid }
        var slices: [Int: Range<Int>] = [:]
        for entry in [8, 28] {
            let cpu = big(entry), start = big(entry + 8), size = big(entry + 12)
            let range = start..<(start + size)
            guard cpu == intel || cpu == arm, slices[cpu] == nil,
                  start >= 48, size >= 32, range.upperBound <= input.count,
                  !slices.values.contains(where: { $0.overlaps(range) }) else { throw invalid }
            slices[cpu] = range
        }
        var output = input
        for (cpu, range) in slices {
            output.replaceSubrange(range, with: try patchedSlice(input.subdata(in: range), cpu: cpu))
        }
        return output
    }

    private func patchedSlice(_ input: Data, cpu: Int) throws -> Data {
        var bytes = input
        let invalid = InstallFailure("Unsupported D3DMetal layout. No changes made.")
        func word(_ offset: Int) throws -> Int {
            guard offset >= 0, offset + 4 <= bytes.count else { throw invalid }
            return bytes.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        }
        guard try word(0) == 0xfeedfacf, try word(4) == cpu else { throw invalid }
        let count = try word(16), size = try word(20), end = 32 + size
        var cursor = 32, text = 0
        for _ in 0..<count {
            let cmd = try word(cursor), length = try word(cursor + 4)
            guard length >= 8, cursor + length <= end, end <= bytes.count else { throw invalid }
            if cmd == 0x19 {
                guard length >= 72 else { throw invalid }
                let n = try word(cursor + 64)
                guard 72 + 80 * n <= length else { throw invalid }
                for i in 0..<n {
                    let section = cursor + 72 + i * 80
                    if bytes[section..<(section+7)].elementsEqual("__text\0".utf8) { text = try word(section + 48) }
                }
            }
            cursor += length
        }
        let length = (24 + load.count + 8) & ~7
        guard cursor == end, end + length <= text, text <= bytes.count,
              bytes[end..<(end + length)].allSatisfy({ $0 == 0 }) else { throw invalid }
        func put(_ offset: Int, _ value: Int) {
            withUnsafeBytes(of: UInt32(value).littleEndian) { bytes.replaceSubrange(offset..<(offset+4), with: $0) }
        }
        put(16, count + 1)
        put(20, size + length)
        for (i, value) in [12, length, 24, 0, 65536, 65536].enumerated() { put(end + i * 4, value) }
        bytes.replaceSubrange((end + 24)..<(end + 24 + load.count), with: load)
        return bytes
    }

    private func probe(_ binary: URL) throws {
        guard intelAvailable else {
            log("Skipping Intel load test because Rosetta is unavailable.")
            return
        }
        try run(tools.appendingPathComponent("dlopen_test").path, [binary.path, "--require-runtime"])
    }

    private func install(_ app: URL, staging: URL, changes: Changes) throws -> [String:String] {
        guard let framework = SystemCheck.d3dmetal(in: app) else { throw InstallFailure("D3DMetal not found in \(app.path)") }
        let shared = framework.deletingLastPathComponent().appendingPathComponent("libd3dshared.dylib")
        let redirect = try Data(contentsOf: shared).range(of: Data(redirectKey.utf8)) != nil
        let relative = "Versions/A/D3DMetal"
        let binary = framework.appendingPathComponent(relative)
        let backup = binary.appendingPathExtension("fsr4-original")
        let library = binary.deletingLastPathComponent().appendingPathComponent(hook)
        let bytes = try Data(contentsOf: binary)
        let legacyHook = previousHook(in: bytes)
        let legacy = legacyHook != nil
        let current = bytes.range(of: load) != nil
        let patched = current || legacy
        guard !patched || fm.fileExists(atPath: backup.path) else { throw InstallFailure("Missing original D3DMetal backup. Reinstall CrossOver first.") }
        if !current && !redirect && fm.fileExists(atPath: library.path) && (legacy || !fm.fileExists(atPath: backup.path)) {
            throw InstallFailure("An unknown hook is already installed. Check the CrossOver app before continuing.")
        }
        if !redirect {
            guard binary.resolvingSymlinksInPath() == binary.standardizedFileURL else { throw InstallFailure("Unexpected D3DMetal symlink.") }
            try FrameworkAccessError.check(binary.deletingLastPathComponent())
        }
        let copy = staging.appendingPathComponent("D3DMetal.framework")
        try fm.copyItem(at: framework, to: copy)
        let staged = copy.appendingPathComponent(relative)
        guard staged.resolvingSymlinksInPath().path == copy.resolvingSymlinksInPath().appendingPathComponent(relative).path,
              backup.resolvingSymlinksInPath().path == backup.path else {
            throw InstallFailure("Unexpected framework symlink.")
        }
        let stagedHook = staged.deletingLastPathComponent().appendingPathComponent(hook)
        let obsolete = legacyHooks.map { staged.deletingLastPathComponent().appendingPathComponent($0) }
        for file in [staged, stagedHook, staged.appendingPathExtension("fsr4-original")] + obsolete where fm.fileExists(atPath: file.path) {
            try fm.removeItem(at: file)
        }
        try fm.copyItem(at: patched ? backup : binary, to: staged)
        try fm.copyItem(at: runtime, to: stagedHook)
        try patch(staged)
        // Verify the staged framework and universal library before touching
        // CrossOver. The in-place install only replaces the two binaries.
        for file in [staged, stagedHook] {
            try run("/usr/bin/codesign", ["--verify", "--strict", "--all-architectures", file.path])
        }
        try probe(staged)

        var settings = ["MFXSWITCH_ENABLED": "1", "D3DM_ENABLE_METALFX": "1"]
        if redirect {
            let target = dist.appendingPathComponent("D3DMetal.framework")
            try changes.replace(target, with: copy)
            settings[redirectKey] = target.appendingPathComponent(relative).path
        } else {
            if !patched { try changes.replaceFrameworkFile(backup, with: binary) }
            try changes.replaceFrameworkFile(library, with: stagedHook)
            try changes.replaceFrameworkFile(binary, with: staged)
            guard fm.contentsEqual(atPath: staged.path, andPath: binary.path),
                  fm.contentsEqual(atPath: stagedHook.path, andPath: library.path) else {
                throw InstallFailure("Installed files differ from the verified copies.")
            }
            try probe(binary)
            if let legacyHook {
                try changes.replaceFrameworkFile(binary.deletingLastPathComponent().appendingPathComponent(legacyHook), with: nil)
            }
            settings[frameworkKey] = binary.path
        }
        return settings
    }

    private func restore(_ path: String, conf: URL, changes: Changes) throws {
        let binary = URL(fileURLWithPath: path).standardizedFileURL
        guard SystemCheck.d3dmetalPaths.contains(where: { binary.path.hasSuffix("/" + $0 + "/Versions/A/D3DMetal") }),
              binary.resolvingSymlinksInPath() == binary else { throw InstallFailure("Unexpected CrossOver framework path.") }
        guard fm.fileExists(atPath: path) else { return }
        let sibling = conf.deletingLastPathComponent().deletingLastPathComponent()
        for bottle in Bottles.list() + Bottles.list(in: sibling) where bottle.conf.resolvingSymlinksInPath() != conf {
            let other = try String(contentsOf: bottle.conf, encoding: .utf8)
            if sameFramework(frameworkPath(Bottles.values(in: other)), path) { return }
        }
        let backup = binary.appendingPathExtension("fsr4-original")
        let bytes = try Data(contentsOf: binary)
        let installedHook: String
        if bytes.range(of: load) != nil { installedHook = hook }
        else if let previous = previousHook(in: bytes) { installedHook = previous }
        else { return }
        guard backup.resolvingSymlinksInPath().path == backup.path else { throw InstallFailure("Unexpected backup symlink.") }
        guard fm.fileExists(atPath: backup.path) else { throw InstallFailure("Missing original D3DMetal backup.") }
        try FrameworkAccessError.check(binary.deletingLastPathComponent())
        try changes.replaceFrameworkFile(binary, with: backup)
        try changes.replaceFrameworkFile(backup, with: nil)
        try changes.replaceFrameworkFile(binary.deletingLastPathComponent().appendingPathComponent(installedHook), with: nil)
    }

    enum Operation: Sendable {
        case install(app: URL)
        case restore
    }

    func execute(_ operation: Operation, bottle: URL) throws {
        let conf = bottle.resolvingSymlinksInPath()
        guard conf.lastPathComponent == "cxbottle.conf" else { throw InstallFailure("Expected cxbottle.conf") }
        // Serialize changes across the launcher and the standalone tool.
        try fm.createDirectory(at: dist, withIntermediateDirectories: true)
        let lock = open(dist.appendingPathComponent("install.lock").path, O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK, 0o600)
        guard lock >= 0 else { throw InstallFailure("Could not lock the CrossOver installer. Check permissions or wait for another install.") }
        defer { close(lock) }
        let text = try String(contentsOf: conf, encoding: .utf8)
        let old = Bottles.values(in: text)
        let registry = dist.appendingPathComponent("bottles.json")
        var paths = Set<String>()
        if fm.fileExists(atPath: registry.path) {
            paths = try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: registry))
        }
        paths.remove(conf.path)
        let changes = Changes()
        var success = false
        defer { changes.finish(commit: success) }
        var values: [String:String] = [:]
        if case let .install(app) = operation {
            let stage = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: stage, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: stage) }
            values = try install(app.resolvingSymlinksInPath(), staging: stage, changes: changes)
            let backups = dist.appendingPathComponent("backups")
            try fm.createDirectory(at: backups, withIntermediateDirectories: true)
            let backup = backups.appendingPathComponent(conf.deletingLastPathComponent().lastPathComponent + ".cxbottle.conf")
            if !fm.fileExists(atPath: backup.path) { try fm.copyItem(at: conf, to: backup) }
        }
        if let previous = frameworkPath(old), !sameFramework(previous, values[frameworkKey]) {
            // Manually added bottles may live outside the configured search paths.
            let shared = try paths.contains { path in
                guard fm.fileExists(atPath: path) else { return false }
                let other = try String(contentsOfFile: path, encoding: .utf8)
                return sameFramework(frameworkPath(Bottles.values(in: other)), previous)
            }
            if !shared { try restore(previous, conf: conf, changes: changes) }
        }
        if values[frameworkKey] != nil { paths.insert(conf.path) }
        let updated = Bottles.updating(text, with: values)
        guard try String(contentsOf: conf, encoding: .utf8) == text else { throw InstallFailure("Bottle changed during installation. Try again.") }
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        try JSONEncoder().encode(paths.sorted()).write(to: temp)
        try changes.replace(registry, with: temp)
        try updated.write(to: conf, atomically: true, encoding: .utf8)
        success = true
    }
}
