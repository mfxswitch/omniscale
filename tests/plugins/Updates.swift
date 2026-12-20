// SPDX-License-Identifier: MIT
import AppKit

extension ManagerTest {
    static func exerciseUpdates(_ args: [String]) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let contents = URL(fileURLWithPath: args[2])
        let source = URL(fileURLWithPath: args[3])
        let mode = args[4]
        let root = contents.appendingPathComponent(mode)
        let suite = "org.example.plugin.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func wait(until done: () -> Bool) async throws {
            for _ in 0..<500 {
                if done() { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            fatalError("Timeout \(mode) \(manager.updateStatus) \(manager.updating)")
        }
        let id = try PropertyListSerialization.propertyList(from: Data(contentsOf:
            source.appendingPathComponent("Contents/Info.plist")), format: nil) as! [String: Any]
        let identifier = id["CFBundleIdentifier"] as! String
        if mode == "scheduled" {
            UserDefaults(suiteName: identifier)?.removeObject(forKey: "SULastCheckTime")
        } else {
            defaults.set([identifier: "off"], forKey: "AutomaticPluginUpdates")
        }
        let manager = UpscalerPlugins(contents: contents, defaults: defaults, updateRoot: root)
        manager.refresh()
        try await wait { !manager.busy }
        let item = manager.installed.first!
        precondition(!manager.hasMissingDefaults)
        let update = PluginUpdate(item)!
        precondition(!manager.automaticUpdates && !manager.automatic(update))
        if mode == "scheduled" || mode == "cancel" { manager.setAutomaticUpdates(true) }
        precondition(manager.automatic(update) == (mode == "scheduled") && item.version == "2.9")
        precondition(PluginUpdate.https("http://example.org") == nil)
        precondition(PluginUpdate.Build("2.10")! > update.build)
        if mode == "recovery" || mode == "cancel" {
            let driver = PluginUpdater(update, root: root)
            if mode == "cancel" {
                manager.setAutomatic(true, for: update)
                manager.setAutomatic(false, for: update)
                precondition(!manager.automatic(update))
                precondition(!FileManager.default.fileExists(atPath: driver.receipt.path))
                manager.remove(item)
                try await wait { !manager.busy }
                precondition(manager.hasMissingDefaults)
                manager.restoreDefaults()
                try await wait { !manager.busy }
                precondition(!manager.hasMissingDefaults && manager.installed.first?.id == identifier)
                print("Cancelled update stayed inactive and restore appeared only while missing")
                return
            }
            try FileManager.default.createDirectory(at: driver.directory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: driver.bundle)
            try "2.10".write(to: driver.receipt, atomically: true, encoding: .utf8)
            manager.refresh()
        } else if mode == "scheduled" {
            try await wait { manager.installed.first?.version == "2.10" && !manager.busy }
            let next = PluginUpdate(manager.installed[0])!
            precondition(manager.automatic(next) && !manager.hasMissingDefaults)
            manager.setAutomaticUpdates(false)
            precondition(!manager.automatic(next) && manager.optedIn(next))
            precondition(UpscalerPlugins(contents: contents, defaults: defaults, updateRoot: root).automaticChoice == false)
            manager.setAutomatic(false, for: next)
            manager.setAutomaticUpdates(true)
            let restarted = UpscalerPlugins(contents: contents, defaults: defaults, updateRoot: root)
            restarted.refresh()
            try await wait { !restarted.busy }
            precondition(restarted.automaticUpdates && !restarted.automatic(next))
            print("Scheduled update passed")
            return
        } else {
            manager.checkForUpdate(update)
        }
        try await wait { !manager.busy && manager.updating.isEmpty && manager.updateStatus[item.id] != nil }
        precondition(manager.installed.first?.version == (["invalid", "origin"].contains(mode) ? "2.9" : "2.10"), "\(manager.updateStatus)")
        if mode == "origin" {
            precondition(manager.updateStatus[item.id] == String(localized: "Update verification failed. Current version kept."))
        }
        if mode == "manual" {
            manager.checkForUpdate(PluginUpdate(manager.installed[0])!)
            try await wait { manager.updating.isEmpty }
            precondition(manager.updateStatus[item.id] == String(localized: "Up to date"), "\(manager.updateStatus)")
        }
        print("Sparkle \(mode) passed")
    }
}
