// Exercise the same NativeLaunch environment as the manager and the actual
// packaged Steam helper. Child processes are ordinary MetalFX clients.
import Foundation

@main struct LaunchTest {
    static func main() throws {
        let args = CommandLine.arguments
        let contents = URL(fileURLWithPath: args[1]).appendingPathComponent("Contents")
        let launch = NativeLaunch(contents: contents)
        let fixture = URL(fileURLWithPath: args[2])
        let home = fixture.deletingLastPathComponent()
        precondition(home.resolvingSymlinksInPath().path == URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path)
        let game = fixture.appendingPathComponent("Contents/MacOS/Game")
        let support = home.appendingPathComponent("Library/Application Support")
        let registry = support.appendingPathComponent("MFXSwitch")
        let provider = MFXSwitch.bundledRuntime(in: contents.deletingLastPathComponent())
        let fm = FileManager.default
        let manager = MFXSwitch(support: support, runtime: provider, directory: registry)
        precondition(!fm.fileExists(atPath: registry.path))
        try manager.registerOnInstall()
        precondition(manager.registration == .ours && manager.current == .ours)
        let weights = registry.appendingPathComponent("weights/sha256")
        for id in ["mfx.amd.fsr.4.1.1", "mfx.amd.fsr.4.1.2"] {
            try fm.createDirectory(at: weights.appendingPathComponent(id), withIntermediateDirectories: true)
        }
        try manager.installSharedWeights()
        let models = try fm.contentsOfDirectory(at: weights, includingPropertiesForKeys: nil)
        precondition(Set(models.map(\.lastPathComponent)) == ["mfx.amd.fsr.4.1.1", "mfx.amd.fsr.4.1.2"])
        let files = try models.flatMap { try fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }
        precondition(files.count == 4)
        precondition(files.allSatisfy { $0.lastPathComponent.wholeMatch(of: /[a-z]+-[a-z]+-[a-z]+-[0-9a-f]{16}-[0-9a-f]{64}/) != nil })
        func target(_ file: URL) throws -> String {
            try fm.destinationOfSymbolicLink(atPath: file.path)
        }
        let sources = contents.appendingPathComponent("Resources/SharedWeights")
        let expected = try fm.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
        let actualData = try files.map { try Data(contentsOf: $0) }
        let expectedData = try expected.map { try Data(contentsOf: $0) }
        precondition(Set(actualData) == Set(expectedData))
        precondition(files.allSatisfy { (try? target($0)) == nil })
        let file = files[0]
        let inode = try fm.attributesOfItem(atPath: file.path)[.systemFileNumber] as! NSNumber
        try manager.installSharedWeights()
        let reused = try fm.attributesOfItem(atPath: file.path)[.systemFileNumber] as! NSNumber
        precondition(inode == reused)
        let original = try Data(contentsOf: file)
        let alternate = home.appendingPathComponent("Another manager.bin")
        try original.write(to: alternate)
        try fm.removeItem(at: file)
        try fm.createSymbolicLink(at: file, withDestinationURL: alternate)
        try manager.installSharedWeights()
        let reusedLink = try target(file)
        precondition(reusedLink == alternate.path)
        var corrupt = original
        corrupt[0] ^= 1
        try corrupt.write(to: alternate)
        try manager.installSharedWeights()
        let untouched = try Data(contentsOf: alternate)
        let repaired = try Data(contentsOf: file)
        precondition(untouched == corrupt && repaired == original)
        try fm.removeItem(at: alternate)
        try fm.removeItem(at: file)
        try fm.createSymbolicLink(at: file, withDestinationURL: alternate)
        try manager.installSharedWeights()
        let restored = try Data(contentsOf: file)
        precondition(restored == original && !fm.fileExists(atPath: alternate.path))
        try corrupt.write(to: file)
        try manager.installSharedWeights()
        let replaced = try Data(contentsOf: file)
        precondition(replaced == original)
        print("Weight files installed, reused and repaired without changing link targets")
        let plugin = NotProtonPlugin(home: home, source: launch.runtime)
        try plugin.install()
        let lines = try String(contentsOf: plugin.config, encoding: .utf8).split(separator: "\n")
        let paths = lines.filter { $0.hasPrefix("requires = ") }.map { home.appendingPathComponent(String($0.dropFirst(11))) }
        precondition(paths == [plugin.runtime] && lines.contains("env = MFXSWITCH_NOTPROTON=1"))
        let preference = NativeMode.file(in: support)
        try fm.createDirectory(at: preference.deletingLastPathComponent(), withIntermediateDirectories: true)
        func draw(_ route: String, _ mode: NativeMode?) throws -> Data {
            if let mode {
                try mode.rawValue.write(to: preference, atomically: true, encoding: .utf8)
            }
            let output = home.appendingPathComponent(route + "-" + (mode?.rawValue ?? "default"))
            try Data().write(to: output)
            let file = try FileHandle(forWritingTo: output)
            let task = Process()
            var env = ProcessInfo.processInfo.environment
            env["SteamAppId"] = "123"
            env["FSR4_PROFILE"] = "stale"
            task.standardOutput = file
            task.executableURL = game
            task.arguments = [route, "argument with spaces"]
            if route == "steam" {
                task.executableURL = launch.helper
                task.arguments = ["global", game.path, route, "argument with spaces"]
            } else if route == "np-native" || route == "np-native-plugin" {
                let runner = support.appendingPathComponent("Steam/compatibilitytools.d/np-native")
                task.executableURL = launch.helper
                task.arguments = ["global", runner.path + "/./run", "waitforexitandrun",
                                  fixture.path, "steam", "argument with spaces"]
                if route == "np-native-plugin" {
                    env["NOTPROTON_PLUGIN_LIBS"] = "/other plugin.dylib:" + plugin.runtime.path + ":/another.dylib"
                    env["MFXSWITCH_NOTPROTON"] = "1"
                }
            } else if route == "provider" {
                env["FSR4_PROFILE"] = nil
                env["DYLD_INSERT_LIBRARIES"] = provider.appendingPathComponent("lib/libMFXSwitchProvider.dylib").path
            } else if route == "registered" {
                env["FSR4_PROFILE"] = nil
                env["DYLD_INSERT_LIBRARIES"] = registry.appendingPathComponent("default/lib/libMFXSwitchRuntime.dylib").path
            } else if route == "notproton" || route == "notproton-missing" {
                env["FSR4_PROFILE"] = nil
                env["DYLD_INSERT_LIBRARIES"] = paths[0].path
                env["MFXSWITCH_NOTPROTON"] = "1"
            } else if route == "direct" {
                env = launch.environment(env, steamID: "123")
            }
            task.environment = env
            try task.run()
            task.waitUntilExit()
            try file.close()
            precondition(task.terminationStatus == 0)
            let data = try Data(contentsOf: output)
            precondition(!data.isEmpty)
            return data
        }
        precondition(!fm.fileExists(atPath: preference.path))
        let firstLaunch = try draw("direct", nil)
        let native = try draw("baseline", .system)
        let lite = try draw("direct", .lite)
        let full = try draw("steam", .full)
        let pluginIDs = Set(args[3].split(separator: "\n"))
        precondition((native != lite) == pluginIDs.contains("mfx.amd.fsr.4.1.2"), "Lite mismatch \(pluginIDs) same=\(native == lite)")
        precondition((native != full) == pluginIDs.contains("mfx.amd.fsr.4.1.1"))
        if lite != native { precondition(lite != full) }
        precondition(firstLaunch == lite, "Fresh install should request Lite and fall back when absent")
        print("First launch registered the provider and respected plugin availability")
        for (route, mode, expected) in [("direct", NativeMode.full, full), ("steam", .lite, lite),
                                        ("np-native", .full, full), ("np-native-plugin", .lite, lite),
                                        ("registered", .full, full), ("registered", .lite, lite), ("registered", .system, native),
                                        ("notproton", .full, full), ("notproton", .lite, lite), ("notproton", .system, native),
                                        ("direct", .system, native), ("steam", .system, native)] {
            let output = try draw(route, mode)
            precondition(output == expected)
        }
        print("Registered runtime, direct, Steam and NotProton launches matched for Lite, Full and system MetalFX")

        // A launcher renamed to look like a provider must not inherit the default.
        let other = home.appendingPathComponent("Other")
        let binary = other.appendingPathComponent("lib/libMFXSwitchProvider.dylib")
        try fm.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        let manifest = #"{"schemaVersion":2,"id":"org.test.other","name":"Other","overrides":["temporal-upscaling"]}"#
        try Data(manifest.utf8).write(to: other.appendingPathComponent("manifest.json"))
        try fm.copyItem(at: launch.runtime, to: binary)
        try fm.createSymbolicLink(at: registry.appendingPathComponent("providers/org.test.other"), withDestinationURL: other)
        try manager.unregister()
        precondition(manager.current == .missing && plugin.state == .installed)
        let fallback = try draw("notproton-missing", .full)
        precondition(fallback == native, "Without a provider the plugin should leave MetalFX alone")
        let standalone = try draw("provider", .full)
        precondition(standalone == full, "Direct provider injection must work without registration")
        print("Modeless fallback and standalone provider output passed without registration")
        try manager.registerOnInstall()
        try fm.removeItem(at: binary)
        try fm.copyItem(at: contents.appendingPathComponent("Frameworks/libMFXSwitchProvider.dylib"), to: binary)
        try manager.unregister()
        precondition(manager.current == .other("providers/org.test.other"))
        print("Replacement selection rejected the launcher and accepted the provider")
    }
}
