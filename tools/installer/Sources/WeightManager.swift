import SwiftUI

struct WeightDropTarget: ViewModifier {
    let plugins: UpscalerPlugins
    var onImport: (() -> Void)? = nil
    @State private var dropTargeted = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .dropDestination(for: URL.self, isEnabled: !plugins.busy) { urls, _ in
                plugins.importFiles(urls, completion: onImport)
            }
            .dropConfiguration { _ in DropConfiguration(operation: .copy) }
            .onDropSessionUpdated { session in
                dropTargeted = session.phase == .entering || session.phase == .active
            }
            .overlay {
                if dropTargeted && !plugins.busy {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.accentColor.opacity(0.08))
                        .strokeBorder(Color.accentColor, lineWidth: 3)
                        .padding(6)
                        .overlay {
                            Label("Drop DLLs, weight files, or weight sets to import", systemImage: "square.and.arrow.down")
                                .font(.headline)
                                .padding()
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        }
                        .allowsHitTesting(false)
                }
            }
    }
}

struct WeightManager: View {
    @Bindable var plugins: UpscalerPlugins
    @State private var choosingExport = false

    var body: some View {
        VStack(spacing: 0) {
            NavigationSplitView {
                List(plugins.sets, selection: $plugins.selectedSet) { set in
                    HStack(spacing: 8) {
                        status(set.complete)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: set.title).lineLimit(2)
                            Group {
                                if set.complete { Text("Installed") }
                                else { Text("Missing or invalid weights") }
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .help(set.id)
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240)
            } detail: {
                if let set = plugins.sets.first(where: { $0.id == plugins.selectedSet }) {
                    detail(set)
                } else {
                    if plugins.sets.isEmpty {
                        Button("Import Weight Set…") { choose(String(localized: "Import Weight Set…")) }
                            .disabled(plugins.busy)
                    } else {
                        Text("Select a weight set.")
                    }
                }
            }
            Divider()
            HStack {
                if plugins.busy { ProgressView().controlSize(.small) }
                if let failure = plugins.weightImportError ?? plugins.failure {
                    ScrollView { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
                        .frame(maxHeight: 64)
                } else if let message = plugins.weightMessage {
                    Text(message)
                }
                Spacer()
                Button("Export Weights…") { choosingExport = true }
                    .confirmationDialog("Which weights do you want to export?", isPresented: $choosingExport, titleVisibility: .visible) {
                        Button("All Weights") { exportWeights(.all) }
                        Button("Used by Installed Plugins") { exportWeights(.installed) }
                            .disabled(!plugins.sets.contains { set in set.files.contains { $0.available == true } })
                        Button("Cancel", role: .cancel) {}
                    }
                Button("Refresh") { plugins.clearWeightResult(); plugins.refresh() }
            }
            .disabled(plugins.busy)
            .padding()
        }
        .frame(minWidth: 720, minHeight: 410)
        .modifier(WeightDropTarget(plugins: plugins))
        .onAppear {
            if plugins.weightMessage == nil && plugins.weightImportError == nil { plugins.refresh() }
        }
        .onDisappear { plugins.clearWeightResult() }
    }

    private func status(_ available: Bool) -> some View {
        Image(systemName: available ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .foregroundStyle(available ? Color.green : Color.orange)
            .accessibilityLabel(available ? Text("Installed") : Text("Missing or invalid weights"))
    }

    private func detail(_ set: WeightSet) -> some View {
        let sources = set.dllSources
        let missing = set.files.filter { $0.available != true }
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(verbatim: set.title).font(.title.bold())
                if set.complete {
                    Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else if !sources.isEmpty {
                    ForEach(sources, id: \.self) { dll in
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 32) { dllColumns(dll) }
                            VStack(alignment: .leading, spacing: 14) { dllColumns(dll) }
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Missing files").foregroundStyle(.secondary)
                        ForEach(missing, id: \.sha256) { file in
                            Text(verbatim: file.name ?? file.words)
                                .font(.system(.body, design: .monospaced).bold())
                                .textSelection(.enabled)
                        }
                    }
                }
                HStack {
                    if !set.complete && !sources.isEmpty {
                        Button("Import DLL…") { choose(String(localized: "Import DLL…")) }
                            .buttonStyle(.borderedProminent)
                    } else if !set.complete {
                        Button("Import Files…") { choose(String(localized: "Import Files…")) }
                            .buttonStyle(.borderedProminent)
                    }
                    Button("Import Weight Set…") { choose(String(localized: "Import Weight Set…")) }
                }
                .controlSize(.large)
                .disabled(plugins.busy)
                Divider()
                DisclosureGroup("Details") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(verbatim: set.id).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        if set.plugins.isEmpty {
                            Text("No installed plugin requires these weights.")
                        } else {
                            Text("Required by \(set.pluginNames.joined(separator: ", "))")
                        }
                        Text("Required weights").bold()
                        ForEach(set.files, id: \.sha256) { file in
                            HStack(alignment: .top) {
                                status(file.available == true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: [file.name ?? file.words, file.bytes.formatted(.byteCount(style: .file))]
                                        .joined(separator: " · "))
                                    Text(verbatim: file.filename).font(.caption.monospaced())
                                        .foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }
                        }
                        ForEach(sources, id: \.self) { dll in
                            sourceLabel(dll)
                            if let path = dll.path {
                                Text(verbatim: path).font(.caption.monospaced()).textSelection(.enabled)
                            }
                            DisclosureGroup("Known compatible DLLs") {
                                ForEach(dll.builds.indices, id: \.self) { index in
                                    let build = dll.builds[index]
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: [build.filename, build.version].compactMap { $0 }.joined(separator: " · "))
                                        if let digest = build.sha256 {
                                            Text(verbatim: digest).font(.caption.monospaced())
                                                .foregroundStyle(.secondary).textSelection(.enabled)
                                        }
                                    }.padding(.vertical, 4)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 10)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(28)
        }
        .id(set.id)
    }

    @ViewBuilder
    private func sourceLabel(_ dll: DLLSource) -> some View {
        if let url = dll.link, let host = url.host {
            Link(destination: url) {
                VStack(alignment: .leading, spacing: 2) {
                    if let source = dll.source { Text(verbatim: source) }
                    Text(verbatim: host).font(.caption)
                }
            }
            .help(url.absoluteString)
        } else if let source = dll.source {
            Text(verbatim: source)
        }
    }

    @ViewBuilder
    private func dllColumns(_ dll: DLLSource) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Needed DLL").foregroundStyle(.secondary)
            Text(verbatim: dll.filenames.formatted(.list(type: .or)))
                .font(.system(.body, design: .monospaced).bold())
                .textSelection(.enabled)
        }
        if dll.source != nil || dll.link != nil {
            VStack(alignment: .leading, spacing: 6) {
                Text("Source").foregroundStyle(.secondary)
                sourceLabel(dll)
            }
        }
    }

    private func choose(_ title: String) {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = String(localized: "Choose DLLs, weight files, or ZIP weight sets. Matching weights are shared with all accounts.")
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { plugins.importFiles(panel.urls) }
    }

    private func exportWeights(_ scope: UpscalerPlugins.ExportScope) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = AppInstallation.appName + " Weights.zip.weightset"
        panel.message = String(localized: "Save a personal backup. Some weights may have redistribution restrictions.")
        panel.begin { response in
            if response == .OK, let url = panel.url { plugins.exportWeights(scope, to: url) }
        }
    }
}
