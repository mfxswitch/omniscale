// SPDX-License-Identifier: MIT
import AppKit
import Carbon.HIToolbox
import Observation

@MainActor @Observable
final class InputCapture {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var hosts: [HookActivity] = []
    private var recording: Int32 = -1
    private var stopping = false
    private(set) var message: String?
    private(set) var saved: URL?
    var active: Bool { recording >= 0 }

    nonisolated static var folder: URL { URL.moviesDirectory.appending(path: "OmniScale") }

    func update(_ games: [HookActivity]) {
        hosts = games
        if games.isEmpty && !active {
            if let hotKey { UnregisterEventHotKey(hotKey) }
            hotKey = nil
            return
        }
        guard hotKey == nil else { return }
        let target = GetApplicationEventTarget()
        if handler == nil {
            var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(target, { _, event, context in
                var key = EventHotKeyID()
                guard let context,
                      GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                        EventParamType(typeEventHotKeyID), nil,
                                        MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                      key.signature == 0x4f534341, key.id == 1 else { return OSStatus(eventNotHandledErr) }
                MainActor.assumeIsolated {
                    Unmanaged<InputCapture>.fromOpaque(context).takeUnretainedValue().toggle()
                }
                return noErr
            }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        let key = EventHotKeyID(signature: 0x4f534341, id: 1)
        if handler == nil || RegisterEventHotKey(UInt32(kVK_ANSI_C), UInt32(cmdKey | controlKey | optionKey),
                                                key, target, 0, &hotKey) != noErr {
            message = String(localized: "Capture shortcut unavailable. Use the Upscalers menu.")
        }
    }

    func shutdown() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
    }

    func dismiss() { message = nil; saved = nil }

    func toggle() {
        if active {
            stopping = true
            return
        }
        dismiss()
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let recent = hosts.filter { ($0.secondsSinceFrame ?? .max) < 3 }
        guard let game = hosts.first(where: { $0.id == front }) ?? (recent.count == 1 ? recent.first : nil),
              HookActivity.processID(game.session) == game.id else {
            message = String(localized: "Bring a game using OmniScale to the front and try again.")
            return
        }
        do {
            let (directory, file) = try Self.request(game)
            recording = file
            stopping = false
            message = String(localized: "Waiting for upscaler inputs…")
            Task {
                defer {
                    unlinkat(directory, game.session + ".capture", 0)
                    close(directory)
                    close(file)
                    recording = -1
                    update(hosts)
                }
                await collect(file)
            }
        } catch {
            message = error.localizedDescription
        }
    }

    // Use only verified activity directories, including the game's Darwin cache.
    // The provider unlinks the fresh request when it takes its own descriptor.
    static func request(_ game: HookActivity, cache: URL = HookActivity.directory) throws -> (Int32, Int32) {
        guard HookActivity.processID(game.session) == game.id else { throw CocoaError(.fileReadInvalidFileName) }
        let root = realpath(cache.path, nil)
        defer { free(root) }
        let paths = [root.map { String(cString: $0) }, SandboxSession(pid: game.id)?.directory]
        for path in paths.compactMap({ $0 }) {
            let dir = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard dir >= 0 else { continue }
            var info = stat()
            if fstat(dir, &info) == 0, info.st_uid == getuid(),
               fstatat(dir, game.session, &info, AT_SYMLINK_NOFOLLOW) == 0,
               info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() {
                let file = openat(dir, game.session + ".capture", O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
                if file >= 0 { return (dir, file) }
            }
            close(dir)
        }
        throw CocoaError(.fileWriteNoPermission)
    }

    private func collect(_ fd: Int32) async {
        var last = ContinuousClock.now
        var count: UInt32 = 0
        while true {
            try? await Task.sleep(for: .milliseconds(150))
            var header: (UInt64, UInt32, UInt32, UInt64) = (0, 0, 0, 0)
            guard pread(fd, &header, 24, 0) == 24 else {
                if stopping || last.duration(to: .now) > .seconds(4) { break }
                continue
            }
            let (magic, status, frames, bytes) = header
            guard magic == 0x31504143494e4d4f, frames <= 150, (32...2_000_000_000).contains(bytes) else { break }
            if frames != count { count = frames; last = .now }
            if status == 0 && last.duration(to: .now) < .seconds(15) {
                if stopping {
                    var stop: UInt64 = 1
                    _ = pwrite(fd, &stop, 8, 24)
                }
                message = String(localized: "Capturing upscaler inputs · \(frames) frames")
                continue
            }
            guard frames > 0 else {
                message = status == 2 ? String(localized: "This game’s input format or Metal command buffer is unsupported.")
                                      : String(localized: "No upscaler inputs were captured.")
                return
            }
            // If the game exited mid-capture, keep its last complete frame.
            do {
                saved = try await Task.detached(priority: .utility) { try Self.save(fd, bytes: bytes) }.value
                message = status == 1 ? String(localized: "Captured \(frames) frames")
                                      : String(localized: "Capture stopped early · \(frames) frames saved")
            } catch { message = error.localizedDescription }
            return
        }
        message = String(localized: "No capture response. Relaunch the game with the latest OmniScale.")
    }

    nonisolated static func save(_ fd: Int32, bytes: UInt64, folder: URL = InputCapture.folder) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let date = Date.now.ISO8601Format().replacingOccurrences(of: ":", with: "-")
        let url = folder.appending(path: "Capture-\(date)-\(UUID().uuidString.prefix(6)).omnicapture")
        // APFS can share the temporary file's blocks. Copy just the committed
        // prefix instead if the writer stopped partway through a frame.
        var info = stat()
        if fstat(fd, &info) == 0, info.st_size == bytes,
           fclonefileat(fd, AT_FDCWD, url.path, 0) == 0 { return url }
        let out = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard out >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(out) }
        do {
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: 1 << 20, alignment: 16)
            defer { buffer.deallocate() }
            var offset = 0
            while offset < bytes {
                let n = pread(fd, buffer, min(1 << 20, Int(bytes) - offset), off_t(offset))
                guard n > 0, write(out, buffer, n) == n else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                offset += n
            }
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
