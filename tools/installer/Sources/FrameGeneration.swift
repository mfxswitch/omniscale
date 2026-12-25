import SwiftUI
import UniformTypeIdentifiers

private enum FrameMode: String {
    case metalfx, anr, anr3x

    var detail: Text {
        switch self {
        case .metalfx: Text("MetalFX frame interpolation")
        case .anr: Text("One generated frame")
        case .anr3x: Text("Two generated frames")
        }
    }

    var title: Text {
        switch self {
        case .metalfx: Text("Use system default")
        case .anr: Text(verbatim: "ANR 2×")
        case .anr3x: Text("ANR 3× (Experimental)")
        }
    }
}

struct FrameGenerationPicker: View {
    @State private var mode = FrameMode.metalfx
    @State private var generators: [FrameGeneratorPlugin] = []
    @State private var selected: FrameGeneratorPlugin?
    @State private var installed = false
    @State private var expanded = false
    @State private var hovered: FrameMode?
    let overrides: MFXSwitchController
    @State private var showSetup = false
    let busy: Bool
    private var importing: Bool { overrides.importingANR }
    @State private var failure: String?
    private let settings = Payload.installRoot.appendingPathComponent("dist/crossover/fg-settings.conf")

    private func refresh() {
        installed = overrides.provider.hasANR
        let text = try? String(contentsOf: settings, encoding: .utf8)
        let value = text?.split(separator: "\n").first { $0.hasPrefix("mode=") }
        generators = FrameGeneratorPlugin.inventory().filter { !$0.isANR }
        selected = generators.first { value == "mode=" + $0.selector }
        mode = installed ? FrameMode(rawValue: String(value?.dropFirst(5) ?? "")) ?? .metalfx : .metalfx
    }

    private func select(_ next: FrameMode, plugin: FrameGeneratorPlugin? = nil) {
        do {
            try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "schema=fsr4.fg.settings.v1\nmode=\(plugin?.selector ?? next.rawValue)\n".write(to: settings, atomically: true, encoding: .utf8)
            mode = next
            selected = plugin
            failure = nil
        } catch {
            failure = error.localizedDescription
            showSetup = true
        }
    }

    private func installGenerator() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose a frame generator (.mfxplugin)")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let item = try FrameGeneratorPlugin.inspect(url)
            guard !item.isANR else { showSetup = true; return }
            let alert = NSAlert()
            alert.messageText = String(localized: "Install this frame generator?")
            alert.informativeText = [item.manifest.name + " " + item.manifest.version, item.manifest.id,
                "SHA-256 " + item.id,
                String(localized: "This plugin runs native code inside games. Its publisher has not been verified. Only install plugins you trust.")
            ].joined(separator: "\n\n")
            alert.addButton(withTitle: String(localized: "Cancel"))
            alert.addButton(withTitle: String(localized: "Install"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            try item.install()
            refresh()
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    var body: some View {
        picker
            .disabled(busy)
            .onAppear { refresh() }
            .onChange(of: importing) { refresh() }
            .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name(ProviderChannels.notifications + ".settingsChanged"))) { _ in
                refresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
            .sheet(isPresented: $showSetup, onDismiss: { failure = nil }) { setup }
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 7) {
            SelectorHeading(title: Text("Frame Generation"), symbol: "square.stack.3d.forward.dottedline")
            Button { expanded.toggle() } label: {
                SelectorValue(title: selected.map { Text(verbatim: $0.manifest.name + " 2×") } ?? mode.title,
                              detail: selected == nil ? mode.detail : Text("Experimental plugin"))
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Frame Generation")
            .accessibilityValue(selected.map { Text(verbatim: $0.manifest.name) } ?? mode.title)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .popover(isPresented: $expanded, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(installed ? [FrameMode.metalfx, .anr, .anr3x] : [.metalfx, .anr], id: \.self) { option in
                    let opensSetup = !installed && option == .anr
                    Button {
                        expanded = false
                        if opensSetup {
                            showSetup = true
                        } else {
                            select(option)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                .opacity(selected == nil && mode == option ? 1 : 0).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                opensSetup ? Text(verbatim: "ANR") : option.title
                                (opensSetup ? Text("Set Up ANR…") : option.detail)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(8)
                        .background(hovered == option ? Color.accentColor.opacity(0.14) : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected == nil && mode == option ? .isSelected : [])
                    .onHover { inside in
                        if inside { hovered = option }
                        else if hovered == option { hovered = nil }
                    }
                }
                Divider()
                ForEach(generators) { item in
                    HStack {
                        Button {
                            expanded = false
                            select(.metalfx, plugin: item)
                        } label: {
                            Label {
                                Text(verbatim: item.manifest.name + " 2× · " + item.manifest.version)
                            } icon: {
                                Image(systemName: "checkmark").opacity(selected?.id == item.id ? 1 : 0)
                            }
                        }.buttonStyle(.plain)
                        Spacer()
                        Button {
                            do {
                                try FileManager.default.removeItem(at: item.url)
                                if selected?.id == item.id { select(.metalfx) }
                                refresh()
                            } catch { NSAlert(error: error).runModal() }
                        } label: { Image(systemName: "trash") }.help("Remove plugin")
                    }.padding(6)
                }
                Button("Install Frame Generator…") {
                    expanded = false
                    installGenerator()
                }.padding(6)
            }
            .frame(width: 254).padding(8)
            .onAppear { hovered = nil }
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("ANR Frame Generation", systemImage: "rectangle.stack").font(.title2.bold())
            if !installed {
                VStack(alignment: .leading, spacing: 8) {
                    Link("Download ANR FG-V.B20 (ZIP)", destination: URL(string: "https://github.com/apex-compute/ANR/releases/download/FG-V.B20/anr-fg-V.B20-addon.zip")!)
                    Text("Choose **Import ANR…** and select the downloaded ZIP or its extracted folder. OmniScale handles the conversion.")
                }
                Divider()
            }
            if importing {
                HStack { ProgressView().controlSize(.small); Text("Importing ANR…") }
            } else if let failure {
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
                Button("Done") { showSetup = false }.keyboardShortcut(.defaultAction)
            }.disabled(importing)
        }
        .padding(24).frame(width: 500).fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(importing)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choose the V.B20 add-on ZIP, extracted folder or built runtime folder.")
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.zip, .folder]
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let source = panel.url else { return }
        overrides.importingANR = true
        failure = nil
        let destination = overrides.provider.anrDirectory
        Task {
            defer { overrides.importingANR = false; refresh() }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try ANRRuntime.install(from: source, into: destination)
                    try ANRPlugin.assemble(from: destination.appendingPathComponent("current"))
                }.value
            } catch ANRRuntime.Failure.conversion {
                failure = String(localized: "Conversion failed. Choose the complete anr-fg-V.B20-addon.zip or its extracted folder.")
            } catch ANRRuntime.Failure.compiler {
                failure = String(localized: "Metal could not compile the ANR shaders. The previous runtime is unchanged.")
            } catch ANRRuntime.Failure.unmanaged {
                failure = String(localized: "Another file occupies the ANR installation path. No files were replaced.")
            } catch {
                if error is DecodingError || error is ANRRuntime.Failure || (error as? CocoaError)?.code == .fileReadNoSuchFile {
                    failure = String(localized: "Choose the complete anr_runtime_v20 output folder. The runtime is missing, damaged or incompatible.")
                } else {
                    failure = error.localizedDescription
                }
            }
        }
    }
}
