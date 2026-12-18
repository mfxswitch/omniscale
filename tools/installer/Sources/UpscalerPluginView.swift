import SwiftUI
import UniformTypeIdentifiers

struct ExperimentalBadge: View {
    var body: some View {
        Text("Experimental")
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.orange.opacity(0.16), in: Capsule())
            .fixedSize()
    }
}

struct UpscalerPluginView: View {
    @Bindable var plugins: UpscalerPlugins
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @State private var removing: UpscalerPlugin?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Upscaler Plugins").font(.title2.bold())
                Spacer()
                if plugins.busy { ProgressView().controlSize(.small) }
                Button("Install Plugin…") { choose() }.disabled(plugins.busy)
            }
            Text("Changes apply to all accounts. Restart games to pick up new or removed plugins.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
                            Text(verbatim: item.id + (item.version.map { " · v" + $0 } ?? ""))
                                .foregroundStyle(.secondary).textSelection(.enabled)
                            Text(verbatim: item.modelID)
                                .foregroundStyle(.secondary).textSelection(.enabled)
                            Label(item.status, systemImage: item.available ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(item.available ? Color.green : Color.orange)
                            if let weights = item.weights, !weights.isEmpty {
                                DisclosureGroup("Required weights") {
                                    ForEach(weights, id: \.sha256) { weight in
                                        VStack(alignment: .leading, spacing: 3) {
                                            Label(weight.words, systemImage:
                                                item.missing?.contains(weight.sha256) == true ? "exclamationmark.triangle" : "checkmark")
                                            Text(verbatim: [weight.name, weight.modelID].compactMap { $0 }.joined(separator: " · ") + " · " + weight.bytes.formatted(.byteCount(style: .file, includesActualByteCount: true)))
                                                .font(.caption).foregroundStyle(.secondary)
                                            Text(verbatim: weight.filename).font(.caption.monospaced()).textSelection(.enabled)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 3)
                                    }
                                    if item.missing?.isEmpty == false {
                                        Button("Manage Weights…") {
                                            plugins.selectedSet = weights.first { item.missing?.contains($0.sha256) == true }?.modelID
                                            dismiss()
                                            openWindow(id: "weights")
                                        }
                                            .buttonStyle(.bordered).disabled(plugins.busy)
                                    }
                                }
                            }
                        }
                        Spacer()
                        if item.bundled == true {
                            Text("Bundled").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Button("Remove…") { removing = item }.buttonStyle(.bordered).disabled(plugins.busy)
                        }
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
                Button("Refresh") { plugins.refresh() }.disabled(plugins.busy)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 600, height: 450)
        .onAppear { plugins.refresh() }
        .alert("Install upscaler plugin?", isPresented: Binding(
            get: { plugins.pending != nil }, set: { if !$0 { plugins.pending = nil } }),
            presenting: plugins.pending) { item in
                Button("Cancel", role: .cancel) {}
                Button("Install") { plugins.install(item) }
            } message: { item in
                let plugin = item.plugin
                let identity = plugin.id + " · v" + (plugin.version ?? "?") + "\n" + plugin.modelID
                Text("\(plugin.displayName) · \(identity)\n\(plugin.signer)\n\nThis plugin can run code in games for all accounts. Install only if you trust the source. It will replace any installed version with the same ID.")
            }
        .alert("Remove upscaler plugin?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing) { item in
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) { plugins.remove(item) }
            } message: { item in
                if item.overridesBundle == true {
                    Text("Removing this version restores the bundled plugin the next time you launch a game.")
                } else {
                    Text("Disable \(item.displayName) for future launches? Running games keep their current files. Shared weights stay installed.")
                }
            }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Install Plugin…")
        panel.canChooseDirectories = true
        panel.treatsFilePackagesAsDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        if let type = UTType(filenameExtension: "mfxplugin") { panel.allowedContentTypes = [type] }
        if panel.runModal() == .OK, let url = panel.url { plugins.inspect(url) }
    }
}
