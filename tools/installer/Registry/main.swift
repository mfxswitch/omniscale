// SPDX-License-Identifier: MIT
// A one-shot command, never setuid. Installer supplies the app name and provider
// ID at build time. The caller cannot choose a registry, program or library path.
import Darwin
import Foundation

let fm = FileManager.default
let registry = MFXSwitch.machineDirectory
let provider = MFXSwitch(support: registry, runtime: installedRuntime)
struct RegistryError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@MainActor func check(_ result: Int32) throws {
    if result < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

// Open each directory without following links. Never chmod the contents of
// provider bundles or weight files. Only the shared model directories can
// have been created by a non-root importer in the previous installation.
@MainActor func prepare(_ folder: URL, mode: mode_t, model: Bool = false) throws {
    if mkdir(folder.path, 0o755) != 0 && errno != EEXIST { throw RegistryError("Unexpected registry item: \(folder.path)") }
    let fd = open(folder.path, O_DIRECTORY | O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
    try check(fd)
    defer { close(fd) }
    var info = stat()
    try check(fstat(fd, &info))
    guard info.st_uid == geteuid() || model else { throw RegistryError("Unexpected registry item: \(folder.path)") }
    if info.st_uid != geteuid() || info.st_gid != getegid() {
        try check(fchown(fd, geteuid(), getegid()))
    }
    guard let empty = acl_init(1) else { throw RegistryError("Cannot initialize ACL") }
    defer { acl_free(UnsafeMutableRawPointer(empty)) }
    try check(acl_set_fd(fd, empty))
    try check(fchmod(fd, mode))
}

@MainActor func install() throws {
    try prepare(registry, mode: 0o755)
    try prepare(registry.appendingPathComponent("providers"), mode: 0o755)
    // nxnative copies this line at build time. Resolve the default only at game launch.
    let nxnative = registry.appendingPathComponent("nxnative")
    try prepare(nxnative, mode: 0o755)
    let env = "DYLD_INSERT_LIBRARIES=\(registry.path)/default/lib/libMFXSwitchRuntime.dylib\n"
    try Data(env.utf8).write(to: nxnative.appendingPathComponent("env.txt"), options: .atomic)

    let weights = registry.appendingPathComponent("weights")
    let store = weights.appendingPathComponent("sha256")
    try prepare(weights, mode: 0o1777)
    try prepare(store, mode: 0o1777)
    let catalog = try Data(contentsOf: installedRuntime.appendingPathComponent("Notices/fsr4_weights.json"))
    let models = try JSONDecoder().decode([String: [String: IgnoredWeight]].self, from: catalog)
    let existing = try fm.contentsOfDirectory(atPath: store.path)
    for name in Set(existing).union(models.keys) {
        guard name.utf8.count <= 255, name.wholeMatch(of: /[A-Za-z0-9_-]+(?:[.][A-Za-z0-9_-]+)*/) != nil else { continue }
        let folder = store.appendingPathComponent(name)
        var info = stat()
        if lstat(folder.path, &info) == 0 && info.st_mode & S_IFMT != S_IFDIR {
            if models[name] != nil { throw RegistryError("Invalid weight folder: \(name)") }
            continue
        }
        try prepare(folder, mode: 0o777, model: true)
    }

    // Publish an installer-owned copy for future administrator-approved actions.
    let stage = registry.appendingPathComponent("." + UUID().uuidString)
    try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[0]), to: stage)
    defer { _ = unlink(stage.path) }
    try check(chmod(stage.path, 0o755))
    try check(rename(stage.path, installedTool.path))
    try provider.registerOnInstall()
    guard provider.registration == .ours else { throw RegistryError("Provider registration is occupied") }

    // Do this last. Managed and unattended installs can keep root ownership.
    let app = installedRuntime.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    if ProcessInfo.processInfo.environment["COMMAND_LINE_INSTALL"] == nil,
       let plan = UpdateOwnership.candidate(for: app) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", plan.command]
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            FileHandle.standardError.write(Data("OmniScale updates may require administrator approval.\n".utf8))
        }
    }
}

struct IgnoredWeight: Decodable {}

@MainActor func run() throws {
    guard geteuid() == 0 else { throw RegistryError("Administrator authorization required") }
    let fd = open(installedRuntime.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
    try check(fd)
    defer { close(fd) }
    guard provider.provider.lastPathComponent == installedID else { throw RegistryError("Unexpected provider ID") }
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["install"] { try install(); return }
    guard provider.registryProtected else { throw CocoaError(.fileWriteNoPermission) }
    if args == ["unregister"] {
        try provider.unregister()
        return
    }
    guard args.count == 2, args[0] == "select" else { throw CocoaError(.fileWriteNoPermission) }
    let previous: String?
    if args[1] == "-" { previous = nil }
    else {
        guard let bytes = Data(base64Encoded: args[1]), let path = String(data: bytes, encoding: .utf8) else { throw CocoaError(.fileWriteNoPermission) }
        previous = path
    }
    guard provider.current == (previous.map(MFXSwitch.Entry.other) ?? .missing) || provider.current == .ours
    else { throw CocoaError(.fileWriteFileExists) }
    if provider.registration == .missing { try provider.register() }
    try provider.makeDefault(replacing: previous)
}

do { try run() }
catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
