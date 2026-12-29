import SwiftUI
import UniformTypeIdentifiers

// These marks describe the identifier or feed, independently of signer verification.
@MainActor
private let githubMark: Image? = {
    guard let url = Bundle.main.url(forResource: "GitHubMark", withExtension: "svg"),
          let image = NSImage(contentsOf: url) else { return nil }
    image.size = NSSize(width: 13, height: 13)
    return Image(nsImage: image).renderingMode(.template)
}()

@MainActor
func pluginIdentifierText(_ id: String, detail: String? = nil, host: String? = nil, feedURL: String? = nil) -> Text {
    let prefix: String
    let icon: Text?
    if id.hasPrefix("local.") {
        prefix = "local."
        icon = Text(Image(systemName: "folder"))
    } else if id.hasPrefix("io.github.") {
        prefix = "io.github."
        icon = githubMark.map { Text($0).baselineOffset(-2) }
    } else {
        prefix = ""
        let source = host ?? feedURL.flatMap { URL(string: $0)?.host }
        icon = source.flatMap { $0.lowercased() == "github.com" ? nil : Text(Image(systemName: "globe")) }
    }
    let origin = icon != nil && host?.lowercased() == "github.com" ? nil : host
    let suffix = [detail, origin].compactMap { $0 }.map { " · " + $0 }.joined()
    let full = Text(verbatim: id + suffix)
    guard let icon else { return full }
    let label: LocalizedStringKey = "\(icon) \(Text(verbatim: String(id.dropFirst(prefix.count)) + suffix))"
    return Text(label).accessibilityLabel(full)
}

extension UpscalerPlugin {
    @MainActor
    func identifierText(detail: String? = nil, host: String? = nil) -> Text {
        pluginIdentifierText(id, detail: detail, host: host, feedURL: feedURL)
    }
}

struct ExperimentalBadge: View {
    var body: some View {
        Text("Experimental")
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.orange.opacity(0.16), in: Capsule())
            .fixedSize()
    }
}

struct PluginUpdateButton: View {
    let update: PluginUpdate
    let updates: PluginUpdates
    let host: any PluginUpdateHost
    var body: some View {
        Button("Update Now") { updates.check(update, in: host) }
            .disabled(updates.updating.contains(update.plugin.id) || !host.acceptsUpdates)
    }
}

/// The update settings of one plugin, for either plugin window.
struct PluginUpdateControls: View {
    let update: PluginUpdate?
    let hasFeed: Bool
    let updates: PluginUpdates
    let host: any PluginUpdateHost

    var body: some View {
        if let update {
            HStack {
                Toggle("Automatic updates", isOn: Binding(
                    get: { updates.optedIn(update) },
                    set: { updates.setAutomatic($0, for: update, in: host) }))
                    .disabled(!updates.enabled)
                if !updates.automatic(update) {
                    PluginUpdateButton(update: update, updates: updates, host: host).buttonStyle(.bordered)
                }
            }
            if let status = updates.status[update.plugin.id] {
                Text(verbatim: status).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
        } else if hasFeed {
            Text("Updates unavailable. Check the plugin ID and feed URL.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct AutomaticPluginUpdatesToggle: View {
    let updates: PluginUpdates
    var body: some View {
        Toggle("Automatically Update Plugins", isOn: Binding(
            get: { updates.enabled }, set: { updates.setEnabled($0) }))
    }
}

struct UpscalerPluginView: View {
    @Bindable var plugins: UpscalerPlugins
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @State private var addingURL = false
    @State private var removing: UpscalerPlugin?

    private func statusRow(_ item: UpscalerPlugin) -> some View {
        HStack(spacing: 16) {
            if item.available || item.issue == "weights" {
                Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Label(item.status, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            if let weights = item.weights, !weights.isEmpty, let missing = item.missing {
                if missing.isEmpty {
                    Label("Required weights", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button {
                        plugins.selectedSet = weights.first { missing.contains($0.sha256) }?.modelID
                        dismiss()
                        openWindow(id: "weights")
                    } label: {
                        Label("Missing weights", systemImage: "exclamationmark.triangle.fill")
                    }
                    .buttonStyle(.link)
                    .help("Manage Weights…")
                    .disabled(plugins.busy)
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Upscaler Plugins").font(.title2.bold())
                Spacer()
                if plugins.busy { ProgressView().controlSize(.small) }
            }
            AutomaticPluginUpdatesToggle(updates: plugins.updates)
            if let failure = plugins.failure {
                Text(failure).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            List {
                ForEach(plugins.installed) { item in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(verbatim: item.displayName).font(.headline)
                                if item.experimental == true { ExperimentalBadge() }
                            }
                            let update = PluginUpdate(item)
                            item.identifierText(detail: item.version.map { "v" + $0 }, host: update?.feed.host)
                                .foregroundStyle(.secondary).textSelection(.enabled)
                                .help([item.id, update?.feed.absoluteString].compactMap { $0 }.joined(separator: "\n"))
                            Text(verbatim: item.displayModelID)
                                .foregroundStyle(.secondary).textSelection(.enabled)
                            statusRow(item)
                            PluginUpdateControls(update: update, hasFeed: item.feedURL != nil, updates: plugins.updates, host: plugins)
                        }
                        Spacer()
                        Menu {
                            if let update = PluginUpdate(item), plugins.updates.automatic(update) {
                                PluginUpdateButton(update: update, updates: plugins.updates, host: plugins)
                                Divider()
                            }
                            Button("Remove…", role: .destructive) { removing = item }
                        } label: {
                            Text(verbatim: "⋮")
                                .font(.system(size: 18, weight: .bold))
                                .frame(width: 24, height: 24)
                        }
                        .accessibilityLabel("Plugin Actions")
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .disabled(plugins.busy)
                    }
                    .padding(.vertical, 6)
                }
            }
            .overlay {
                if plugins.installed.isEmpty && !plugins.busy && plugins.failure == nil {
                    ContentUnavailableView("No upscaler plugins installed", systemImage: "puzzlepiece.extension")
                }
            }
            HStack {
                Group {
                    Menu("Install Plugin…") {
                        Button("Install from URL…") { addingURL = true }
                        Button("Install from File…") { choose() }
                    }
                    .fixedSize()
                    if plugins.hasMissingDefaults {
                        Button("Restore Bundled Plugins") { plugins.restoreDefaults() }
                    }
                    Button("Refresh", systemImage: "arrow.clockwise") { plugins.refresh() }
                        .labelStyle(.iconOnly)
                        .help("Refresh")
                }
                .disabled(plugins.busy)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 600, height: 450)
        .onAppear { plugins.refresh() }
        .sheet(isPresented: $addingURL) { PluginSourceSheet(plugins: plugins) }
        .alert(plugins.pending?.replacing == nil ? String(localized: "Install upscaler plugin?")
               : String(localized: "Replace upscaler plugin?"), isPresented: Binding(
            get: { plugins.pending != nil }, set: { if !$0 { plugins.pending = nil } }),
            presenting: plugins.pending) { item in
                Button("Cancel", role: .cancel) {}
                if item.replacing != nil {
                    Button("Replace", role: .destructive) { plugins.install(item) }
                } else {
                    Button("Install") { plugins.install(item) }
                }
            } message: { item in
                let plugin = item.plugin
                let identity = plugin.id + " · v" + (plugin.version ?? "?") + "\n" + plugin.displayModelID
                if let previous = item.replacing {
                    Text("This will replace \(previous.displayName) v\(previous.version ?? "?") with \(plugin.displayName) v\(plugin.version ?? "?").\n\n\(identity)\n\(plugin.signer)\n\nOmniScale will clear quarantine on the installed plugin so it can run code in games for all accounts. Install only if you trust the source.")
                } else {
                    Text("\(plugin.displayName) · \(identity)\n\(plugin.signer)\n\nOmniScale will clear quarantine on the installed plugin so it can run code in games for all accounts. Install only if you trust the source.")
                }
            }
        .alert("Remove upscaler plugin?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing) { item in
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) { plugins.remove(item) }
            } message: { item in
                Text("Disable \(item.displayName) for future launches? Running games keep their current files. Shared weights stay installed.")
            }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Install Plugin…")
        panel.canChooseDirectories = true
        panel.treatsFilePackagesAsDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        // Finder may identify an extracted plugin as an ordinary folder.
        // Let the installer inspect the bundle regardless of type registration.
        panel.allowedContentTypes = [.directory, .zip]
        if panel.runModal() == .OK, let url = panel.url { plugins.inspect(url) }
    }
}

private struct PluginSourceSheet: View {
    let plugins: UpscalerPlugins
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var releases: [PluginRelease] = []
    @State private var selected = Set<URL>()
    @State private var reviewed: [URL: ReviewedPlugin] = [:]
    @State private var errors: [URL: String] = [:]
    @State private var work: Task<Void, Never>?
    @State private var installing = false
    @State private var failure: String?

    private func selection(_ release: PluginRelease) -> Binding<Bool> {
        Binding(get: { selected.contains(release.id) }, set: { checked in
            failure = nil
            if checked { selected.insert(release.id) }
            else { selected.remove(release.id) }
        })
    }

    private func prepareReviews() async {
        for release in releases {
            guard !Task.isCancelled, !installing else { return }
            do {
                let items = try await plugins.prepare([release])
                try Task.checkCancellation()
                reviewed[release.id] = items.first
                if releases.count == 1 { selected.insert(release.id) }
            } catch {
                if Task.isCancelled { return }
                errors[release.id] = error.localizedDescription
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if releases.isEmpty {
                Text("Install from URL").font(.title2.bold())
                TextField("GitHub repository or .mfxplugin.xml URL", text: $address)
                    .disabled(work != nil)
                    .onChange(of: address) { failure = nil }
            } else {
                Text("Review Plugins").font(.title2.bold())
                Text("Plugins run code in games for all accounts. Install only from sources you trust.")
                    .fixedSize(horizontal: false, vertical: true)
                List(releases) { release in
                    reviewRow(release)
                }
                .task { await prepareReviews() }
                .frame(height: releases.count == 1 ? 140 : 340)
                .disabled(installing)
            }
            if let failure { Text(failure).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if work != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { work?.cancel(); dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(installing)
                Group {
                    if releases.isEmpty {
                        Button("Continue") { load() }.disabled(address.isEmpty)
                    } else {
                        Button("Install") {
                            let items = releases.filter { selected.contains($0.id) }.compactMap { reviewed[$0.id] }
                            installing = true
                            work = Task {
                                if await plugins.installReviewed(items) { dismiss() }
                                else { failure = plugins.failure }
                                installing = false
                                work = nil
                            }
                        }
                        .disabled(plugins.busy || selected.isEmpty)
                    }
                }.disabled(work != nil).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 500)
        .interactiveDismissDisabled(installing)
        .onDisappear {
            if !installing { work?.cancel() }
        }
    }

    private func reviewRow(_ release: PluginRelease) -> some View {
        let plugin = reviewed[release.id]?.plugin
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle(isOn: selection(release)) {
                    Text(verbatim: (plugin?.displayName ?? release.name) + " · v" + release.version).bold()
                }.toggleStyle(.checkbox).disabled(plugin == nil)
                if plugin?.experimental == true { ExperimentalBadge() }
                Spacer()
                if plugin == nil && errors[release.id] == nil { ProgressView().controlSize(.small) }
            }
            VStack(alignment: .leading, spacing: 4) {
                if let error = errors[release.id] { Text(error).foregroundStyle(.red) }
                if let item = reviewed[release.id] {
                    let plugin = item.plugin
                    plugin.identifierText(detail: plugin.displayModelID).foregroundStyle(.secondary).help(plugin.id)
                    Text(verbatim: item.signer)
                    if plugins.installed.contains(where: { $0.id == plugin.id }) {
                        Text("Replaces the installed plugin.").foregroundStyle(.orange)
                    }
                    if !plugin.available { Text(plugin.status).foregroundStyle(.orange) }
                } else {
                    Text(verbatim: release.id.lastPathComponent).foregroundStyle(.secondary)
                }
            }.font(.callout).textSelection(.enabled).padding(.leading, 20)
        }.padding(.vertical, 4)
    }

    private func load() {
        failure = nil
        work = Task {
            defer { work = nil }
            do {
                let source = try PluginSource(address)
                let found = try await source.discover()
                try Task.checkCancellation()
                releases = found
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}
