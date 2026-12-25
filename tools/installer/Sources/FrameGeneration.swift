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
        mode = installed ? FrameMode(rawValue: String(value?.dropFirst(5) ?? "")) ?? .metalfx : .metalfx
    }

    private func select(_ next: FrameMode) {
        do {
            try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "schema=fsr4.fg.settings.v1\nmode=\(next.rawValue)\n".write(to: settings, atomically: true, encoding: .utf8)
            mode = next
            failure = nil
        } catch {
            failure = error.localizedDescription
            showSetup = true
        }
    }

    var body: some View {
        picker
            .disabled(busy)
            .onAppear { refresh() }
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
                SelectorValue(title: mode.title, detail: mode.detail)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Frame Generation")
            .accessibilityValue(mode.title)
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
                                .opacity(mode == option ? 1 : 0).accessibilityHidden(true)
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
                    .accessibilityAddTraits(mode == option ? .isSelected : [])
                    .onHover { inside in
                        if inside { hovered = option }
                        else if hovered == option { hovered = nil }
                    }
                }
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
