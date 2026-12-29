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
            fatalError("Timeout \(mode) \(manager.updates.status) \(manager.updates.updating)")
        }
        let id = try PropertyListSerialization.propertyList(from: Data(contentsOf:
            source.appendingPathComponent("Contents/Info.plist")), format: nil) as! [String: Any]
        let identifier = id["CFBundleIdentifier"] as! String
        if mode == "scheduled" {
            UserDefaults(suiteName: identifier)?.removeObject(forKey: "SULastCheckTime")
        } else {
            defaults.set([identifier: "off"], forKey: "AutomaticPluginUpdates")
        }
        let manager = UpscalerPlugins(contents: contents, updates: PluginUpdates(defaults: defaults, root: root))
        manager.refresh()
        try await wait { !manager.busy }
        let item = manager.installed.first!
        precondition(!manager.hasMissingDefaults)
        let update = PluginUpdate(item)!
        precondition(!manager.updates.enabled && !manager.updates.automatic(update))
        if mode == "scheduled" || mode == "cancel" { manager.updates.setEnabled(true) }
        precondition(manager.updates.automatic(update) == (mode == "scheduled") && item.version == "2.9")
        precondition(PluginUpdate.https("http://example.org") == nil)
        precondition(PluginUpdate.Build("2.10")! > update.build)
        if mode == "recovery" || mode == "cancel" {
            let driver = PluginUpdater(update, root: root)
            if mode == "cancel" {
                manager.updates.setAutomatic(true, for: update, in: manager)
                manager.updates.setAutomatic(false, for: update, in: manager)
                precondition(!manager.updates.automatic(update))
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
            precondition(manager.updates.automatic(next) && !manager.hasMissingDefaults)
            manager.updates.setEnabled(false)
            precondition(!manager.updates.automatic(next) && manager.updates.optedIn(next))
            precondition(UpscalerPlugins(contents: contents, updates: PluginUpdates(defaults: defaults, root: root)).updates.automaticChoice == false)
            manager.updates.setAutomatic(false, for: next, in: manager)
            manager.updates.setEnabled(true)
            let restarted = UpscalerPlugins(contents: contents, updates: PluginUpdates(defaults: defaults, root: root))
            restarted.refresh()
            try await wait { !restarted.busy }
            precondition(restarted.updates.enabled && !restarted.updates.automatic(next))
            print("Scheduled update passed")
            return
        } else {
            manager.updates.check(update, in: manager)
        }
        try await wait { !manager.busy && manager.updates.updating.isEmpty && manager.updates.status[item.id] != nil }
        precondition(manager.installed.first?.version == (["invalid", "origin"].contains(mode) ? "2.9" : "2.10"), "\(manager.updates.status)")
        if mode == "origin" {
            precondition(manager.updates.status[item.id] == String(localized: "Update verification failed. Current version kept."))
        }
        if mode == "manual" {
            manager.updates.check(PluginUpdate(manager.installed[0])!, in: manager)
            try await wait { manager.updates.updating.isEmpty }
            precondition(manager.updates.status[item.id] == String(localized: "Up to date"), "\(manager.updates.status)")
        }
        print("Sparkle \(mode) passed")
    }

    static func exerciseGeneratorUpdates(_ args: [String]) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let media = URL(fileURLWithPath: args[2]), mode = args[3]
        let root = URL(fileURLWithPath: args[4]).appendingPathComponent("generators-" + mode)
        let suite = "org.example.plugin.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let updates = PluginUpdates(defaults: defaults, root: root.appendingPathComponent("updates"))
        let generators = FrameGenerators(root: root, updates: updates)
        generators.prepareDefaults(from: media)
        precondition(generators.failure == nil && generators.installed.count == 1, "\(generators.failure ?? "")")
        let item = generators.installed[0], id = item.manifest.id
        generators.select(.metalfx, plugin: item)
        let update = PluginUpdate(item)!
        precondition(updates.optedIn(update) && !updates.automatic(update) && item.feed?.build == "2.9")
        if mode == "scheduled" {
            UserDefaults(suiteName: id)?.removeObject(forKey: "SULastCheckTime")
            updates.setEnabled(true)
        } else {
            updates.check(update, in: generators)
        }
        for _ in 0..<500 where updates.status[id] == nil || updates.status[id] == String(localized: "Checking for updates…") {
            try await Task.sleep(for: .milliseconds(50))
        }
        let current = generators.installed[0], updated = mode != "invalid" && mode != "origin"
        precondition(generators.installed.count == 1 && current.feed?.build == (updated ? "2.10" : "2.9"), "\(updates.status)")
        precondition(generators.selected?.id == current.id)
        precondition(updates.status[id] == (updated ? generators.updatedMessage
            : mode == "origin" ? String(localized: "Update verification failed. Current version kept.")
            : String(localized: "Couldn’t download the update or read the feed.")), "\(updates.status)")
        generators.prepareDefaults(from: media)
        precondition(generators.installed.map(\.id) == [current.id], "An app launch must keep the updated build")
        print("Frame generator update \(mode) passed")
    }
}
