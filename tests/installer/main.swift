// Tests for the installer app's non-UI code: make test-installer
import Darwin
import Foundation
import Sparkle

var failures = 0

@MainActor
func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if !condition {
        failures += 1
        print("FAIL line \(line): \(message)")
    }
}

do {
    func plugin(_ id: String, _ model: String) -> UpscalerPlugin {
        let json = #"{"id":"\#(id)","modelID":"\#(model)","name":"Preset E","sha256":"test"}"#
        return try! JSONDecoder().decode(UpscalerPlugin.self, from: Data(json.utf8))
    }
    let local = plugin("local.d4r.preset-e", "local.d4r.preset.e")
    let remote = plugin("io.github.d4r.preset-e", "d4r.preset.e")
    check(local.displayModelID == "d4r.preset.e" && local.displayModelID == remote.displayModelID,
          "local and online models can share a displayed ID")
    check(local.mode != remote.mode, "local and online models remain separately selectable")
    check(plugin("org.example.preset", "local.example").displayModelID == "local.example",
          "preserve the full model ID without a local folder icon")
}

func temporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("fsr4-installer-test-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func write(_ text: String, _ url: URL) {
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! text.write(to: url, atomically: true, encoding: .utf8)
}

func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

/// Runs the main run loop until `done` or the timeout.
func wait(_ seconds: Double, until done: () -> Bool) {
    let deadline = Date().addingTimeInterval(seconds)
    while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
}

let scratch = temporaryDirectory()
defer { try? FileManager.default.removeItem(at: scratch) }

// Sparkle must never get an install reply for a cancelled authorization.
do {
    let driver = AppUpdateDriver(hostBundle: .main, delegate: nil)
    var prompts = 0
    func respond(_ choice: SPUUserUpdateChoice, _ stage: SPUUserUpdateStage,
                 _ result: AppUpdateDriver.Approval, informational: Bool = false) -> SPUUserUpdateChoice {
        driver.installationChoice(choice, stage: stage, informational: informational) {
            prompts += 1
            return result
        }
    }
    check(respond(.dismiss, .notDownloaded, .cancelled) == .dismiss, "Respect dismissal")
    check(respond(.skip, .downloaded, .cancelled) == .skip, "Respect skip")
    check(respond(.install, .installing, .cancelled) == .install, "Already installing")
    check(respond(.install, .notDownloaded, .cancelled, informational: true) == .install, "Informational alert")
    check(prompts == 0, "Do not request ownership without an install decision")
    check(respond(.install, .notDownloaded, .cancelled) == .dismiss && prompts == 1, "Cancel before download")
    check(respond(.install, .downloaded, .cancelled) == .dismiss && prompts == 2, "Cancel before extraction")
    check(respond(.install, .downloaded, .ready) == .install && prompts == 3, "Explicit retry after cancellation")
    check(respond(.install, .downloaded, .failed) == .dismiss && prompts == 4, "Abort failed transfer")
    check(respond(.install, .downloaded, .failed) == .install && prompts == 4, "Normal Sparkle retry after failure")
}

// MARK: One-time Sparkle ownership migration
do {
    let path = "/Applications/OmniScale Local.app"
    var info = stat()
    info.st_mode = S_IFDIR | 0o755
    func plan(_ path: String, uid: uid_t = 501) -> UpdateOwnership? {
        UpdateOwnership.plan(path: path, info: info, uid: uid, gid: 20)
    }
    check(plan(path) != nil && plan("/Applications/OmniScale.app") != nil, "Both installer destinations")
    check(plan("/tmp/OmniScale.app") == nil && plan(path, uid: 0) == nil, "Reject external bundles and root")
    info.st_uid = 502
    check(plan(path) == nil, "Never transfer another user's app")
    info.st_uid = 0
    info.st_mode = S_IFLNK | 0o755
    check(plan(path) == nil, "Reject symlinked app")
    info.st_mode = S_IFDIR | 0o775
    check(plan(path) == nil, "Reject shared writable bundle")

    // Exercise the actual shell and AppleScript escaping on a private fixture.
    // Substitute the test owner for root and print the targets instead of chown.
    let physical = realpath(scratch.path, nil)!
    defer { free(physical) }
    let folder = URL(fileURLWithPath: String(cString: physical)).appendingPathComponent("Test App")
    write("test", folder.appendingPathComponent("Contents/test"))
    try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("link").path,
                                               withDestinationPath: scratch.path)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.appendingPathComponent("Contents").path)
    check(lstat(folder.path, &info) == 0, "Read test directory")
    info.st_uid = 0
    let command = plan(path)!.command
        .replacingOccurrences(of: path, with: folder.path)
        .replacingOccurrences(of: ":\(info.st_ino):0", with: ":\(info.st_ino):\(getuid())")
        .replacingOccurrences(of: "-user root", with: "-user \(getuid())")
        .replacingOccurrences(of: "/usr/bin/stat -f %u /dev/console", with: "/bin/echo 501")
        .replacingOccurrences(of: "/usr/sbin/chown -h 501:20", with: "/bin/echo")
    precondition(!command.contains("chown") && !command.contains("/Applications/"))
    func dryRun() -> String? {
        let escaped = UpdateOwnership(command: command).appleScriptCommand
        return NSAppleScript(source: "do shell script \"\(escaped)\"")?.executeAndReturnError(nil).stringValue
    }
    check(dryRun() == "./Contents .", "Only bundle directories in child-first order")
    try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: folder.appendingPathComponent("Contents").path)
    check(dryRun() == nil, "Reject writable descendants before making changes")
    try FileManager.default.moveItem(at: folder, to: scratch.appendingPathComponent("old"))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    check(dryRun() == nil, "Reject a replaced bundle after confirmation")
}

// MARK: Steam launch option migration
do {
    let root = scratch.resolvingSymlinksInPath().appendingPathComponent("Steam Migration")
    let migration = SteamMigration(userdata: root, backups: root.appendingPathComponent("backups"),
                                   command: #""/Applications/OmniScale Local.app/Contents/Helpers/FSR4Steam" global %command%"#)
    let file = root.appendingPathComponent("12/config/localconfig.vdf")
    let other = root.appendingPathComponent("34/config/localconfig.vdf")
    let old = #"\"/Applications/FSR4Mac.app/Contents/Helpers/FSR4Steam\" global %command%"#
    let lite = #"\"/My Apps/FSR4Mac.app/Contents/Helpers/FSR4Steam\" lite %command%"#
    let new = #"\"/Applications/OmniScale Local.app/Contents/Helpers/FSR4Steam\" global %command%"#
    func config(_ first: String, _ second: String, _ setting: String = "å") -> String {
        #"""
        "UserLocalConfigStore" {
            "LaunchOptions" "\#(old)"
            "Software" { "Valve" { "Steam" { "apps" {
                "123" { "LaunchOptions" "\#(first)" "name" "\#(setting)" }
                "456" { "launchoptions" "\#(second)" }
                "777" { "LaunchOptions" "\#(old) -custom" }
                "888" { "LaunchOptions" "env X=1 \#(old)" }
                // "111" { "LaunchOptions" "\#(old)" }
                "999" { "LaunchOptions" "\#(new)" }
            } } } }
        }
        """#.replacingOccurrences(of: "\n", with: "\r\n")
    }
    let before = config(old, lite)
    write(before, file)
    write(before, other)
    let (plans, backups) = migration.scan()
    check(plans.map(\.id) == ["12","34"] && backups.isEmpty, "detect both Steam accounts")
    let plan = try migration.plan(account: "12")
    check(plan.games == ["123", "456"], "only generated native options")
    do {
        try migration.apply(plan) { true }
        check(false, "Steam running")
    } catch SteamMigration.Failure.running {}
    write(config(old, "-custom"), file)
    do {
        try migration.apply(plan) { false }
        check(false, "stale Steam preview")
    } catch SteamMigration.Failure.changed {}
    check(migration.scan().1.isEmpty, "no backup before approval of current settings")
    let onQuit = config(old, lite, "updated on quit")
    write(onQuit, file)
    try migration.apply(plan) { false }
    let saved = migration.scan().1
    check(saved.count == 1, "one backup")
    let backup = saved[0]
    check(try Data(contentsOf: backup.file) == Data(onQuit.utf8), "back up latest settings after Steam quits")
    check(try Data(contentsOf: other) == Data(before.utf8), "other Steam account untouched")
    check(try Data(contentsOf: file) == Data(config(new, new, "updated on quit").utf8), "preserve Steam quit changes")
    check(migration.scan().0.map(\.id) == ["34"], "idempotent migration")
    check(try !migration.plan(account: "12", restore: backup).changedSinceUpdate, "no warning immediately after patch")
    write(config(new, new, "later"), file)
    check(try migration.plan(account: "12", restore: backup).changedSinceUpdate, "warn even for unrelated Steam changes")
    write(config(new, "-custom", "later"), file)
    let undo = try migration.plan(account: "12", restore: backup)
    check(undo.games == ["123"], "skip customized commands on restore")
    try migration.apply(undo) { false }
    check(try Data(contentsOf: file) == Data(config(old, "-custom", "later").utf8), "selective restore")
    do {
        _ = try migration.plan(account: "12", restore: backup)
        check(false, "warn when no migrated commands remain")
    } catch SteamMigration.Failure.changedNoMatches {}
    write(before + "}", file)
    check(migration.scan().0.map(\.id) == ["34"], "reject broken VDF")
    write(before, file)
    var checks = 0
    do {
        try migration.apply(plan) { checks += 1; return checks == 2 }
        check(false, "Steam restarted during backup")
    } catch SteamMigration.Failure.running {}
    check(try Data(contentsOf: file) == Data(before.utf8), "recheck before replacing Steam config")
    check(migration.scan().1.count == 1, "no extra backup offered for cancelled update")
} catch { check(false, "Steam migration: \(error)") }

// MARK: cxbottle.conf parsing

do {
    let text = """
    [EnvironmentVariables]
    ;; "FSR4_PROFILE" = "commented"
      "D3DMETAL_FRAMEWORK_PATH" = "/Users/me/Application Support/x/D3DMetal"
    "FSR4_PROFILE" = "lossy"
    "FSR4_PROFILE" = "exact-fast"
    "WINEDLLOVERRIDES" = "a=b;c=n"
    "Broken" = unquoted
    """
    let values = Bottles.values(in: text)
    check(values["D3DMETAL_FRAMEWORK_PATH"] == "/Users/me/Application Support/x/D3DMetal", "path with spaces")
    check(values["FSR4_PROFILE"] == "exact-fast", "last occurrence wins")
    check(values["WINEDLLOVERRIDES"] == "a=b;c=n", "value containing '='")
    check(values["Broken"] == nil, "unquoted value is ignored")
    check(values.count == 3, "commented key is ignored: \(values)")
}

do {
    let bottles = scratch.appendingPathComponent("Bottles")
    write("\"FSR4_PANEL\" = \"0\"\n", bottles.appendingPathComponent("steam/cxbottle.conf"))
    write("""
    ;; fsr4-mac
    "D3DMETAL_FRAMEWORK_PATH" = "/x/D3DMetal"
    "FSR4_ROOT" = "/x"
    "FSR4_PROFILE" = "exact-fast"
    "FSR4_PANEL" = "1"
    """, bottles.appendingPathComponent("Игры/cxbottle.conf"))
    write("not a bottle", bottles.appendingPathComponent("Other/readme.txt"))
    let list = Bottles.list(in: bottles)
    check(Set(list.map(\.name)) == ["steam", "Игры"], "folders without cxbottle.conf skipped: \(list.map(\.name))")
    check(list.map(\.name) == list.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }, "sorted")
    let steam = list.first { $0.name == "steam" }
    check(steam?.installed == false && steam?.usesMFXSwitch == false, "plain bottle")
    let games = list.first { $0.name == "Игры" }
    check(games?.installed == true && games?.usesMFXSwitch == false,
          "installed bottle: \(String(describing: games))")
    let modern = scratch.appendingPathComponent("Modern/cxbottle.conf")
    write("""
    "FSR4_FRAMEWORK" = "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver/lib64/apple_gptk/external/D3DMetal.framework/Versions/A/D3DMetal"
    "FSR4_ROOT" = "/x"
    "FSR4_PROFILE" = "int8-lite"
    """, modern)
    check(Bottles.bottle(conf: modern)?.installed == true, "CrossOver 26 FSR4_FRAMEWORK marks installed")
    check(Bottles.bottle(conf: bottles.appendingPathComponent("steam/cxbottle.conf"))?.installed == false,
          "plain bottle stays not installed")
}

do {
    let folder = scratch.appendingPathComponent("Runtime check")
    let binary = folder.appendingPathComponent("D3DMetal")
    let hook = folder.appendingPathComponent("libMFXSwitchRuntimeOptIn.dylib")
    let bundled = folder.appendingPathComponent("bundled.dylib")
    write("machine-wide", bundled)
    write("@loader_path/libMFXSwitchRuntimeOptIn.dylib", binary)
    for key in ["MFXSWITCH_FRAMEWORK", "D3DMETAL_FRAMEWORK_PATH"] {
        let values = [key: binary.path, "D3DM_ENABLE_METALFX": "1"]
        write("per-user", hook)
        check(!Bottles.runtimeMatches(values, bundled: bundled), "old CrossOver registry loader needs update")
        write("machine-wide", hook)
        check(Bottles.runtimeMatches(values, bundled: bundled), "current CrossOver loader")
    }
    write("original", binary)
    check(!Bottles.runtimeMatches(["MFXSWITCH_FRAMEWORK": binary.path, "D3DM_ENABLE_METALFX": "1"], bundled: bundled),
          "CrossOver replaced the patched framework")
}

// CrossOver Preview ships a universal framework alongside the older Intel one.
do {
    let installer = BottleInstaller(tools: scratch, intelAvailable: false) { _ in }
    let intel: UInt32 = 0x01000007, arm: UInt32 = 0x0100000c
    func slice(_ cpu: UInt32) -> Data {
        var bytes = Data(count: 512)
        func put(_ offset: Int, _ word: UInt32) {
            withUnsafeBytes(of: word.littleEndian) { bytes.replaceSubrange(offset..<(offset+4), with: $0) }
        }
        put(0, 0xfeedfacf); put(4, cpu); put(16, 1); put(20, 152)
        put(32, 0x19); put(36, 152); put(96, 1)
        bytes.replaceSubrange(104..<110, with: "__text".utf8)
        put(152, 256)
        return bytes
    }
    let header: [UInt32] = [0xcafebabe, 2, intel, 3, 512, 512, 9, arm, 0, 1024, 512, 9]
    var fat = Data(count: 512)
    header.map(\.bigEndian).withUnsafeBytes { fat.replaceSubrange(0..<48, with: $0) }
    fat.append(slice(intel))
    fat.append(slice(arm))
    let patched = try installer.patchedFramework(fat)
    let thin = try installer.patchedFramework(slice(intel))
    check(patched.count == fat.count && patched.prefix(512) == fat.prefix(512), "preserve universal header")
    check(patched[512..<1024] == thin, "Intel slice matches standalone patch")
    check(patched[1024...].range(of: Data("@loader_path/libMFXSwitchRuntimeOptIn.dylib".utf8)) != nil,
          "Preview arm64 runtime")
    for offset in [36, 40, 1024 + 4, 1024 + 184] {
        var bad = fat
        bad[offset] = 1
        check((try? installer.patchedFramework(bad)) == nil, "reject invalid Preview slice at \(offset)")
    }
    check((try? installer.patchedFramework(patched)) == nil, "reject duplicate patch")
}

// MARK: External bottle discovery (issue #11)

do {
    let base = scratch.appendingPathComponent("config/Bottles")
    let external = scratch.appendingPathComponent("External SSD/My Bottles")
    let other = scratch.appendingPathComponent("Other Bottles")
    let app = scratch.appendingPathComponent("Custom CrossOver.app")
    let userConfig = base.deletingLastPathComponent().appendingPathComponent("CrossOver.conf")
    write("[CrossOver]\n\"BottlePath\" = \"\(external.path)\"\n",
          app.appendingPathComponent("Contents/SharedSupport/CrossOver/etc/CrossOver.conf"))
    write("", external.appendingPathComponent("Steam/cxbottle.conf"))
    write("", other.appendingPathComponent("Steam/cxbottle.conf"))
    check(Bottles.searchDirectories(base: base, apps: [app], environment: [:]).map(\.path) == [external.path], "app-config external root")
    write("[Other]\n\"BottlePath\" = \"/ignored\"\n[CrossOver]\n;\"BottlePath\" = \"/ignored\"\n\"BottlePath\" = \"${TEST_ROOT}\" ; SSD\n", userConfig)
    check(Bottles.searchDirectories(base: base, apps: [app], environment: ["TEST_ROOT": other.path]).map(\.path) == [other.path], "user overrides app, expands path, ignores comments/other sections")
    check(Bottles.searchDirectories(base: base, apps: [app], environment: ["CX_BOTTLE_PATH": external.path]).map(\.path) == [external.path], "environment overrides BottlePath")
    write("[CrossOver]\n\"BottlePath\" = \"\"\n", userConfig)
    check(Bottles.searchDirectories(base: base, apps: [app], environment: [:]).map(\.path) == [base.path], "empty config restores default root")
    let roots = Bottles.searchDirectories(base: base, apps: [], environment: ["CX_BOTTLE_PATH": "\(external.path):\(other.path):\(external.path)"])
    check(roots.map(\.path) == [external.path, other.path], "multiple search roots deduplicated")
    let list = Bottles.list(in: roots)
    check(list.count == 2 && Set(list.map(\.id)).count == 2, "same bottle name has distinct config IDs")
    try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    try! FileManager.default.createSymbolicLink(at: base.appendingPathComponent("Steam"), withDestinationURL: external.appendingPathComponent("Steam"))
    check(Bottles.list(in: [base, external]).count == 1, "external symlink is listed once")
}

do {
    let original = "[EnvironmentVariables]\r\n\"MFXSWITCH_ENABLED\" = \"0\"\r\n\"D3DM_ENABLE_METALFX\" = \"0\"\r\n[Other]\r\n\"FSR4_PANEL\" = \"0\"\r\n"
    let settings = ["MFXSWITCH_FRAMEWORK": "/tmp/\"Game\"\\Test", "MFXSWITCH_ENABLED": "1"]
    let installed = Bottles.updating(original, with: settings)
    check(Bottles.values(in: installed)["MFXSWITCH_FRAMEWORK"] == settings["MFXSWITCH_FRAMEWORK"], "escaped framework")
    check(Bottles.values(in: installed)["D3DM_ENABLE_METALFX"] == "1", "MetalFX enabled")
    check(Bottles.updating(installed, with: settings) == installed, "idempotent bottle update")
    check(Bottles.updating(installed, with: [:]) == original, "restore user fields")
    let stale = "[EnvironmentVariables]\n\"FSR4_PROFILE\" = \"lossy\"\n\"FSR4_PANEL\" = \"1\"\n"
    let migrated = Bottles.values(in: Bottles.updating(stale, with: settings))
    check(migrated["FSR4_PROFILE"] == nil && migrated["FSR4_PANEL"] == nil, "remove stale settings")
}

// MARK: Step names and requirements

check(InstallerModel.describe("codesign -f -s - /x/dist/crossover/D3DMetal.framework/Versions/A/D3DMetal") != nil, "D3DMetal step")
check(InstallerModel.describe("/x/CrossOver/dlopen_test D3DMetal --require-runtime") != nil, "live test step")
check(InstallerModel.describe("unrelated") == nil, "unknown command has no step")

do {
    let fm = FileManager.default
    let directory = scratch.appendingPathComponent("read-only/Versions/A")
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    try FrameworkAccessError.check(directory)
    let denied = NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))
    for failure in [CocoaError(.fileWriteNoPermission) as NSError, CocoaError(.fileReadNoPermission) as NSError,
                    denied, NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                                    userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))])] {
        do {
            try FrameworkAccessError.withGuidance(in: directory) { throw failure }
            check(false, "framework write failure ignored")
        } catch let denial as FrameworkAccessError {
            check(denial.directory == directory, "late permission error shows App Management guidance")
        }
    }
    do {
        try FrameworkAccessError.withGuidance(in: directory) { throw CocoaError(.fileWriteOutOfSpace) }
        check(false, "framework disk error ignored")
    } catch let error as CocoaError {
        check(error.code == .fileWriteOutOfSpace, "disk error preserved")
    }
    let files = try fm.contentsOfDirectory(atPath: directory.path)
    check(files.isEmpty, "framework permission check leaves no files")
    if geteuid() != 0 {
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }
        do {
            try FrameworkAccessError.check(directory)
            check(false, "read-only framework accepted")
        } catch let denial as FrameworkAccessError {
            check(denial.directory == directory && denial.localizedDescription.contains("App Management"), "actionable framework error")
        }
    }
}

// MARK: Finding CrossOver (issue #9: renamed copies in ~/Applications)

do {
    let system = scratch.appendingPathComponent("apps/system")
    let home = scratch.appendingPathComponent("apps/home")
    try! FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
    let patched = home.appendingPathComponent("CrossOver_patched.app")
    let dated = home.appendingPathComponent("CrossOver Preview-20261006.app")
    let nested = home.appendingPathComponent("Games/CrossOver.app")
    for app in [patched, dated, nested] {
        try! FileManager.default.createDirectory(at: app.appendingPathComponent(SystemCheck.crossoverMarker),
                                                 withIntermediateDirectories: true)
    }
    write("", home.appendingPathComponent("CrossOver/Game.app/Contents/Info.plist"))   // bottle launcher
    write("", home.appendingPathComponent("Steam.app/Contents/Info.plist"))
    try! FileManager.default.createDirectory(at: dated.appendingPathComponent(SystemCheck.d3dmetalPaths[0]),
                                             withIntermediateDirectories: true)
    try! FileManager.default.createDirectory(at: nested.appendingPathComponent(SystemCheck.d3dmetalPaths[1]),
                                             withIntermediateDirectories: true)
    let apps = SystemCheck.crossoverApps(in: [system, home])
    check(apps.map(\.lastPathComponent) == ["CrossOver Preview-20261006.app", "CrossOver_patched.app", "CrossOver.app"],
          "renamed copies found, launchers skipped: \(apps.map(\.path))")
    check(SystemCheck.d3dmetal(in: dated)?.path.hasSuffix("apple_gptk/external/D3DMetal.framework") == true, "GPTK 1 path")
    check(SystemCheck.d3dmetal(in: dated)?.path.contains("CrossOver/lib64/") == true, "CrossOver 26 lib64 path")
    check(SystemCheck.d3dmetal(in: nested)?.path.hasSuffix("apple_gptk3/external/D3DMetal.framework") == true, "GPTK 3 path")
    check(SystemCheck.d3dmetal(in: patched) == nil, "no D3DMetal")
    check(SystemCheck.d3dmetalPaths.count == 4, "lib64 and lib paths")
    let legacy = scratch.appendingPathComponent("apps/legacy/CrossOver_legacy.app")
    try! FileManager.default.createDirectory(at: legacy.appendingPathComponent(SystemCheck.crossoverMarker),
                                             withIntermediateDirectories: true)
    try! FileManager.default.createDirectory(at: legacy.appendingPathComponent(SystemCheck.d3dmetalPaths[2]),
                                             withIntermediateDirectories: true)
    check(SystemCheck.d3dmetal(in: legacy)?.path.contains("CrossOver/lib/") == true, "CrossOver 24/25 lib path")
    let standard = system.appendingPathComponent("CrossOver.app")
    try! FileManager.default.createDirectory(at: standard.appendingPathComponent(SystemCheck.crossoverMarker),
                                             withIntermediateDirectories: true)
    check(SystemCheck.crossoverApps(in: [system, home]).first?.path == standard.path, "standard name in /Applications first")
}

// MARK: Test-only CrossOver override (keeps the E2E run off /Applications)

do {
    let clone = scratch.appendingPathComponent("clone/CrossOver.app")
    try! FileManager.default.createDirectory(at: clone.appendingPathComponent(SystemCheck.crossoverMarker),
                                             withIntermediateDirectories: true)
    // Restore the inherited value: the E2E block below uses the same variable.
    let previous = ProcessInfo.processInfo.environment[SystemCheck.crossoverOverrideVariable]
    setenv(SystemCheck.crossoverOverrideVariable, clone.path, 1)
    defer {
        if let previous {
            setenv(SystemCheck.crossoverOverrideVariable, previous, 1)
        } else {
            unsetenv(SystemCheck.crossoverOverrideVariable)
        }
    }
    check(SystemCheck.crossoverOverride?.path == clone.path, "FSR4_INSTALLER_CROSSOVER selects a copy")
    check(SystemCheck.crossoverApps.map(\.path) == [clone.path], "test discovery is exclusive")
    check(!SystemCheck.checkCrossOver().ok, "incomplete test framework must not select a real app")
    setenv(SystemCheck.crossoverOverrideVariable, scratch.appendingPathComponent("missing.app").path, 1)
    check(SystemCheck.crossoverApps.isEmpty && !SystemCheck.checkCrossOver().ok, "invalid override fails closed")
}

do {
    let variable = "FSR4_INSTALLER_BOTTLES"
    let original = ProcessInfo.processInfo.environment[variable]
    defer {
        if let original { setenv(variable, original, 1) } else { unsetenv(variable) }
    }
    let directory = scratch.appendingPathComponent("install-check")
    let conf = directory.appendingPathComponent("Test/cxbottle.conf")
    write("[EnvironmentVariables]", conf)
    setenv(variable, directory.path, 1)
    let payload = BundledPayload(version: "test", tools: scratch)
    let discovery = InstallerModel(payload: payload) {
        [Requirement(kind: .crossover, title: "Missing", ok: false, detail: "Unavailable")]
    }
    discovery.refresh()
    wait(10) { !discovery.checking }
    check(discovery.requirements.isEmpty && discovery.canInstall, "discovery must not run install checks")
    discovery.install()
    wait(10) { !discovery.busy }
    check(discovery.requirements.first?.kind == .crossover && !discovery.requirementsMet,
          "show missing CrossOver only after Install")
    check(discovery.log.isEmpty && discovery.canInstall, "failed prerequisite blocks changes and permits retry")
}

let requirements = SystemCheck.bottleRequirements()
check(requirements.map(\.kind) == [.crossover], "requirement order")
for requirement in requirements {
    print("  \(requirement.ok ? "ok  " : "todo") \(requirement.title): \(requirement.detail)")
    check(requirement.ok || requirement.fix != nil,
          "\(requirement.title) offers a fix")
    if requirement.kind == .crossover {
        check(requirement.ok == (requirement.location.map { SystemCheck.d3dmetal(in: $0) != nil } ?? false),
              "CrossOver location: \(String(describing: requirement.location))")
    }
}
print("  chip: \(Chip.name), neural accelerators: \(Chip.hasNeuralAccelerators)")

// MARK: Signing preflight
do {
    let dyld = GameSigning.dyld, library = GameSigning.libraries
    check(GameSigning.evaluate(flags: [], entitlements: [:]) == .ordinary, "ordinary executable")
    check(GameSigning.evaluate(flags: .runtime, entitlements: [:]) ==
          .blocked(hardened: true, missing: [dyld, library]), "hardened without exceptions")
    check(GameSigning.evaluate(flags: .runtime, entitlements: [dyld: true]) ==
          .blocked(hardened: true, missing: [library]), "missing library validation exception")
    check(GameSigning.evaluate(flags: .runtime, entitlements: [dyld: false, library: true]) ==
          .blocked(hardened: true, missing: [dyld]), "disabled DYLD exception")
    check(GameSigning.evaluate(flags: .runtime, entitlements: [dyld: true, library: true]) ==
          .hardenedWithExceptions, "Steam-compatible hardened game")
    check(GameSigning.evaluate(flags: .libraryValidation, entitlements: [:]) ==
          .blocked(hardened: false, missing: [library]), "explicit library validation")
    check(GameSigning.inspect(scratch.appendingPathComponent("missing")) == .unknown, "unknown signature")
}

// MARK: Native discovery and launch settings
do {
    let apps = scratch.appendingPathComponent("Applications")
    let game = apps.appendingPathComponent("Store Game.app")
    let noSteam = scratch.appendingPathComponent("no-steam")
    func scan() -> [NativeGame] { NativeGames.scan(roots: [apps], steamRoot: noSteam) }
    func install(_ executable: String, category: String) throws {
        let contents = game.appendingPathComponent("Contents")
        let bin = contents.appendingPathComponent("MacOS")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "org.example.StoreGame", "CFBundlePackageType": "APPL",
                    "CFBundleExecutable": executable, "LSApplicationCategoryType": category]
        try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: bin.appendingPathComponent(executable))
    }
    try install("Placeholder", category: "public.app-category.utilities")
    check(scan().isEmpty, "ignore a placeholder before installation finishes")
    try FileManager.default.removeItem(at: game)
    try install("Game", category: "public.app-category.games")
    write("MTLFXTemporalScalerDescriptor", game.appendingPathComponent("Contents/Frameworks/Renderer.dylib"))
    let refreshed = scan()
    check(refreshed.count == 1 && refreshed.first?.suggested == true &&
          refreshed.first?.executable.lastPathComponent == "Game", "refresh detects a game replacing a placeholder at the same path")
}

do {
    let steam = scratch.appendingPathComponent("client/steamapps")
    let other = scratch.appendingPathComponent("External Library")
    let apps = other.appendingPathComponent("steamapps/common/Example")
    let game = apps.appendingPathComponent("Example Game.app")
    write(#""libraryfolders" { "1" { "path" "\#(other.path)" } }"#, steam.appendingPathComponent("libraryfolders.vdf"))
    write(#""AppState" { "installdir" "Example" }"#, other.appendingPathComponent("steamapps/appmanifest_123.acf"))
    write(#""installdir" "../Example""#, other.appendingPathComponent("steamapps/appmanifest_456.acf"))
    write("""
    <?xml version="1.0" encoding="UTF-8"?>
    <plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>Example</string>
    <key>CFBundleIdentifier</key><string>com.example.Game</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    </dict></plist>
    """, game.appendingPathComponent("Contents/Info.plist"))
    let exe = game.appendingPathComponent("Contents/MacOS/Example")
    try! FileManager.default.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: exe)
    write("newSpatialScalerWithDevice:", game.appendingPathComponent("Contents/Frameworks/Renderer.dylib"))
    write(#""installdir" "Windows Game""#, other.appendingPathComponent("steamapps/appmanifest_789.acf"))
    write("MTLFXTemporalScalerDescriptor", other.appendingPathComponent("steamapps/common/Windows Game/Game.exe"))
    check(!NativeGames.steamApps(steam).values.contains("789"), "skip Windows-only Steam games")
    let spatial = NativeGames.scan(roots: [apps], steamRoot: steam)
    check(spatial.count == 1 && spatial.first?.steamID == "123", "secondary Steam library, duplicate roots and traversal")
    check(spatial.first?.suggested == false, "spatial alone should not be suggested")
    write("newTemporalScalerWithDevice:compiler:", game.appendingPathComponent("Contents/Frameworks/Renderer.dylib"))
    let noSteam = scratch.appendingPathComponent("no-steam")
    let fromFolder = NativeGames.scan(roots: [], steamRoot: noSteam, folders: [apps.path, apps.deletingLastPathComponent().path])
    check(fromFolder.count == 1 && fromFolder.first?.suggested == true, "overlapping folders detect uncategorized MetalFX game once")
    check(NativeGames.scan(roots: [], steamRoot: noSteam).isEmpty, "forgetting folders stops discovery")
    let matches = NativeGames.scan(roots: [apps], steamRoot: steam, added: [game.path])
    check(matches.count == 1 && matches.first?.temporal == true, "detect renderer in embedded framework")
    check(NativeGames.notProtonGames(steam).isEmpty, "no games configured for NotProton")
    check(NotProtonPlugin.installationSupported(version: "1.3.0", steam: steam), "offer installation before mapping games")
    check(!NotProtonPlugin.installationSupported(version: nil, steam: steam), "no NotProton installation")
    let standaloneRunner = scratch.appendingPathComponent("client/compatibilitytools.d/notproton-26.3/run")
    write("NOTPROTON_PLUGIN_LIBS", standaloneRunner)
    check(NotProtonPlugin.installationSupported(version: nil, steam: steam), "detect plugin-capable runner without games")
    let config = scratch.appendingPathComponent("client/config/config.vdf")
    write(#""Steam" { "CompatToolMapping" { "123" { "name" "notproton" "priority" "250" } } }"#, config)
    let mapped = NativeGames.notProtonGames(steam)
    check(mapped.count == 1 && mapped.first?.launchURL?.absoluteString == "steam://rungameid/123",
          "NotProton games use the Steam client")
    write(#""CompatToolMapping" { "789" { "name" "notproton_fex" } "123" { "name" "other" } }"#, config)
    check(NativeGames.notProtonGames(steam).map(\.id) == ["789"], "include Windows NotProton only")
    write(#""CompatToolMapping" { "789" { "name" "notproton-26.3" } "123" { "name" "notprotonother" } }"#, config)
    let plugins = other.appendingPathComponent("steamapps/common/Windows Game/Plugins/NVIDIA/Win64")
    write("FG", plugins.appendingPathComponent("nvngx_dlssg.dll"))
    write("RR", plugins.appendingPathComponent("nvngx_dlssd.dll"))
    check(NativeGames.notProtonGames(steam).first?.dlssDetected == false, "frame generation and RR alone do not confirm DLSS SR")
    write("SR", plugins.appendingPathComponent("NVNGX_DLSS.DLL"))
    let runner = steam.deletingLastPathComponent().appendingPathComponent("compatibilitytools.d/notproton-26.3/run")
    write("np_mfxswitch() { echo libMFXSwitchRuntime.dylib; }", runner)
    let versioned = NativeGames.notProtonGames(steam)
    check(versioned.first?.ready(supported: true, state: .absent) == false, "runner markers cannot bypass plugin setup")
    check(versioned.first?.ready(supported: true, state: .repair) == false, "legacy plugin takes precedence")
    check(versioned.first?.dlssDetected == true, "detect nested DLSS Super Resolution DLL case insensitively")
    check(NativeGames.notProtonGames(steam, scanForDLSS: false).first?.dlssDetected == false, "launch validation skips DLL scan")
    check(versioned.count == 1 && versioned.first?.launchURL?.absoluteString == "steam://rungameid/789",
          "recognize versioned NotProton without matching unrelated tools")

    func vdfString(_ key: String, _ value: String) -> Data {
        Data([0x01]) + Data(key.utf8) + Data([0]) + Data(value.utf8) + Data([0])
    }
    func vdfInt32(_ key: String, _ value: Int32) -> Data {
        var le = value.littleEndian
        return Data([0x02]) + Data(key.utf8) + Data([0]) + withUnsafeBytes(of: &le) { Data($0) }
    }
    func vdfMap(_ key: String, _ body: Data) -> Data {
        Data([0x00]) + Data(key.utf8) + Data([0]) + body + Data([0x08])
    }
    let shortcutGame = scratch.appendingPathComponent("Shortcuts/Black Myth - Wukong")
    let shortcutExe = shortcutGame.appendingPathComponent("b1.exe")
    let shortcutNamed = scratch.appendingPathComponent("Shortcuts/Named/Custom Game.exe")
    write("pe", shortcutExe)
    write("pe", shortcutNamed)
    write("SR", shortcutGame.appendingPathComponent("Engine/Plugins/DLSS/nvngx_dlss.dll"))
    let shortcutsFile = scratch.appendingPathComponent("client/userdata/635386469/config/shortcuts.vdf")
    try FileManager.default.createDirectory(at: shortcutsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    let entry0 = vdfInt32("appid", -761378354) +
        vdfString("AppName", "") +
        vdfString("Exe", "\"\(shortcutExe.path)\"") +
        vdfString("StartDir", shortcutGame.path) +
        vdfString("LaunchOptions", "%command% -dx12") +
        vdfMap("tags", vdfString("0", "favorite"))
    let entry1 = vdfInt32("appid", 100) +
        vdfString("AppName", "Unmapped Game") +
        vdfString("Exe", "\"\(shortcutExe.path)\"") +
        vdfString("StartDir", shortcutGame.path)
    let entry2 = vdfInt32("appid", -1000) +
        vdfString("AppName", "Custom Game") +
        vdfString("Exe", "\"\(shortcutNamed.path)\" -dx12") +
        vdfString("StartDir", shortcutGame.path)
    let entryMissing = vdfInt32("appid", -2000) +
        vdfString("AppName", "Missing Exe") +
        vdfString("Exe", "\"\(shortcutGame.appendingPathComponent("missing.exe").path)\"") +
        vdfString("StartDir", shortcutGame.path)
    let shortcutBlob = vdfMap("shortcuts",
                              vdfMap("0", entry0) + vdfMap("1", entry1) + vdfMap("2", entry2) + vdfMap("3", entryMissing))
    try shortcutBlob.write(to: shortcutsFile)
    let shortcutID = String(UInt32(bitPattern: -761378354))
    let namedID = String(UInt32(bitPattern: -1000))
    write(#""CompatToolMapping" { "\#(shortcutID)" { "name" "notproton-26.3" } "\#(namedID)" { "name" "notproton-26.3" } "100" { "name" "other" } }"#, config)
    let secondAccount = scratch.appendingPathComponent("client/userdata/123/config/shortcuts.vdf")
    try FileManager.default.createDirectory(at: secondAccount.deletingLastPathComponent(), withIntermediateDirectories: true)
    try shortcutBlob.write(to: secondAccount)
    let foundShortcuts = NativeGames.notProtonGames(steam)
    check(foundShortcuts.map(\.id) == [shortcutID, namedID], "discover non-Steam shortcuts mapped to NotProton: \(foundShortcuts)")
    check(foundShortcuts.first?.name == "b1" && foundShortcuts.first?.isShortcut == true &&
          foundShortcuts.first?.dlssDetected == true &&
          foundShortcuts.first?.launchURL?.absoluteString == "steam://rungameid/\((UInt64(UInt32(bitPattern: -761378354)) << 32) | 0x0200_0000)",
          "shortcut metadata, DLSS scan, and 64-bit launch URL")
    check(foundShortcuts.last?.name == "Custom Game" &&
          foundShortcuts.last?.installation.path == shortcutNamed.deletingLastPathComponent().standardizedFileURL.path &&
          foundShortcuts.last?.dlssDetected == false,
          "unquote executable args and ignore an unrelated working directory")
    check(NativeGames.notProtonGames(steam, scanForDLSS: false).first?.dlssDetected == false,
          "shortcut launch check skips DLSS scan")
    try FileManager.default.removeItem(at: secondAccount)
    try Data([0x00, 0x73, 0x68]).write(to: shortcutsFile)
    check(NativeGames.notProtonGames(steam).isEmpty, "ignore incomplete shortcut records")
    write(#""CompatToolMapping" { "789" { "name" "notproton-26.3" } }"#, config)
    check(NativeGames.notProtonGames(steam).map(\.id) == ["789"], "ignore truncated shortcuts.vdf safely")
    try FileManager.default.removeItem(at: shortcutsFile)

    write(#""CompatToolMapping" { "123" { "name" "notproton" } }"#, config)
    check(!NativeGames.isNative("123", tools: NativeGames.compatibilityTools(steam)), "detect per-game tool override after scan")
    check(NativeGames.scan(roots: [apps], steamRoot: steam, added: [game.path], folders: [apps.path]).isEmpty,
          "hide mapped Steam games even if a native app remains or was manually added")
    write(#""CompatToolMapping" { "123" { "name" "np-native" } }"#, config)
    let native = NativeGames.scan(roots: [], steamRoot: steam)
    check(native.count == 1 && native.first?.suggested == true &&
          NativeGames.notProtonGames(steam).isEmpty, "np-native keeps the Mac game")
    write(#""Steam" { "CompatToolMapping" { "123" { "name" "" } "456" { "name" "other" } } "123" { "name" "Example" } }"#, config)
    check(NativeGames.scan(roots: [], steamRoot: steam).count == 1, "cleared override restores native actions")
    write(#""Steam" { "CompatToolMapping" {"#, config)
    check(NativeGames.scan(roots: [], steamRoot: steam).isEmpty, "skip Steam games during incomplete config writes")
    let launch = NativeLaunch(contents: scratch.appendingPathComponent("FSR 4.app/Contents"))
    check(!launch.ready, "missing launcher runtime")
    write("runtime", launch.runtime)
    check(launch.ready, "launcher needs no private runtime or registered provider")
    let resolved = launch.runtime.resolvingSymlinksInPath().path
    let direct = launch.environment(["SteamAppId": "42"], steamID: spatial.first?.steamID)
    check(direct["SteamAppId"] == "123" && direct["SteamGameId"] == "123" &&
          direct["DYLD_INSERT_LIBRARIES"] == resolved, "direct native Steam launch")
    let libraries = [launch.runtime.path,
                     launch.contents.appendingPathComponent("Frameworks/libMFXSwitchHost.dylib").path,
                     launch.contents.appendingPathComponent("Frameworks/libMFXSwitch.dylib").path,
                     launch.contents.appendingPathComponent("Resources/NativeRuntime/libfsr4hook.dylib").path,
                     "overlay.dylib", "/another/libMFXSwitchRuntime.dylib"]
    let settings = launch.environment(["DYLD_INSERT_LIBRARIES": libraries.joined(separator: ":"),
                                       "SteamAppId": "123", "FSR4_BUILD_DIR": "old", "FSR4_PROFILE": "lossy"])
    check(!settings.keys.contains { $0.hasPrefix("FSR4_") }, "provider manages its own settings")
    check(settings["SteamAppId"] == "123" && settings["DYLD_INSERT_LIBRARIES"] ==
          resolved + ":overlay.dylib:/another/libMFXSwitchRuntime.dylib", "preserve unrelated runtimes and overlay")
    let pluginPath = NotProtonPlugin(home: scratch, source: launch.runtime).runtime.path
    let wrapped = launch.environment(["HOME": scratch.path,
                                      "STEAM_DYLD_INSERT_LIBRARIES": "overlay.dylib:" + resolved,
                                      "NOTPROTON_PLUGIN_LIBS": "first:" + pluginPath + ":last"],
                                     notProtonNative: true)
    check(wrapped["STEAM_DYLD_INSERT_LIBRARIES"] == resolved + ":overlay.dylib" &&
          wrapped["DYLD_INSERT_LIBRARIES"] == nil && wrapped["NOTPROTON_PLUGIN_LIBS"] == "first:last",
          "np-native receives the runtime once alongside the overlay and other plugins")
    try FileManager.default.removeItem(at: launch.runtime)
    try FileManager.default.createSymbolicLink(at: launch.runtime, withDestinationURL: config)
    check(!launch.ready && launch.environment([:])["DYLD_INSERT_LIBRARIES"] == nil, "skip runtime outside the bundle")
    check(launch.steamOptions == "\"" + launch.helper.path + "\" global %command%", "quoted Steam launch option")
}

// MARK: NotProton plugin lifecycle
do {
    let home = scratch.appendingPathComponent("Fake Home")
    let source = scratch.appendingPathComponent("Manager.app/Contents/Frameworks/libMFXSwitchRuntime.dylib")
    write("runtime", source)
    let full = NotProtonPlugin(home: home, source: source)
    let copy = home.appendingPathComponent("Library/Application Support/notproton/libMFXSwitchRuntime.dylib")
    let registered = home.appendingPathComponent("Library/Application Support/MFXSwitch/default/lib/libMFXSwitchRuntime.dylib")
    check(!NotProtonPlugin.supportsPlugins("1.0.0") && NotProtonPlugin.supportsPlugins("1.3.0"), "plugin version gate")
    check(full.state == .absent, "fresh home")
    try full.install()
    let config = try String(contentsOf: full.config, encoding: .utf8)
    let paths = config.components(separatedBy: "\n").filter { $0.hasPrefix("requires = ") }
    check(paths == ["requires = Library/Application Support/notproton/libMFXSwitchRuntime.dylib"] &&
          (try? Data(contentsOf: copy)) == Data("runtime".utf8) && !exists(registered) &&
          full.state == .installed, "Steam can enable the launcher before registration")
    check(config.contains("inject = 1") && config.contains("plugin v8") && config.contains("label = Use default provider") && !config.contains("env = FSR4") &&
          config.contains("name = OmniScale MFXSwitch Plugin") &&
          config.contains("group = OmniScale MFXSwitch Plugin") && config.contains("[NOTPROTON_MFXSWITCH_DEFAULT]") &&
          !config.contains(".app") && !exists(full.root), "shared launcher config")
    try FileManager.default.removeItem(at: copy)
    check(full.state == .repair, "missing launcher")
    try full.install()
    write("modified", copy)
    check(full.state == .conflict && (try? full.remove()) == nil, "protect modified launcher")
    write("runtime", copy)
    try full.remove()
    check(!exists(copy), "remove managed launcher")
    let legacyConfig = config
        .replacingOccurrences(of: "name = OmniScale MFXSwitch Plugin", with: "name = MFXSwitch")
        .replacingOccurrences(of: "group = OmniScale MFXSwitch Plugin", with: "group = MFXSwitch (FSR4)")
    let v5 = legacyConfig.components(separatedBy: "\n").filter { !$0.hasPrefix("# SHA256 ") }.joined(separator: "\n")
        .replacingOccurrences(of: "plugin v8", with: "plugin v5")
        .replacingOccurrences(of: paths[0], with: "requires = Library/Application Support/MFXSwitch/default/lib/libMFXSwitchRuntime.dylib")
    write(v5, full.config)
    write("unrelated", copy)
    check(full.state == .conflict && (try? full.install()) == nil, "v5 cannot claim an unrelated launcher")
    try FileManager.default.removeItem(at: copy)
    check(full.state == .repair, "v5 upgrade without registration")
    try full.install()
    check(full.state == .installed && exists(copy) && !exists(registered), "v5 migration installs its own launcher")
    write("provider runtime", registered)
    try full.remove()
    check(exists(registered) && !exists(copy), "leave registered runtime alone")
    let v2 = legacyConfig.components(separatedBy: "\n").filter { !$0.hasPrefix("# SHA256 ") }.joined(separator: "\n")
        .replacingOccurrences(of: "plugin v8", with: "plugin v2")
        .replacingOccurrences(of: paths[0], with: "requires = Library/Application Support/MFXSwitch/default/lib/libMFXSwitch.dylib\nrequires = /Library/Application Support/MFXSwitch/default/lib/libMFXSwitch.dylib")
    let v1 = v2.replacingOccurrences(of: "plugin v2", with: "plugin v1")
        .replacingOccurrences(of: "MFXSwitch (FSR4)", with: "MFXSwitch")
    for descriptor in [v1, v2] {
        write(descriptor + "env = EXTRA=1\n", full.config)
        check(full.state == .conflict, "protect customized direct-provider plugin")
        write(descriptor, full.config)
        check(full.state == .repair && !full.needsLegacyRemoval && full.replacement == nil, "upgrade released descriptor")
        check(!full.canRetireLegacy, "shared descriptors stay on the update path")
        try full.install()
        check((try? String(contentsOf: full.config, encoding: .utf8)) == config, "migrate to plugin launcher")
        try full.remove()
    }
    for version in [2, 3, 4, 6, 7] {
        for name in ["libMFXSwitchHost.dylib", "libMFXSwitchRuntime.dylib"] {
            let file = copy.deletingLastPathComponent().appendingPathComponent(name)
            let preview = legacyConfig.replacingOccurrences(of: "plugin v8", with: "plugin v\(version)")
                .replacingOccurrences(of: paths[0], with: "requires = Library/Application Support/notproton/\(name)")
                .replacingOccurrences(of: "MFXSwitch (FSR4)", with: version == 2 ? "MFXSwitch" : "MFXSwitch (FSR4)")
            write(preview, full.config)
            check(full.state == .repair, "allow migration with missing preview copy")
            write("edited", file)
            check(full.state == .conflict && (try? full.install()) == nil && (try? full.remove()) == nil,
                  "protect modified preview runtime")
            write("runtime", file)
            check(full.state == .repair && full.replacement == nil, "recognize verified preview")
            try full.install()
            check(exists(copy) && (file == copy || !exists(file)) && full.state == .installed && exists(registered), "upgrade verified copy")
            try full.remove()
        }
    }
    let old = """
    [NOTPROTON_FSR4_MAC]
    name = FSR 4 for Mac
    label = FSR 4
    description = Replace MetalFX Temporal with the mode selected in FSR4Mac. Enable DLSS in supported games.
    inject = 1
    requires = .local/share/fsr4-mac/notproton/libfsr4hook.dylib
    group = FSR4Mac
    env = FSR4_COMPILE=0
    env = FSR4_GLOBAL_MODE=1
    env = FSR4_PANEL=0
    env = FSR4_RCAS=0
    env = FSR4_REPLACE=1
    env = FSR4_ROOT=~/.local/share/fsr4-mac/notproton
    env = FSR4_SETTINGS=none

    """
    write("org.fsr4mac.notproton.v1", full.root.appendingPathComponent(".fsr4-managed"))
    write("modified", full.legacyConfig)
    check(!full.canRetireLegacy, "never automatically retire modified files")
    check(full.state == .conflict && (try? full.install()) == nil && exists(full.root), "preserve modified legacy plugin")
    write(old, full.legacyConfig)
    check(full.state == .repair, "offer migration once")
    check(!full.canRetireLegacy, "keep the private plugin until its replacement is installed")
    try full.removeLegacy()
    check(full.state == .absent && !exists(full.root) && !exists(full.legacyConfig), "retire only private installation")
    write("org.fsr4mac.notproton.v1", full.root.appendingPathComponent(".fsr4-managed"))
    write(old, full.legacyConfig)
    try full.install()
    check(full.state == .installed && !exists(full.root) && !exists(full.legacyConfig), "retire private plugin")
    write(old.replacingOccurrences(of: "group = FSR4Mac\n", with: ""), full.legacyConfig)
    check(full.canRetireLegacy, "verified shared installation supersedes private plugin")
    try full.removeLegacy()
    check(full.state == .installed, "built-in migration preserves the shared plugin")
    let sibling = full.config.deletingLastPathComponent().appendingPathComponent("other.conf")
    write("other", sibling)
    let newer = config.replacingOccurrences(of: "plugin v8", with: "plugin v9")
    write(newer, full.config)
    try full.install()
    check(full.state == .installed && (try? String(contentsOf: full.config, encoding: .utf8)) == newer,
          "accept a compatible newer version without downgrading")
    write(newer + "env = EXTRA=1\n", full.config)
    guard let pending = full.replacement else { throw CocoaError(.fileReadUnknown) }
    write("modified", full.config)
    check((try? full.replace(pending)) == nil, "reject a stale confirmation")
    check(full.state == .conflict && (try? full.remove()) == nil && (try? full.install()) == nil,
          "preserve modified config")
    write("custom legacy", full.legacyConfig)
    guard let files = full.replacement else { throw CocoaError(.fileReadUnknown) }
    let backups = try full.replace(files)
    let originals = try backups.map { try String(contentsOf: $0, encoding: .utf8) }
    check(full.state == .installed && Set(originals) == ["modified", "custom legacy", "runtime"] &&
          backups.allSatisfy { $0.pathExtension == "bak" }, "confirmed replacement keeps originals out of plugin discovery")
    try full.remove()
    check(full.state == .absent && FileManager.default.fileExists(atPath: sibling.path), "remove only managed files")
    try FileManager.default.createSymbolicLink(at: full.config, withDestinationURL: sibling)
    check(full.state == .conflict && full.replacement == nil, "never replace a symlink")
    try FileManager.default.removeItem(at: full.config)
    write("private", full.root.appendingPathComponent("mine"))
    check(full.state == .conflict && full.replacement == nil && (try? full.install()) == nil, "protect unrelated runtime")
} catch {
    check(false, "NotProton plugin lifecycle: \(error)")
}

// MARK: Unified library actions
do {
    let mac = NativeGame(app: scratch.appendingPathComponent("Example.app"), executable: scratch,
                         steamID: "123", signing: .ordinary, temporal: true, suggested: true)
    let bottle = Bottle(name: "Example", conf: scratch.appendingPathComponent("Example/cxbottle.conf"),
                        installed: false, usesMFXSwitch: false)
    let windows = NotProtonGame(id: "123", name: "Example", installation: scratch)
    let initial = LibraryItem.sorted(games: [mac], steam: [windows], bottles: [bottle])
    check(initial.count == 3 && Set(initial.map(\.id)).count == 3, "same-name rows keep distinct actions")
    let refreshed = LibraryItem.sorted(games: [mac], steam: [windows, NotProtonGame(id: "1", name: "Alpha", installation: scratch)], bottles: [bottle])
    check(refreshed.first?.name == "Alpha", "sort across providers")
    func action(_ item: LibraryItem, ready: Bool = true, supported: Bool = true,
                plugin: NotProtonPlugin.State = .installed, confirmed: Bool = true) -> LibraryItem.Action {
        item.action(runtimeReady: ready, supportsPlugins: supported, plugin: plugin, steamConfirmed: confirmed)
    }
    check(action(.mac(mac), confirmed: false) == .setup, "unverified Steam game needs setup")
    check(action(.notProton(windows), confirmed: false) == .setup, "plugin alone cannot confirm game setup")
    let standalone = NativeGame(app: mac.app, executable: scratch, steamID: nil,
                                signing: .ordinary, temporal: true, suggested: true)
    check(action(.mac(standalone), confirmed: false) == .launch, "standalone Mac games launch directly")
    check(action(.mac(mac)) == .launch && action(.mac(mac), ready: false) == .setup, "Mac runtime readiness")
    let blocked = NativeGame(app: mac.app, executable: scratch, steamID: nil,
                             signing: .blocked(hardened: true, missing: []), temporal: true, suggested: false)
    check(action(.mac(blocked)) == .setup, "unsupported game needs setup")
    check(action(.bottle(bottle)) == .install, "new bottle needs install")
    check(action(.notProton(windows)) == .launch, "ready plugin launches")
    check(action(.notProton(windows), supported: false) == .setup, "old NotProton needs setup")
    for state in [NotProtonPlugin.State.absent, .repair, .conflict] {
        check(action(.notProton(windows), plugin: state) == .setup, "plugin needs attention")
    }
}

// Wine injects the same plugin into the game and its helper processes.
do {
    func process(_ name: String, _ pid: pid_t, age: UInt64? = nil, app: UInt32 = 1903340) -> HookActivity {
        HookActivity(id: pid, name: name, secondsSinceFrame: age, metrics: nil,
                     fallback: false, steamID: app, steamRoute: .notProton)
    }
    for name in ["GameOverlayUI.exe", "gameoverlayui64.exe"] {
        func overlay(age: UInt64?) -> HookActivity {
            HookActivity(id: 15, name: name, secondsSinceFrame: age, metrics: nil,
                         fallback: false, steamID: 0, steamRoute: nil)
        }
        let active = overlay(age: 0)
        check(HookActivity.gameHosts([overlay(age: nil)]) { _ in true }.isEmpty, "hide idle CrossOver overlay")
        check(HookActivity.gameHosts([active]) { _ in false } == [active], "show rendering CrossOver overlay")
    }
    let helpers = ["Steam.exe", "services.exe", "winedevice.exe", "explorer.exe", "plugplay.exe",
                   "svchost.exe", "winedevice.exe", "rpcss.exe", "Expedition33_Steam.exe"]
        .enumerated().map { process($0.element, pid_t($0.offset + 1)) }
    let game = process("SandFall-Win64-Shipping.exe", 10)
    let other = process("other.exe", 11, app: 123)
    let folder = scratch.appendingPathComponent("Steam/steamapps/common/Game")
    let drive = scratch.appendingPathComponent("Steam/steamapps/compatdata/1903340/pfx/dosdevices/s:")
    try FileManager.default.createDirectory(at: drive.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: drive, withDestinationURL: scratch.appendingPathComponent("Steam"))
    write("exe", folder.appendingPathComponent("Win64/Game.exe"))
    let outside = folder.deletingLastPathComponent().appendingPathComponent("Game Demo/Other-Shipping.exe")
    write("exe", outside)
    try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("escape.exe"), withDestinationURL: outside)
    check(GameActivityScanner.contains(#"S:\steamapps\common\Game\Win64\Game.exe"#, in: folder, appID: 1903340),
          "resolve DOS drive and accept arbitrary game executable names")
    for path in [outside.path, folder.appendingPathComponent("escape.exe").path, "C:/windows/system32/other.exe"] {
        check(!GameActivityScanner.contains(path, in: folder, appID: 1903340), "reject unrelated paths and symlink escapes")
    }
    let customFolder = scratch.appendingPathComponent("Downloads/External Game")
    write("exe", customFolder.appendingPathComponent("Bin/Game.exe"))
    let zDrive = scratch.appendingPathComponent("Steam/steamapps/compatdata/3533588942/pfx/dosdevices/z:")
    try FileManager.default.createDirectory(at: zDrive.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: zDrive, withDestinationURL: scratch)
    check(GameActivityScanner.contains(#"Z:\Downloads\External Game\Bin\Game.exe"#, in: customFolder,
                                     appID: 3533588942, steamRoot: scratch.appendingPathComponent("Steam/steamapps")),
          "resolve Wine drive letters for non-Steam shortcuts outside steamapps")
    let impostor = process("Other-Shipping.exe", 13)
    let crashpad = process("crashpad_handler.exe", 14)
    func filtered(_ records: [HookActivity]) -> [HookActivity] {
        HookActivity.gameHosts(records) { $0.id != impostor.id }
    }
    check(filtered(helpers + [impostor, crashpad]).isEmpty, "idle helpers cannot confirm Steam setup")
    check(filtered(helpers + [game, other, impostor, crashpad]) == [game, other], "prefer actual game paths")
    check(game.displayName(titles: ["1903340": "Clair Obscur: Expedition 33"]) == "Clair Obscur: Expedition 33" &&
          game.displayName(titles: [:]) == game.name, "Steam title with executable fallback")
    for age in [UInt64(0), 80] {
        let renderers = [process("steam.exe", 1, age: age), process("Expedition33_Steam.exe", 9, age: age)]
        check(filtered(renderers + [game, other]) == renderers + [other], "keep helpers that have rendered")
    }
} catch { check(false, "Steam folder matching: \(error)") }

// MARK: Live hook state
do {
    let dir = scratch.appendingPathComponent("activity")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("\(getpid())-\(UUID().uuidString).live")
    check(HookActivity.processID(file.lastPathComponent) == getpid(), "valid sandbox session")
    for invalid in ["../" + file.lastPathComponent, "0-" + UUID().uuidString + ".live",
                    file.lastPathComponent + ".mode", "123-nonsense.live", "1-../evil.live"] {
        check(HookActivity.processID(invalid) == nil, "reject invalid sandbox notification")
    }
    let fd = open(file.path, O_RDWR | O_CREAT | O_EXLOCK | O_EXCL, 0o600)
    precondition(fd >= 0)
    func record(_ timestamp: UInt64) {
        var time = timestamp
        precondition(pwrite(fd, &time, 8, 0) == 8)
    }
    func state(_ now: UInt64) -> Bool? { HookActivity.snapshot(in: dir, now: now).first?.active }
    func host(_ now: UInt64) -> HookActivity { HookActivity.snapshot(in: dir, now: now)[0] }
    record(0)
    let idle = host(1)
    let (captureDir, captureFile) = try InputCapture.request(idle, cache: dir)
    let request = idle.session + ".capture"
    check((try? InputCapture.request(idle, cache: dir)) == nil, "never overwrite an existing capture")
    check(unlinkat(captureDir, request, 0) == 0, "provider claims capture")
    let data = Data("OMNICAP1".utf8)
    check(data.withUnsafeBytes { write(captureFile, $0.baseAddress, $0.count) } == data.count, "write capture")
    for length in [8, 5] {
        let saved = try InputCapture.save(captureFile, bytes: UInt64(length), folder: dir)
        check((try Data(contentsOf: saved)) == data.prefix(length), "save completed capture bytes only")
    }
    close(captureFile)
    close(captureDir)
    check(idle.secondsSinceFrame == nil && HookActivity.indicator(for: [idle]) == .loaded, "never active is yellow")
    check(state(1) == false, "hook loaded before any frames")
    record(1)
    check(state(1_000_000_000) == true, "recent FSR frame")
    check(state(1_000_000_001) == false, "active label expires after one second")
    let paused = host(1_000_000_001)
    check(paused.secondsSinceFrame == 1 && paused.recent && paused.message != idle.message, "paused shows last activity")
    let active = host(1_000_000_000)
    check(active.indicator == .active && paused.indicator == .recent, "solid green becomes a ring at one second")
    check(HookActivity.indicator(for: [idle, paused, active]) == .active, "solid green takes priority over the ring")
    check(host(10_000_000_000).indicator == .recent && host(10_000_000_001).indicator == .loaded, "ring turns yellow at ten seconds")
    check(HookActivity.indicator(for: [idle, paused]) == .recent, "recent host takes priority")
    check(!host(60_000_000_001).recent && host(60_000_000_001).secondsSinceFrame == 60, "yellow after a minute with history")
    check(HookActivity.indicator(for: []) == nil, "no menu dot without a host")
    check(host(1).metrics == nil, "timestamp-only hooks still work")
    let dimensions = UInt64(1280) | (UInt64(720) << 16) | (UInt64(1920) << 32) | (UInt64(1080) << 48)
    func metrics(_ fps: UInt64) {
        var values = (dimensions, fps)
        precondition(pwrite(fd, &values, 16, 8) == 16)
    }
    metrics(0)
    check(host(1).metrics == "1280×720 → 1920×1080", "show resolution while sampling FPS")
    metrics(61)
    check(host(60_000_000_000).metrics == "1280×720 → 1920×1080 · 61 FPS", "hold final FPS for one minute")
    check(host(60_000_000_001).metrics == nil, "drop metrics after one minute")
    var fallback: UInt64 = 1
    precondition(pwrite(fd, &fallback, 8, 24) == 8)
    check(host(1).fallback && host(1).message.contains("61 FPS"), "fallback with metrics")
    var gpu: UInt64 = 2_567_000
    precondition(pwrite(fd, &gpu, 8, 32) == 8)
    check(host(1).metrics?.contains("2.57") == true && host(1).metrics?.contains("61 FPS") == true, "GPU cost beside FPS")
    check(host(30_000_000_000).metrics == host(1).metrics && host(30_000_000_000).indicator == .loaded, "keep readings after the ring expires")
    var profile: UInt64 = 7
    precondition(pwrite(fd, &profile, 8, 72) == 8)
    check(!host(1).message.contains("Lite RG"), "fallback hides plugin name")
    fallback = 0
    precondition(pwrite(fd, &fallback, 8, 24) == 8)
    check(host(1).message.contains("Lite RG") && !host(2_000_000_000).message.contains("Lite RG"), "built-in Lite RG")
    profile = 4
    precondition(pwrite(fd, &profile, 8, 72) == 8)
    check(host(1).message.contains("Full RG") && !host(1).message.contains("(plugin)"), "built-in Full RG")
    profile = 1004
    precondition(pwrite(fd, &profile, 8, 72) == 8)
    check(host(1).message.contains("Full RG (plugin)"), "plugin replaces Full RG")
    profile = 1000
    precondition(pwrite(fd, &profile, 8, 72) == 8)
    check(host(1).message.contains("Plugin · "), "additional plugin activity")
    precondition(ftruncate(fd, 40) == 0)
    let suite = "FSR4Mac-test-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    check(host(1).steamRoute == nil, "legacy hooks cannot confirm game setup")
    record(0)
    var identity = (UInt32(123), UInt32(2))
    precondition(pwrite(fd, &identity, 8, 40) == 8)
    host(1).rememberSteamSetup(options: "path", defaults: defaults)
    check(SteamSetupRoute.notProton.confirmed("123", options: "path", defaults: defaults) &&
          !SteamSetupRoute.notProton.confirmed("456", options: "path", defaults: defaults) &&
          !SteamSetupRoute.native.confirmed("123", options: "path", defaults: defaults),
          "loaded plugin verifies only the matching Steam game and route without frames")
    identity.1 = 1
    precondition(pwrite(fd, &identity, 8, 40) == 8)
    host(1).rememberSteamSetup(options: "path", defaults: defaults)
    check(SteamSetupRoute.native.confirmed("123", options: "path", defaults: defaults) &&
          !SteamSetupRoute.native.confirmed("123", options: "moved", defaults: defaults),
          "moving the native helper requires new launch options")
    identity.0 = 0
    precondition(pwrite(fd, &identity, 8, 40) == 8)
    host(1).rememberSteamSetup(options: "path", defaults: defaults)
    let executable = Bundle.main.executableURL!.resolvingSymlinksInPath().path
    check(SteamSetupRoute.native.confirmed(executable, options: "path", defaults: defaults), "native path fallback")
    record(12_000_000_000)
    check(state(12_000_000_001) == true, "rendering resumed")
    check(host(12_000_000_001).frameGeneration == nil, "older hooks do not imply frame generation")
    var fg = (UInt64(20_000_000_000), UInt64(2_500_000), UInt64(2))
    precondition(pwrite(fd, &fg, 24, 48) == 24)
    let generating = host(20_000_000_001)
    check(generating.active && generating.frameGeneration?.message.contains("ANR 2× · 2.50 ms") == true &&
          !generating.message.contains("Upscaling active"), "FG activity independent of upscaling")
    check(host(21_000_000_000).indicator == .recent && host(21_000_000_000).frameGeneration?.age == 1,
          "FG pauses after one second")
    check(host(80_000_000_000).frameGeneration == nil, "expire FG readings after a minute")
    fg.2 = 1
    precondition(pwrite(fd, &fg, 24, 48) == 24)
    check(host(20_000_000_001).frameGeneration?.message.contains("MetalFX · 2.50 ms") == true,
          "native MetalFX reports its own GPU cost")
    fg.1 = 0
    precondition(pwrite(fd, &fg, 24, 48) == 24)
    check(host(20_000_000_001).frameGeneration?.message.contains(" ms") == false, "hide unavailable timing")
    fg.2 = 4
    precondition(pwrite(fd, &fg, 24, 48) == 24)
    check(host(20_000_000_001).frameGeneration?.message.contains("MetalFX fallback") == true, "show real fallback")
    fg.2 = 0
    precondition(pwrite(fd, &fg, 24, 48) == 24)
    check(host(20_000_000_001).frameGeneration == nil, "priming is not generation")
    close(fd)
    check(state(12_000_000_002) == nil && !exists(file), "stale hook record removed")
} catch { check(false, "hook activity: \(error)") }

// MARK: Shared MFXSwitch directory
do {
    let support = scratch.appendingPathComponent("Overrides Test/Application Support")
    let runtime = scratch.appendingPathComponent("Installed App/NativeRuntime")
    let registry = support.appendingPathComponent("MFXSwitch")
    check(MFXSwitch(support: support, runtime: runtime).directory.path == "/Library/Application Support/MFXSwitch", "machine registry")
    let missing = MFXSwitch(support: support, runtime: runtime, directory: registry)
    let fm = FileManager.default
    check(missing.directory.path == support.appendingPathComponent("MFXSwitch").path, "MFXSwitch registry path")
    check((try? missing.register()) == nil, "reject missing provider")
    write("library", runtime.appendingPathComponent("lib/libMFXSwitchProvider.dylib"))
    for badID in ["../escape", "a/b.c", "bad..id", "", String(repeating: "a", count: 256) + ".id"] {
        write(#"{"schemaVersion":2,"id":"\#(badID)","name":"FSR","overrides":["temporal-upscaling"]}"#,
              runtime.appendingPathComponent("manifest.json"))
        let invalid = MFXSwitch(support: support, runtime: runtime, directory: registry)
        try invalid.registerOnInstall()
        check(invalid.registration == .blocked && !exists(invalid.directory), "reject unsafe provider ID")
    }
    write(#"{"schemaVersion":2,"id":"io.github.example.fork","name":"FSR","overrides":["temporal-upscaling"]}"#,
          runtime.appendingPathComponent("manifest.json"))
    let fsr = MFXSwitch(support: support, runtime: runtime, directory: registry)
    check(fsr.provider.lastPathComponent == "io.github.example.fork", "register the bundled fork ID")
    write("", runtime.appendingPathComponent("build/runtime-msl-v1"))
    try fsr.registerOnInstall()
    check(fsr.registeredProvider(fsr.provider.lastPathComponent) == fsr.provider, "lookup by ID")
    let second = MFXSwitch(support: scratch.appendingPathComponent("Second account"), runtime: runtime, directory: registry)
    check(second.current == .ours && second.registration == .ours && second.support != fsr.support,
          "accounts share a registry but retain separate preferences")
    let alternative = scratch.appendingPathComponent("User alternative")
    write(#"{"schemaVersion":2,"id":"example.user","name":"User","overrides":["temporal-upscaling"]}"#,
          alternative.appendingPathComponent("manifest.json"))
    // Both fixtures would abort if the manager loaded them to inspect exports.
    let fixture = scratch.appendingPathComponent("fixture.dylib")
    let unrelated = scratch.appendingPathComponent("unrelated.dylib")
    let source = scratch.appendingPathComponent("fixture.c")
    write("""
        __attribute__((constructor)) static void onLoad(void) { __builtin_abort(); }
        void mfxswitch_get_provider_extra(void) {}
        void mfxswitch_get_version(void) {}
        #ifdef PROVIDER
        const void *mfxswitch_get_provider(unsigned abi, const char *path) { return 0; }
        #endif
        """, source)
    for output in [fixture, unrelated] {
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        compiler.arguments = ["clang", "-dynamiclib", source.path, "-o", output.path]
            + (output == fixture ? ["-DPROVIDER"] : [])
        try compiler.run()
        compiler.waitUntilExit()
        check(compiler.terminationStatus == 0, "compile provider fixture")
    }
    func copyLibrary(to folder: URL) throws {
        let lib = folder.appendingPathComponent("lib/libMFXSwitchProvider.dylib")
        try fm.createDirectory(at: lib.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: fixture, to: lib)
    }
    try copyLibrary(to: alternative)
    let retired = scratch.appendingPathComponent("Retired")
    try copyLibrary(to: retired)
    write(#"{"schemaVersion":1,"id":"org.example.retired","name":"Old","overrides":["temporal-upscaling"]}"#,
          retired.appendingPathComponent("manifest.json"))
    let oldLink = fsr.directory.appendingPathComponent("providers/org.example.retired")
    try fm.createSymbolicLink(at: oldLink, withDestinationURL: retired)
    let ignored = try fsr.replacementProvider { _ in true }
    check(ignored == nil, "ignore v1 even when the provider library exists")
    try fm.removeItem(at: oldLink)
    let alternativeLink = fsr.directory.appendingPathComponent("providers/example.user")
    try fm.createSymbolicLink(at: alternativeLink, withDestinationURL: alternative)
    try fsr.unregister()
    check(fsr.current == .other("providers/example.user"), "select another registered provider")
    try fm.removeItem(at: alternativeLink)
    try fm.removeItem(at: fsr.selection)

    let bundled = scratch.appendingPathComponent("Host.app/Contents/Resources/MFXSwitch")
    let binary = scratch.appendingPathComponent("Host.app/Contents/Frameworks/libMFXSwitchProvider.dylib")
    write("library", binary)
    let bridge = bundled.appendingPathComponent("lib/libMFXSwitchProvider.dylib")
    try fm.createDirectory(at: bridge.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: bridge, withDestinationURL: binary)
    check(MFXSwitch.library(in: bundled) != nil, "same bundle library")
    try fm.removeItem(at: bridge)
    try fm.createSymbolicLink(at: bridge, withDestinationURL: runtime.appendingPathComponent("lib/libMFXSwitchProvider.dylib"))
    check(MFXSwitch.library(in: bundled) == nil, "reject link outside app")
    try fsr.registerOnInstall()
    try fsr.registerOnInstall()
    check(fsr.registration == .ours && fsr.current == .ours, "installation claims empty default once")
    let updatePath = scratch.appendingPathComponent("Update/NativeRuntime")
    try fm.createDirectory(at: updatePath.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.copyItem(at: runtime, to: updatePath)
    let updated = MFXSwitch(support: support, runtime: updatePath, directory: registry)
    let previousManifest = runtime.appendingPathComponent("manifest.json")
    let currentBytes = try Data(contentsOf: previousManifest)
    write(#"{"schemaVersion":1,"id":"io.github.example.fork","name":"FSR","overrides":["temporal-upscaling"]}"#,
          previousManifest)
    check(MFXSwitch(support: support, runtime: runtime, directory: registry).registration == .blocked,
          "do not register a v1 package")
    try updated.registerOnInstall()
    try currentBytes.write(to: previousManifest)
    check(updated.registration == .ours && updated.current == .ours &&
          updated.selection.resolvingSymlinksInPath() == updated.runtime.resolvingSymlinksInPath(),
          "launch upgrades a v1 registration under the same ID without losing the default")
    try fsr.register()
    check(fsr.registration == .ours && fsr.current == .ours, "explicit registration replaces by ID")
    let dev = scratch.appendingPathComponent("Local/NativeRuntime")
    try fm.createDirectory(at: dev.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.copyItem(at: runtime, to: dev)
    write(#"{"schemaVersion":2,"id":"io.github.example.fork.local","name":"FSR","overrides":["temporal-upscaling"]}"#,
          dev.appendingPathComponent("manifest.json"))
    let local = MFXSwitch(support: support, runtime: dev, directory: registry)
    try local.registerOnInstall()
    check(local.provider.path == fsr.provider.path + ".local" && local.registration == .ours &&
          fsr.registration == .ours && fsr.current == .ours, "local preserves the release default")
    try local.makeDefault(replacing: "providers/" + fsr.provider.lastPathComponent)
    try updated.registerOnInstall()
    check(local.current == .ours && updated.registration == .ours, "release update preserves local default")
    try updated.unregister()
    try local.unregister()
    try fm.createSymbolicLink(at: fsr.provider, withDestinationURL: scratch.appendingPathComponent("Deleted App"))
    try updated.registerOnInstall()
    check(updated.registration == .ours && updated.current == .ours, "repair stale provider by ID")
    try updated.unregister()
    try fsr.register()
    try fsr.register()
    check(fsr.registration == .ours && fsr.current == .missing, "register without claiming default")
    check(fsr.mode == .lite, "initial provider mode")
    try fsr.setMode(.plugin("org.example.upscale-v2"))
    check(fsr.mode == .plugin("org.example.upscale-v2"), "plugin preference round trip")
    check(NativeMode(rawValue: "plugin:fsr.4.1.1.rg") == .fullRG, "plugin for a built-in keeps existing mode")
    for invalid in ["plugin:", "plugin:system", "plugin:../other", "plugin:a..b", "plugin:" + String(repeating: "x", count: 256)] {
        check(NativeMode(rawValue: invalid) == nil, "reject malformed plugin mode")
    }
    for mode in NativeMode.allCases {
        try fsr.setMode(mode)
        check(fsr.mode == mode, "persist mode " + mode.rawValue)
    }
    try fsr.setMode(.lite)
    check(fsr.mode == .lite, "save provider mode")
    try fsr.makeDefault()
    check(fsr.current == .ours && fsr.selection.resolvingSymlinksInPath().path == runtime.resolvingSymlinksInPath().path,
          "resolve default through provider")
    try fsr.clearDefault()
    let other = fsr.directory.appendingPathComponent("providers/other/manifest.json")
    write("keep", other)
    try fm.createSymbolicLink(atPath: fsr.selection.path, withDestinationPath: "providers/other")
    check((try? fsr.makeDefault()) == nil && fsr.current == .other("providers/other"), "require approval")
    try fsr.unregister()
    check(fsr.current == .other("providers/other") && fsr.registration == .missing, "preserve another default")
    try fsr.registerOnInstall()
    check(fsr.registration == .ours && fsr.current == .other("providers/other"), "installation preserves default")
    let anr = scratch.appendingPathComponent("Installed App/NativeRuntimeANR")
    try fm.createSymbolicLink(at: anr, withDestinationURL: runtime)
    try fm.removeItem(at: fsr.provider)
    try fm.createSymbolicLink(at: fsr.provider, withDestinationURL: anr)
    try fsr.registerOnInstall()
    let marker = support.appendingPathComponent(ProviderChannels.root + "/FrameGenerators/anr/Contents/Resources/runtime/manifest.json")
    for available in [true, false] {
        if available { write("{}", marker) } else { try fm.removeItem(at: marker) }
        try fsr.registerOnInstall()
        let destination = try fm.destinationOfSymbolicLink(atPath: fsr.provider.path)
        check(fsr.hasANR == available && destination == runtime.path && fsr.current == .other("providers/other"),
              "migrate old ANR links and keep one registration regardless of installed resources")
    }
    try fm.removeItem(at: fsr.selection)
    try fm.createSymbolicLink(atPath: fsr.selection.path, withDestinationPath: "providers/dangling")
    try fsr.registerOnInstall()
    check((try? fsr.makeDefault(replacing: "providers/other")) == nil &&
          fsr.current == .other("providers/dangling"), "reject stale consent even for dangling link")
    try fsr.makeDefault(replacing: "providers/dangling")
    check(fsr.current == .ours, "approved replacement")
    try fsr.unregister()
    check(fsr.current == .missing && fsr.registration == .missing, "remove both FSR links")
    try fsr.register()
    let providers = fsr.provider.deletingLastPathComponent()
    let invalidRoot = scratch.appendingPathComponent("Invalid Model App")
    write(#"{"schemaVersion":2,"id":"org.bad","name":"Invalid","overrides":["temporal-upscaling"]}"#,
          invalidRoot.appendingPathComponent("manifest.json"))
    write("not a dylib", invalidRoot.appendingPathComponent("lib/libMFXSwitchProvider.dylib"))
    try fm.createSymbolicLink(at: providers.appendingPathComponent("org.bad"), withDestinationURL: invalidRoot)
    let wrongAPI = scratch.appendingPathComponent("Unrelated Library")
    write(#"{"schemaVersion":2,"id":"org.unrelated","name":"Unrelated","overrides":["temporal-upscaling"]}"#,
          wrongAPI.appendingPathComponent("manifest.json"))
    try fm.createDirectory(at: wrongAPI.appendingPathComponent("lib"), withIntermediateDirectories: true)
    try fm.copyItem(at: unrelated, to: wrongAPI.appendingPathComponent("lib/libMFXSwitchProvider.dylib"))
    try fm.createSymbolicLink(at: providers.appendingPathComponent("org.unrelated"), withDestinationURL: wrongAPI)
    let noReplacement = try fsr.replacementProvider { _ in true }
    check(noReplacement == nil, "reject a dylib exporting only a similarly named symbol")
    let linked = scratch.appendingPathComponent("Model App")
    let older = providers.appendingPathComponent("org.example.older")
    let olderRoot = scratch.appendingPathComponent("Older Model App")
    write(#"{"schemaVersion":2,"id":"org.example.newer","kind":"model","name":"Model","overrides":["denoised-upscaling"]}"#,
          linked.appendingPathComponent("manifest.json"))
    try copyLibrary(to: linked)
    write(#"{"schemaVersion":2,"id":"org.example.older","name":"Older","overrides":["frame-generation"]}"#,
          olderRoot.appendingPathComponent("manifest.json"))
    try copyLibrary(to: olderRoot)
    try fm.createSymbolicLink(at: older, withDestinationURL: olderRoot)
    usleep(20_000)
    let newer = providers.appendingPathComponent("org.example.newer")
    try fm.createSymbolicLink(at: newer, withDestinationURL: linked)
    try fm.createSymbolicLink(at: providers.appendingPathComponent("broken"), withDestinationURL: scratch.appendingPathComponent("missing"))
    try fm.createSymbolicLink(at: providers.appendingPathComponent("wrong-id"), withDestinationURL: linked)
    write("updated", older.appendingPathComponent("updated"))
    check(MFXSwitch.hasPublisherSignature(URL(fileURLWithPath: "/usr/bin/true")), "accept Apple publisher")
    check(!MFXSwitch.hasPublisherSignature(fixture), "ad hoc signature is not a publisher")
    let preferred = try fsr.replacementProvider { $0.path == linked.resolvingSymlinksInPath().appendingPathComponent("lib/libMFXSwitchProvider.dylib").path }
    check(preferred == "org.example.newer", "publisher outranks older unsigned provider")
    let signedChoice = try fsr.replacementProvider { _ in true }
    check(signedChoice == "org.example.older", "oldest signed registration wins")
    try fsr.makeDefault()
    try fsr.clearDefault()
    check(fsr.current == .other("providers/org.example.older") && fsr.registration == .ours,
          "clear selects oldest valid registration by symlink creation time")
    try fsr.makeDefault(replacing: "providers/org.example.older")
    try fm.removeItem(at: newer)
    try fsr.unregister()
    check(fsr.current == .other("providers/org.example.older") && fsr.registration == .missing,
          "unregister active provider selects remaining valid registration")
    try fsr.registerOnInstall()
    check(fsr.registration == .ours && fsr.current == .other("providers/org.example.older"), "installation preserves default")
    try fm.removeItem(at: fsr.selection)
    write("user file", fsr.selection)
    try fsr.registerOnInstall()
    check((try? fsr.makeDefault()) == nil && fsr.current == .blocked, "preserve occupied default path")
    try fsr.unregister()
    write("another registration", fsr.provider)
    try fsr.registerOnInstall()
    check((try? fsr.register()) == nil && fsr.registration == .blocked, "reject provider collision")
    try fsr.unregister()
    check((try? String(contentsOf: other, encoding: .utf8)) == "keep" &&
          fm.fileExists(atPath: fsr.provider.path) && fm.fileExists(atPath: fsr.selection.path),
          "no changes to unrelated files")
} catch {
    check(false, "MFXSwitch lifecycle: \(error)")
}

// MARK: End to end (opt-in, a few minutes)
//   FSR4_E2E="build/.../OmniScale.app/Contents/Resources/CrossOver" \
//   FSR4_INSTALLER_CROSSOVER="/path/to/a/CrossOver copy.app" build/tests/installer_test
// Runs InstallerModel.install() and restore() on a fake bottle. Set
// FSR4_INSTALLER_ROOT and FSR4_INSTALLER_BOTTLES to temporary folders.
// FSR4_INSTALLER_CROSSOVER is required: on CrossOver 26 the install patches
// D3DMetal inside the selected app, so the test must use a copy, never the
// app in /Applications.

if let tool = ProcessInfo.processInfo.environment["FSR4_E2E"] {
    if SystemCheck.crossoverOverride == nil {
        print("  end to end: skipped (set FSR4_INSTALLER_CROSSOVER to a CrossOver copy)")
    } else {
        let bottles = Bottles.directory
        let conf = bottles.appendingPathComponent("E2E Bottle/cxbottle.conf")
        write("[EnvironmentVariables]\n\"WINEDEBUG\" = \"-all\"\n", conf)
        let model = InstallerModel(payload: BundledPayload(version: "e2e", tools: URL(fileURLWithPath: tool)))
        model.refresh()
        wait(60) { !model.checking }
        model.selectedID = model.bottles.first { $0.name == "E2E Bottle" }?.id
        check(model.canInstall, "can install: requirements \(model.requirementsMet)")
        model.install()
        var steps = Set<String>()
        wait(120) { if !model.step.isEmpty { steps.insert(model.step) }; return !model.busy }
        let firstBanner = model.banner
        check(firstBanner?.style == .success && firstBanner?.title.contains("E2E Bottle") == true,
              "install: \(String(describing: model.banner))\n\(model.log.suffix(2000))")
        check(model.log.contains("dlopen_test") == SystemCheck.canLoadIntelCode(), "optional Intel probe")
        print("  steps: \(steps.sorted())")
        let installed = Bottles.list(in: bottles).first { $0.name == "E2E Bottle" }
        check(installed?.installed == true && installed?.usesMFXSwitch == true,
              "bottle after install: \(String(describing: installed))")
        check(!exists(model.root.appendingPathComponent("BottleRuntime")), "no per-bottle model assets")
        check(!exists(model.root.appendingPathComponent("dist/crossover/FSR4 Panel.app")), "no panel")
        let installedValues = Bottles.values(in: (try? String(contentsOf: conf, encoding: .utf8)) ?? "")
        check(installedValues["D3DM_ENABLE_METALFX"] == "1" && installedValues["MFXSWITCH_ENABLED"] == "1" &&
              !installedValues.keys.contains { $0.hasPrefix("FSR4_") }, "only MFXSwitch and MetalFX switches")
        if let framework = installedValues["MFXSWITCH_FRAMEWORK"] {
            check(FileManager.default.fileExists(atPath: framework + ".fsr4-original"),
                  "in-place backup next to \(framework)")
            check(installedValues["D3DMETAL_FRAMEWORK_PATH"] == nil, "no redirect key on CrossOver 26")
        }
        if let installed {
            model.install()
            wait(120) { !model.busy }
            check(model.banner?.style == .success && model.banner?.title.contains(installed.name) == true &&
                  model.banner?.title != firstBanner?.title, "reinstall: \(String(describing: model.banner))")
            model.restore(installed)
            wait(120) { !model.busy }
            check(model.banner?.style == .success, "restore: \(String(describing: model.banner))")
            check(Bottles.list(in: bottles).first { $0.name == "E2E Bottle" }?.installed == false, "bottle after restore")
            let restored = Bottles.values(in: (try? String(contentsOf: conf, encoding: .utf8)) ?? "")
            check(restored["MFXSWITCH_FRAMEWORK"] == nil && restored["MFXSWITCH_ENABLED"] == nil, "framework key removed")
        }
        // Exercise the no-Rosetta path even on Macs that can run Intel code.
        var messages: [String] = []
        let installer = BottleInstaller(tools: URL(fileURLWithPath: tool), intelAvailable: false) { messages.append($0) }
        try installer.execute(.install(app: SystemCheck.crossoverOverride!), bottle: conf)
        check(!messages.contains { $0.contains("dlopen_test") }, "no Intel process without Rosetta")
        check(messages.contains { $0.contains("--verify") }, "signature validation still ran")
        check(messages.contains { $0.contains("Skipping Intel") }, "skipped probe logged")
        check(Bottles.bottle(conf: conf)?.usesMFXSwitch == true, "install without Rosetta")
        try installer.execute(.restore, bottle: conf)
        check(Bottles.bottle(conf: conf)?.installed == false, "restore without Rosetta")
        print("  end to end: done (including simulated missing Rosetta)")
    }
}

@MainActor
func checkWarnings(_ chip: String, accelerated: Bool, expected: Set<NativeMode>) {
    let modes = NativeMode.allCases + [.plugin("org.example.other")]
    let warnings = modes.filter { Chip.warnsAboutPerformance($0, chip: chip, accelerated: accelerated) }
    check(Set(warnings) == expected, "performance warnings for \(chip)")
}
for generation in 1...4 {
    let base = "Apple M\(generation)"
    checkWarnings(base, accelerated: false, expected: [.full, .fullRG, .lite])
    for tier in ["Pro", "Max", "Ultra"] {
        checkWarnings("\(base) \(tier)", accelerated: false, expected: [.full, .fullRG])
    }
}
checkWarnings("Apple A18 Pro", accelerated: false, expected: [.full, .fullRG, .lite])
checkWarnings("Apple M5", accelerated: true, expected: [])

for rate in BenchmarkModel.baselineRates {
    let same = BenchmarkModel.estimatedFPS(baseline: rate, systemMS: 1, upscalerMS: 1)
    check(abs((same ?? 0) - Double(rate)) < 0.0001, "system upscaler matches selected FPS")
}
check(BenchmarkModel.estimatedFPS(baseline: 40, systemMS: 1, upscalerMS: 16) == 25, "replace system cost")
check(BenchmarkModel.estimatedFPS(baseline: 40, systemMS: 6, upscalerMS: 1) == 50, "faster upscaler")
check(BenchmarkModel.estimatedFPS(baseline: 60, systemMS: 18, upscalerMS: 2) == nil, "infeasible frame budget")
check(BenchmarkModel.estimatedFPS(baseline: 30, systemMS: 1, upscalerMS: .nan) == nil, "invalid measurement")
for chip in ["Apple M1", "Apple M2", "Apple M3", "Apple A18 Pro"] {
    check(Chip.benchmarkHeights(for: chip) == [900, 1080], chip)
}
for chip in ["Apple M1 Max", "Apple M3 Pro", "Apple M4 Max", "Apple M5", "Mac"] {
    check(Chip.benchmarkHeights(for: chip) == [1080, 1440], chip)
}
for chip in ["Apple M5 Pro", "Apple M5 Max", "Apple M5 Ultra", "Apple M10 Max"] {
    check(Chip.benchmarkHeights(for: chip) == [1080, 1440, 2160], chip)
}

// Frame generator manager: install, replace, remove and keep the selection valid.
do {
    let fm = FileManager.default
    func unwrap<T>(_ value: T?) throws -> T {
        guard let value else { throw CocoaError(.featureUnsupported) }
        return value
    }
    let root = scratch.appendingPathComponent("frame generators")
    let settings = root.appendingPathComponent("dist/crossover/fg-settings.conf")
    func bundle(_ id: String, _ version: String, _ ext: String = "mfxframegen") throws -> URL {
        let url = scratch.appendingPathComponent("\(id)-\(version).\(ext)")
        for path in ["Contents/MacOS", "Contents/Resources"] {
            try fm.createDirectory(at: url.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: url.appendingPathComponent("Contents/MacOS/Generator"))
        try Data(#"{"schemaVersion":1,"type":"frame-generator","abi":1,"id":"\#(id)","name":"\#(id)","version":"\#(version)","multiplier":2}"#.utf8)
            .write(to: url.appendingPathComponent("Contents/Resources/manifest.json"))
        return url
    }
    func saved() -> String { (try? String(contentsOf: settings, encoding: .utf8)) ?? "" }
    let generators = FrameGenerators(root: root)
    generators.inspect(try bundle("org.a", "1"))
    check(generators.pending?.replacing.isEmpty == true && generators.installed.isEmpty, "ask before installing a generator")
    generators.install(try unwrap(generators.pending))
    generators.pending = nil
    generators.inspect(try bundle("org.b", "1"))
    generators.install(try unwrap(generators.pending))
    generators.pending = nil
    check(generators.installed.map(\.manifest.id) == ["org.a", "org.b"] && generators.failure == nil, "install generators")
    generators.inspect(scratch.appendingPathComponent("org.a-1.mfxframegen"))
    check(generators.pending == nil && generators.failure != nil, "reject an installed build")
    generators.inspect(try bundle("org.c", "1", "mfxplugin"))
    check(generators.pending == nil && generators.failure?.contains("Manage Upscalers") == true, "point upscalers at their manager")
    generators.inspect(try bundle(ANRPlugin.identifier, "1"))
    check(generators.pending == nil && generators.failure != nil, "ANR comes only from an import")

    generators.select(.metalfx, plugin: generators.installed[0])
    generators.inspect(try bundle("org.a", "2"))
    check(generators.pending?.replacing.map(\.manifest.version) == ["1"], "warn before replacing a generator")
    let next = try unwrap(generators.pending)
    generators.install(next)
    generators.pending = nil
    check(generators.installed.map(\.manifest.version) == ["2", "1"] && generators.selected?.id == next.id &&
          saved().contains(next.plugin.selector), "a replacement stays selected")
    generators.remove(generators.installed[1])
    check(generators.selected?.id == next.id, "removing another generator keeps the selection")
    generators.remove(generators.installed[0])
    check(generators.installed.isEmpty && generators.selected == nil && saved().contains("mode=metalfx\n"),
          "removing the selected generator restores the default")

    // Generators that ship with the app.
    let media = scratch.appendingPathComponent("bundled generators")
    func ship(_ build: Int) throws {
        try? fm.removeItem(at: media)
        try fm.createDirectory(at: media, withIntermediateDirectories: true)
        let url = media.appendingPathComponent("Shipped.mfxframegen")
        try fm.moveItem(at: try bundle("io.github.example.shipped", "v\(build)"), to: url)
        try FileManager.default.removeItem(at: url.appendingPathComponent("Contents/MacOS/Generator"))
        try fm.copyItem(at: scratch.appendingPathComponent("stub"), to: url.appendingPathComponent("Contents/MacOS/Generator"))
        let info: [String: Any] = [
            "CFBundleIdentifier": "io.github.example.shipped", "CFBundleVersion": "\(build)", "CFBundlePackageType": "BNDL",
            "CFBundleExecutable": "Generator", "SUFeedURL": "https://github.com/example/shipped/releases/latest/download/a.mfxframegen.xml",
            "SUPublicEDKey": Data(count: 32).base64EncodedString(), "SUVerifyUpdateBeforeExtraction": true,
            "SUAllowsKeyRotationBeforeExtraction": false, "SUAllowsPackageUpdates": false]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: url.appendingPathComponent("Contents/Info.plist"))
        check(runCommand("/usr/bin/codesign", ["-fs", "-", url.path]).ok, "sign the shipped generator")
    }
    func versions() -> [String] { generators.installed.map(\.manifest.version) }
    check(runCommand("/usr/bin/xcrun", ["clang", "-dynamiclib", "-o", scratch.appendingPathComponent("stub").path,
                                        "-x", "c", "/dev/null"]).ok, "build a stub")
    let elsewhere = FrameGenerators(root: scratch.appendingPathComponent("no generators"))
    elsewhere.prepareDefaults(from: scratch.appendingPathComponent("missing"))
    check(elsewhere.failure == nil && !elsewhere.hasMissingDefaults, "an app without generators is fine")
    try ship(1)
    generators.prepareDefaults(from: media)
    check(versions() == ["v1"] && generators.failure == nil && generators.selected == nil, "install a shipped generator without selecting it")
    let update = try unwrap(PluginUpdate(try unwrap(generators.installed.first)))
    check(update.build == PluginUpdate.Build("1") && generators.updates.optedIn(update), "a shipped generator can update itself")
    generators.select(.metalfx, plugin: generators.installed[0])
    try ship(2)
    generators.prepareDefaults(from: media)
    check(versions() == ["v2"] && generators.selected?.manifest.version == "v2", "an app update replaces its own generator")
    try ship(1)
    generators.prepareDefaults(from: media)
    check(versions() == ["v2"], "never go back to an older build")
    generators.remove(generators.installed[0])
    generators.prepareDefaults(from: media)
    check(versions().isEmpty && generators.hasMissingDefaults, "a removed generator stays removed")
    generators.prepareDefaults(from: media, restore: true)
    check(versions() == ["v1"] && !generators.hasMissingDefaults, "restore a removed generator")
    try ship(3)
    generators.inspect(media.appendingPathComponent("Shipped.mfxframegen"))
    generators.install(try unwrap(generators.pending))
    generators.pending = nil
    try ship(4)
    generators.prepareDefaults(from: media)
    check(versions() == ["v3"], "keep a build the user installed")
    generators.remove(generators.installed[0])
    try fm.removeItem(at: root.appendingPathComponent("FrameGenerators/bundled.json"))
    generators.prepareDefaults(from: scratch.appendingPathComponent("missing"))

    generators.importANR(from: scratch.appendingPathComponent("missing"))
    check(generators.importing, "import in the background")
    wait(10) { !generators.importing }
    check(!generators.importing && generators.importFailure != nil && generators.anr == nil, "report a failed ANR import")

    // v5.3 saved the same mode but kept its import elsewhere.
    generators.select(.anr3x)
    check(generators.needsANR && generators.mode == .metalfx && saved().contains("mode=anr3x\n"), "ask for ANR again after v5.3")
    generators.select(.metalfx)
    check(!generators.needsANR, "choosing the default dismisses the ANR notice")
    generators.select(.anr3x)

    let store = root.appendingPathComponent("FrameGenerators")
    for version in ["1", "2"] {
        try fm.createDirectory(at: store, withIntermediateDirectories: true)
        let build = try FrameGeneratorPlugin.inspect(try bundle(ANRPlugin.identifier, "anr" + version))
        try build.install(in: store)
        try? fm.removeItem(at: store.appendingPathComponent("anr"))
        try fm.createSymbolicLink(atPath: store.appendingPathComponent("anr").path, withDestinationPath: build.id)
    }
    generators.refresh()
    check(generators.anr?.manifest.version == "anr2" && generators.installed.isEmpty, "list the current ANR build apart")
    check(generators.mode == .anr3x && !generators.needsANR, "importing ANR restores the saved mode")
    generators.select(.anr)
    check(generators.mode == .anr, "select ANR")
    generators.remove(try unwrap(generators.anr))
    let left = try fm.contentsOfDirectory(atPath: store.path)
    check(generators.anr == nil && generators.mode == .metalfx && saved().contains("mode=metalfx\n") && left.isEmpty,
          "removing ANR deletes every build and restores the default")
}

if failures > 0 {
    print("installer tests: \(failures) failed")
    exit(1)
}
print("installer tests: ok")
