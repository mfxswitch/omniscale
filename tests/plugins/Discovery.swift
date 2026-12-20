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
            let base = "https://github.com/pikandchute/fsr4-mfxplugin/releases/download/"
            let feed = URL(string: base + directory.lastPathComponent + "/" + file.lastPathComponent)!
            let release = try PluginRelease.parse(Data(contentsOf: file), from: feed)
            let zip = try Data(contentsOf: directory.appendingPathComponent(release.archive.lastPathComponent))
            let item = try release.stage(zip, tool: contents.appendingPathComponent("Helpers/UpscalerTool").path, installed: [])
            let update = PluginUpdate(item.plugin)!
            precondition(update.feed.lastPathComponent == file.lastPathComponent)
            precondition(update.feed.path.contains("/releases/latest/download/"))
            precondition(release.archive.path.contains("/releases/download/"))
            let fork = URL(string: feed.absoluteString.replacingOccurrences(of: "/pikandchute/", with: "/fork/"))!
            let tool = contents.appendingPathComponent("Helpers/UpscalerTool").path
            for (source, archive) in [(fork, release.archive), (feed, fork.deletingLastPathComponent().appendingPathComponent("fake.zip"))] {
                let wrong = PluginRelease(id: source, name: release.name, version: release.version,
                                          archive: archive, size: release.size, signature: release.signature)
                do {
                    _ = try wrong.stage(zip, tool: tool, installed: [])
                    fatalError("Accepted a signed release under an unrelated origin")
                } catch DiscoveryError.origin {}
            }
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
        func eligible(_ id: String, _ feed: String) throws -> Bool {
            let data = try JSONSerialization.data(withJSONObject: ["id": id, "name": "Test", "modelID": "test",
                "version": "1", "sha256": "test", "feedURL": feed,
                "publicKey": Data(repeating: 1, count: 32).base64EncodedString()])
            let plugin = try JSONDecoder().decode(UpscalerPlugin.self, from: data)
            return PluginUpdate(plugin) != nil
        }
        let id = "io.github.owner.project.full"
        let path = "/releases/latest/download/Full.mfxplugin.xml"
        for (name, url, expected) in [
            (id, base + path, true), ("io.github.owner.project", base + path, true),
            (id, "https://github.com/OWNER/Project" + path, true),
            (id, "https://github.com/fork/project" + path, false),
            (id, "https://github.com/owner/proj" + path, false),
            (id, "https://github.com/owner/project/../../fork/project" + path, false),
            (id, "https://github.com/owner/project%2Fother" + path, false),
            (id, "https://github.com.evil.org/owner/project" + path, false),
            (id, "https://owner.github.io/plugins/feed.xml", false),
            ("com.github.owner.project", base + path, false),
            ("org.example.renderer", "https://cdn.example.org/feed.xml", true),
            ("org.example.renderer", "https://example.org.evil.net/feed.xml", false),
            ("org.example.renderer", "https://otherexample.org/feed.xml", false),
            ("uk.co.example.renderer", "https://example.co.uk/feed.xml", true),
            ("uk.co.example.renderer", "https://other.co.uk/feed.xml", false),
            ("com.blogspot.example.renderer", "https://other.blogspot.com/feed.xml", false),
            ("ck.www.plugin", "https://a.www.ck/feed.xml", true),
            ("ck.example.plugin", "https://other.example.ck/feed.xml", false)
        ] {
            let result = try eligible(name, url)
            precondition(result == expected, "Unexpected update eligibility for \(name) at \(url)")
        }
        print("GitHub fork and reverse-domain checks passed")
        let publisher = PluginOrigin(URL(string: base + path)!)!
        precondition(publisher.allowsArchive(URL(string: base + "/releases/download/v7/Full.zip")!))
        precondition(!publisher.allowsArchive(URL(string: base + "/releases/latest/download/Full.zip")!))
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
