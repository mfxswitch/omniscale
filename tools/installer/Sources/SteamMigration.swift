import CryptoKit
import Foundation

/// Steam's localconfig.vdf contains unrelated account settings. Keep the raw
/// value ranges so comments, escaping, whitespace and all other bytes survive.
private struct SteamOptionsFile {
    let source: String
    let ranges: [String: Range<String.Index>]
    var values: [String: String] { ranges.mapValues { String(source[$0]) } }

    init(_ data: Data) throws {
        let invalid = CocoaError(.fileReadCorruptFile)
        guard let text = String(data: data, encoding: .utf8) else { throw invalid }
        let tokens = try NSRegularExpression(pattern: #"//[^\r\n]*|"((?:\\.|[^"\\])*)"|[{}]|\S"#)
        var stack = [String]()
        var key: String?
        var found = [String: Range<String.Index>]()
        for token in tokens.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            if let value = Range(token.range(at: 1), in: text) {
                guard let field = key else {
                    key = text[value].lowercased()
                    continue
                }
                if field == "launchoptions", stack.count == 6,
                   stack.prefix(5).elementsEqual(["userlocalconfigstore", "software", "valve", "steam", "apps"]),
                   let id = stack.last, UInt32(id) != nil {
                    guard found[id] == nil else { throw invalid }
                    found[id] = value
                }
                key = nil
            } else {
                guard let range = Range(token.range, in: text) else { throw invalid }
                switch text[range].first {
                case "/": guard text[range].hasPrefix("//") else { throw invalid }
                case "{":
                    guard let field = key else { throw invalid }
                    stack.append(field)
                    key = nil
                case "}": guard key == nil, stack.popLast() != nil else { throw invalid }
                default: throw invalid
                }
            }
        }
        guard stack.isEmpty, key == nil else { throw invalid }
        source = text
        ranges = found
    }

    func replacing(_ changes: [String: String]) throws -> Data {
        var result = Data()
        var start = source.startIndex
        for (id, range) in ranges.sorted(by: { $0.value.lowerBound < $1.value.lowerBound }) {
            guard let replacement = changes[id] else { continue }
            result.append(contentsOf: source[start..<range.lowerBound].utf8)
            result.append(contentsOf: replacement.utf8)
            start = range.upperBound
        }
        result.append(contentsOf: source[start...].utf8)
        guard try SteamOptionsFile(result).values == values.merging(changes, uniquingKeysWith: { _, new in new })
        else { throw CocoaError(.fileWriteUnknown) }
        return result
    }
}

struct SteamMigration: Sendable {
    let userdata: URL
    let backups: URL
    let command: String

    struct Backup: Identifiable, Sendable {
        let account: String
        let file: URL
        let date: Date
        var id: URL { file }
    }

    struct Plan: Identifiable, Sendable {
        let account: String
        let restore: Backup?
        let changedSinceUpdate: Bool
        fileprivate let original: Data
        fileprivate let changes: [String: String]
        var id: String { account }
        var games: [String] { changes.keys.sorted() }
    }

    enum Failure: LocalizedError {
        case running, changed, nothing, changedNoMatches
        var errorDescription: String? {
            switch self {
            case .running: String(localized: "Quit Steam completely, then try again.")
            case .changed: String(localized: "Steam launch options changed. No changes were saved.")
            case .nothing: String(localized: "No matching launch options remain. Nothing was changed.")
            case .changedNoMatches: String(localized: "Steam’s configuration file has changed since the update. No launch options still match, so nothing was restored.")
            }
        }
    }

    private var fm: FileManager { .default }
    private func digest(_ data: Data) -> Data {
        Data(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined().utf8)
    }
    private var escaped: String {
        command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
    private func config(_ account: String) -> URL {
        userdata.appendingPathComponent(account + "/config/localconfig.vdf")
    }

    private func read(_ url: URL) throws -> Data {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
              url.resolvingSymlinksInPath().path == url.standardizedFileURL.path else {
            throw CocoaError(.fileReadNoPermission)
        }
        return try Data(contentsOf: url)
    }

    func scan() -> ([Plan], [Backup]) {
        let accounts = (try? fm.contentsOfDirectory(atPath: userdata.path)) ?? []
        let plans = accounts.sorted().filter { UInt32($0) != nil }.compactMap { try? plan(account: $0) }
        var saved = [Backup]()
        for account in (try? fm.contentsOfDirectory(atPath: backups.path)) ?? [] where UInt32(account) != nil {
            let folder = backups.appendingPathComponent(account)
            for file in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
            where file.pathExtension == "vdf" {
                if let date = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate {
                    saved.append(Backup(account: account, file: file, date: date))
                }
            }
        }
        return (plans, saved.sorted { $0.date > $1.date })
    }

    func plan(account: String, restore: Backup? = nil) throws -> Plan {
        guard UInt32(account) != nil, restore == nil || restore?.account == account else { throw Failure.changed }
        let data = try read(config(account))
        let changed = try restore.map { backup in
            try read(backup.file.appendingPathExtension("patched.sha256")) != digest(data)
        } ?? false
        let current = try SteamOptionsFile(data).values
        let old = try restore.map { try SteamOptionsFile(read($0.file)).values } ?? current
        var changes = [String: String]()
        // Match only the complete, VDF-escaped command emitted by FSR4Mac.
        // Never carry custom flags, shell expressions or other helpers into a restore.
        let legacy = try NSRegularExpression(pattern: #"\A\\"/(?:[^/"\\$\x60\r\n]+/)*FSR4Mac(?: Local)?\.app/Contents/Helpers/FSR4Steam\\" (?:global|full|lite) %command%\z"#)
        for (id, value) in old {
            guard legacy.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil else { continue }
            if restore == nil { changes[id] = escaped }
            else if current[id] == escaped { changes[id] = value }
        }
        guard !changes.isEmpty else { throw changed ? Failure.changedNoMatches : Failure.nothing }
        return Plan(account: account, restore: restore, changedSinceUpdate: changed, original: data, changes: changes)
    }

    func apply(_ plan: Plan, steamRunning: () -> Bool) throws {
        guard !steamRunning() else { throw Failure.running }
        let target = config(plan.account)
        // Steam writes unrelated settings on quit. Back up and patch the latest
        // file, provided the approved commands themselves are still unchanged.
        let latest = try read(target)
        let options = try SteamOptionsFile(latest)
        if latest != plan.original {
            let approved = try SteamOptionsFile(plan.original).values
            let current = options.values
            guard plan.restore == nil || plan.changedSinceUpdate,
                  plan.games.allSatisfy({ current[$0] == approved[$0] }) else { throw Failure.changed }
        }
        let result = try options.replacing(plan.changes)
        // Don't offer a restore for an update cancelled before the atomic write.
        var pending = [URL]()
        defer { for file in pending { try? fm.removeItem(at: file) } }
        if plan.restore == nil {
            let directory = backups.appendingPathComponent(plan.account)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            let file = directory.appendingPathComponent(UUID().uuidString + ".vdf")
            try latest.write(to: file, options: .withoutOverwriting)
            pending.append(file)
            let checksum = file.appendingPathExtension("patched.sha256")
            try digest(result).write(to: checksum, options: .withoutOverwriting)
            pending.append(checksum)
            guard try read(file) == latest else { throw CocoaError(.fileWriteUnknown) }
        }
        guard try read(target) == latest else { throw Failure.changed }
        guard !steamRunning() else { throw Failure.running }
        pending.removeAll()
        try result.write(to: target, options: .atomic)
    }
}
