import SwiftUI

private extension FrameMode {
    var detail: Text? {
        self == .metalfx ? Text("MetalFX frame interpolation") : nil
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
    let generators: FrameGenerators
    let busy: Bool
    @State private var expanded = false
    @State private var hovered: String?
    @State private var settingUpANR = false

    /// Show the version only to tell apart plugins with the same name.
    private func title(_ item: FrameGeneratorPlugin) -> Text {
        let shared = generators.installed.filter { $0.manifest.name == item.manifest.name }.count > 1
        return Text(verbatim: item.manifest.name + " 2×" + (shared ? " · " + item.manifest.displayVersion : ""))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            SelectorHeading(title: Text("Frame Generation"), symbol: "square.stack.3d.forward.dottedline")
            Button { expanded.toggle() } label: {
                SelectorValue(title: generators.selected.map(title) ?? generators.mode.title,
                              detail: generators.selected == nil ? generators.mode.detail : nil)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Frame Generation")
            .accessibilityValue(generators.selected.map(title) ?? generators.mode.title)
            if generators.needsANR {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Import ANR again to keep using it.").foregroundStyle(.secondary)
                    Button("Set Up ANR…") { settingUpANR = true }.buttonStyle(.link)
                }
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            }
            if let failure = generators.selectionFailure {
                Text(failure).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .popover(isPresented: $expanded, arrowEdge: .bottom) { menu }
        .disabled(busy)
        .onAppear { generators.refresh() }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name(ProviderChannels.notifications + ".settingsChanged"))) { _ in
            generators.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            generators.refresh()
        }
        .sheet(isPresented: $settingUpANR) { ANRSetup(generators: generators) }
    }

    var menu: some View {
        VStack(alignment: .leading, spacing: 2) {
            option(.metalfx)
            if generators.anr != nil {
                option(.anr)
                option(.anr3x)
            } else {
                row("anr", title: Text("Set Up ANR…")) { settingUpANR = true }
            }
            ForEach(generators.installed) { item in
                row(item.id, title: title(item), checked: generators.selected?.id == item.id) {
                    generators.select(.metalfx, plugin: item)
                }
            }
        }
        .frame(width: 254).padding(8)
        .onAppear { hovered = nil }
    }

    private func option(_ mode: FrameMode) -> some View {
        row(mode.rawValue, title: mode.title, detail: mode.detail,
            checked: generators.selected == nil && generators.mode == mode) { generators.select(mode) }
    }

    private func row(_ id: String, title: Text, detail: Text? = nil, checked: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button {
            expanded = false
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                    .opacity(checked ? 1 : 0).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    title
                    detail?.font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(8)
            .background(hovered == id ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(checked ? .isSelected : [])
        .onHover { inside in
            if inside { hovered = id }
            else if hovered == id { hovered = nil }
        }
    }
}
