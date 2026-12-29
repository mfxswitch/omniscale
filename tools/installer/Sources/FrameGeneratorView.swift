import SwiftUI
import UniformTypeIdentifiers

/// The frame generator counterpart of UpscalerPluginView.
struct FrameGeneratorView: View {
    @Bindable var generators: FrameGenerators
    @State private var settingUpANR = false
    @State private var removing: FrameGeneratorPlugin?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Frame Generator Plugins").font(.title2.bold())
                Spacer()
                if generators.importing { ProgressView().controlSize(.small) }
            }
            AutomaticPluginUpdatesToggle(updates: generators.updates)
            if let failure = generators.failure {
                Text(failure).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            List {
                if let anr = generators.anr { row(anr) } else { missingANR }
                ForEach(generators.installed) { row($0) }
            }
            HStack {
                Button("Install from File…") { choose() }
                if generators.hasMissingDefaults {
                    Button("Restore Bundled Plugins") { generators.restoreDefaults() }
                }
                Button("Refresh", systemImage: "arrow.clockwise") {
                    generators.clearFailures()
                    generators.refresh()
                }
                .labelStyle(.iconOnly)
                .help("Refresh")
            }
            .disabled(generators.importing)
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 320)
        .onAppear { generators.clearFailures(); generators.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            generators.refresh()
        }
        .sheet(isPresented: $settingUpANR) { ANRSetup(generators: generators) }
        .alert(generators.pending?.replacing.isEmpty != false ? String(localized: "Install frame generator?")
               : String(localized: "Replace frame generator?"), isPresented: Binding(
            get: { generators.pending != nil }, set: { if !$0 { generators.pending = nil } }),
            presenting: generators.pending) { item in
                Button("Cancel", role: .cancel) {}
                if !item.replacing.isEmpty {
                    Button("Replace", role: .destructive) { generators.install(item) }
                } else {
                    Button("Install") { generators.install(item) }
                }
            } message: { item in
                let new = item.plugin.manifest
                let identity = new.id + "\nSHA-256 " + item.plugin.id.prefix(12) + "…"
                if let old = item.replacing.first?.manifest {
                    let versions = item.replacing.map(\.manifest.displayVersion).joined(separator: ", ")
                    Text("This will replace \(old.name) \(versions) with \(new.name) \(new.displayVersion).\n\n\(identity)\n\nThis plugin runs native code inside games. Its publisher has not been verified. Only install plugins you trust.")
                } else {
                    Text("\(new.name) \(new.displayVersion)\n\(identity)\n\nThis plugin runs native code inside games. Its publisher has not been verified. Only install plugins you trust.")
                }
            }
        .alert("Remove frame generator?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing) { item in
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) { generators.remove(item) }
            } message: { item in
                if item.isANR {
                    Text("This also deletes the converted ANR model. To use ANR again, import the ANR release.")
                } else {
                    Text("Games using \(item.manifest.name) will switch to the system default.")
                }
            }
    }

    private func row(_ item: FrameGeneratorPlugin) -> some View {
        let update = PluginUpdate(item)
        return HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(verbatim: item.manifest.name).font(.headline)
                    if item.manifest.experimental == true { ExperimentalBadge() }
                }
                pluginIdentifierText(item.manifest.id, detail: item.manifest.displayVersion, host: update?.feed.host)
                    .foregroundStyle(.secondary).textSelection(.enabled)
                    .help([item.manifest.id, "SHA-256 " + item.id, update?.feed.absoluteString].compactMap { $0 }.joined(separator: "\n"))
                Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                PluginUpdateControls(update: update, hasFeed: item.feed != nil, updates: generators.updates, host: generators)
            }
            Spacer()
            Menu {
                if item.isANR {
                    Button("Import ANR…") { settingUpANR = true }
                    Divider()
                }
                if let update, generators.updates.automatic(update) {
                    PluginUpdateButton(update: update, updates: generators.updates, host: generators)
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
            .disabled(generators.importing)
        }
        .padding(.vertical, 6)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }

    private var missingANR: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "ANR").font(.headline)
                Text("Requires the ANR release, which you download separately.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Set Up ANR…") { settingUpANR = true }.disabled(generators.importing)
        }
        .padding(.vertical, 6)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choose a frame generator (.mfxframegen)")
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { generators.inspect(url) }
    }
}

/// Import the ANR release. Opens from the picker and the manager window.
struct ANRSetup: View {
    let generators: FrameGenerators
    @Environment(\.dismiss) private var dismiss
    private var installed: Bool { generators.anr != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("ANR Frame Generation", systemImage: "rectangle.stack").font(.title2.bold())
            VStack(alignment: .leading, spacing: 8) {
                Link("Download ANR FG-V.B20 (ZIP)", destination: URL(string: "https://github.com/apex-compute/ANR/releases/download/FG-V.B20/anr-fg-V.B20-addon.zip")!)
                Text("Choose **Import ANR…** and select the downloaded ZIP or its extracted folder. OmniScale handles the conversion.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            if generators.importing {
                HStack { ProgressView().controlSize(.small); Text("Importing ANR…") }
            } else if let failure = generators.importFailure {
                ScrollView { Text(verbatim: failure).foregroundStyle(.red).textSelection(.enabled) }.frame(maxHeight: 80)
            } else if installed {
                Label("ANR is ready. Choose 2× or 3× under Frame Generation.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            Text("In the game’s graphics settings, enable **MetalFX Frame Generation** for Mac games or **DLSS Frame Generation** for Windows games.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Import ANR…") { choose() }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.disabled(generators.importing)
        }
        .padding(24).frame(width: 500).fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(generators.importing)
        .onDisappear { generators.clearFailures() }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choose the V.B20 add-on ZIP, extracted folder or built runtime folder.")
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.zip, .folder]
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let source = panel.url else { return }
        generators.importANR(from: source)
    }
}
