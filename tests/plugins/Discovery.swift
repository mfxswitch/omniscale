// SPDX-License-Identifier: MIT
import Foundation

extension ManagerTest {
    // Optional local publisher smoke test. Validate the same release artifacts
    // that will be uploaded without contacting GitHub or the machine registry.
    static func exerciseRelease(_ args: [String]) async throws {
        let contents = URL(fileURLWithPath: args[2])
        let directory = URL(fileURLWithPath: args[3])
        let manager = UpscalerPlugins(contents: contents)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var reviewed: [ReviewedPlugin] = []
        for file in files where file.lastPathComponent.hasSuffix(PluginSource.suffix) {
            let release = try PluginRelease.parse(Data(contentsOf: file), from: file)
            let zip = try Data(contentsOf: directory.appendingPathComponent(release.archive.lastPathComponent))
            let item = try release.stage(zip, tool: contents.appendingPathComponent("Helpers/UpscalerTool").path, installed: [])
            let update = PluginUpdate(item.plugin)!
            precondition(update.feed.lastPathComponent == file.lastPathComponent)
            precondition(update.feed.path.contains("/releases/latest/download/"))
            precondition(release.archive.path.contains("/releases/download/"))
            reviewed.append(item)
        }
        precondition(!reviewed.isEmpty)
        let installed = await manager.installReviewed(reviewed)
        precondition(installed && manager.failure == nil && Set(manager.installed.map(\.id)) == Set(reviewed.map(\.id)))
        for item in manager.installed {
            manager.remove(item)
            while manager.busy { try await Task.sleep(for: .milliseconds(50)) }
        }
        precondition(manager.installed.isEmpty)
        print("Verified and installed \(reviewed.count) signed release archives in the private store")
    }

    static func exerciseDiscovery(_ args: [String]) async throws {
        let contents = URL(fileURLWithPath: args[2])
        let base = "https://github.com/owner/project"
        let repo = try PluginSource(base + "/")
        precondition(repo == .repository("owner/project"))
        for bad in [base + "/releases", base + "/tree/main", base + "?tab=readme", base + "/a.zip",
                    "https://example.org/owner/project", "http://github.com/owner/project", "owner/project"] {
            precondition((try? PluginSource(bad)) == nil)
        }
        let names = ["App.xml", "Full.xml", "Full.mfxplugin.xml", "Other.mfxplugin.xml.bak", "Lite.mfxplugin.xml"]
        let assets = names.map { ["name": $0, "state": "uploaded", "browser_download_url": base + "/releases/download/v3/" + $0] }
        for (draft, beta) in [(false, true), (true, false), (false, false)] {
            let data = try JSONSerialization.data(withJSONObject: ["draft": draft, "prerelease": beta, "assets": assets])
            let feeds = try? PluginSource.feeds(data, repo: "owner/project")
            if draft || beta { precondition(feeds == nil) }
            else { precondition(feeds?.map(\.lastPathComponent) == [names[2], names[4]]) }
        }
        let manager = UpscalerPlugins(contents: contents)
        let releases = try await PluginSource(args[3]).discover()
        precondition(releases.count == 1 && releases[0].version == "2.10")
        let xml = Data("""
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><title>Full</title>
        <item><sparkle:version>4</sparkle:version><enclosure url="https://example.org/Full-4.zip"
        length="100" sparkle:edSignature="\(Data(repeating: 0, count: 64).base64EncodedString())"/></item>
        </channel></rss>
        """.utf8)
        let full = try PluginRelease.parse(xml, from: URL(string: base + "/releases/download/v4/Full.mfxplugin.xml")!)
        precondition(full.matchesFeed(URL(string: base + "/releases/latest/download/Full.mfxplugin.xml")!))
        precondition(!full.matchesFeed(URL(string: base + "/releases/latest/download/Lite.mfxplugin.xml")!))
        let staged = try await manager.prepare(releases)
        precondition(staged.count == 1 && staged[0].plugin.sha256 == args[4])
        precondition(staged[0].signer == String(localized: "Self signed"))
        precondition(manager.installed.isEmpty)
        var invalid = try Data(contentsOf: URL(fileURLWithPath: args[5]))
        invalid[0] ^= 1
        do {
            _ = try releases[0].stage(invalid, tool: contents.appendingPathComponent("Helpers/UpscalerTool").path,
                                      installed: [staged[0].plugin])
            fatalError("Accepted a changed archive")
        } catch DiscoveryError.signature {}
        let done = await manager.installReviewed(staged)
        precondition(done && manager.failure == nil && manager.installed.first?.sha256 == args[4])
        print("Latest stable release filtering, signed XML import, review and install passed")
    }
}
