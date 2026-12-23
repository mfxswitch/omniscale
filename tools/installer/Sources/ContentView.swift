import AppKit
import SwiftUI

struct ContentView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var model: InstallerModel
    let activity: ActivityMonitor
    let appUpdates: AppUpdates
    @Bindable var overrides: MFXSwitchController
    @Binding var showANRSetup: Bool
    let plugin: NotProtonController
    private var library: NativeLibrary { plugin.library }
    @State private var setup: LibraryItem?
    @State private var launchGuide: NotProtonGame?
    @State private var confirmRunning: Bottle?
    @State private var confirmRemove: Bottle?

    static let guideURL = URL(string: "https://github.com/mfxswitch/omniscale/blob/main/docs/PLAY.md")!

    var body: some View {
        VStack(spacing: 0) {
            header
            if Chip.warnsAboutPerformance(library.mode) && library.upscalers.plugin(for: library.mode)?.available == true {
                Label {
                    Text("FSR 4 may run slowly on this Mac without GPU tensor acceleration. Try “Use system default” for better performance.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 10)
                .background(Color.orange.opacity(0.1))
            }
            Divider()
            Form {
                ForEach(library.steamUpdates) { plan in
                    HStack {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Some Steam games are still using FSR4Mac. Update them to use OmniScale?")
                                    .fixedSize(horizontal: false, vertical: true)
                                if library.steamUpdates.count > 1 {
                                    Text("Steam account \(plan.account)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } icon: { Image(systemName: "exclamationmark.triangle") }
                        Spacer()
                        Button("Update Launch Options…") { library.reviewSteamOptions(account: plan.account) }
                            .disabled(!library.launch.ready)
                    }
                }
                NotProtonSection(plugin: plugin)
                if let bottle = model.bottles.first(where: \.needsRuntimeUpdate) {
                    HStack {
                        Label("Update OmniScale support for CrossOver", systemImage: "exclamationmark.triangle")
                        Spacer()
                        Button("Setup") { openSetup(.bottle(bottle)) }
                    }
                }
                if !overrides.registryHelperReady {
                    Text("Run the OmniScale installer to finish setting up game integration.")
                } else if !overrides.canManageRegistry {
                    if Bundle.main.bundleURL.path.hasPrefix("/Applications/") {
                        Text("For game integration, restore the app to /Applications/\(AppInstallation.appName).app or reinstall OmniScale.")
                    } else {
                        Text("OmniScale is running outside /Applications. Move it there or reinstall OmniScale to enable game integration.")
                    }
                } else if overrides.canMakeDefault {
                    Section("Game Integration") {
                        HStack(spacing: 12) {
                            Text("Use \(AppInstallation.appName) by default for compatible games on this Mac?")
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Button("Make Default") { overrides.makeDefault() }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                } else if overrides.conflict {
                    Section("Game Integration") {
                        Text("Another app is registered as OmniScale. Check its location in Finder.")
                        Button("Show in Finder") { overrides.reveal() }
                    }
                } else if overrides.current == .blocked {
                    Text("The default path is occupied by a file or folder. It will be left alone.")
                }
                if let failure = overrides.failure { Text(failure).foregroundStyle(.red) }
                ForEach(library.upscalers.sets.filter { !$0.noticeNames.isEmpty }) { set in
                    HStack {
                        Label("Missing weights for \(set.noticeNames.joined(separator: ", "))", systemImage: "exclamationmark.triangle")
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Manage Weights…") {
                            library.upscalers.selectedSet = set.id
                            openWindow(id: "weights")
                        }
                    }
                }
                if appUpdates.shouldOffer {
                    AutomaticUpdatesNotice(updates: appUpdates, plugins: library.upscalers)
                }
                librarySection
            }
            .formStyle(.grouped)
        }
        .modifier(WeightDropTarget(plugins: library.upscalers) {
            openWindow(id: "weights")
        })
        .alert("Use \(AppInstallation.appName) by default for compatible games on this Mac?", isPresented: Binding(get: { overrides.pending != nil }, set: { if !$0 { overrides.pending = nil } }), presenting: overrides.pending) { path in
            Button("Make Default") { overrides.makeDefault(replacing: path) }
            Button("Cancel", role: .cancel) {}
        } message: { path in
            Text("This replaces the current default (\(path)) for all users. The other app will stay installed.")
        }
        .sheet(isPresented: Binding(get: { library.upscalers.showing },
                                     set: { library.upscalers.showing = $0 })) {
            UpscalerPluginView(plugins: library.upscalers)
        }
        .sheet(item: $launchGuide) { game in
            setupSheet(.notProton(game), launching: game)
        }
        .sheet(item: $setup) { item in
            if case .mac(let game) = item, game.signing.unsupported {
                SigningHelp(game: game)
            } else if case .mac(let game) = item, let id = game.steamID, library.launch.ready {
                SteamSetup(game: game, steamID: id, library: library)
            } else {
                setupSheet(item)
            }
        }
        .onChange(of: unavailablePreference, initial: true) { _, previous in
            // Do not overwrite a newer selection made while discovery was running.
            guard let previous, NativeMode.preference() == previous,
                  !CommandLine.arguments.contains("--snapshot") else { return }
            selectMode(.system)
        }
        .onChange(of: library.scanning) { _, scanning in
            if !scanning { plugin.finishedScan() }
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name(ProviderChannels.notifications + ".settingsChanged"))) { _ in
            library.preference = .preference()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            library.refreshSteamOptions()
            library.preference = .preference()
            if !library.upscalers.showing { library.upscalers.refresh() }
            if !plugin.busy { plugin.refresh() }
        }
        .task { library.refreshSteamOptions(); library.upscalers.refresh(); plugin.refresh(); library.refresh(); model.refresh(); await library.probeModes() }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 16) {
            HStack(alignment: .top, spacing: 20) {
                modePicker
                FrameGenerationPicker(overrides: overrides, showSetup: $showANRSetup, busy: model.busy || plugin.busy)
            }
            GameActivityStatus(activity: activity)
        }
        .frame(maxWidth: 580)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 30)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .background {
            LinearGradient(colors: [Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.065),
                                    Color.primary.opacity(0.015)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .overlay(alignment: .topTrailing) {
            if let version = model.payload?.version {
                Text(verbatim: version)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                    .padding(.trailing, 10)
                    .allowsHitTesting(false)
            }
        }
    }

    private var unavailablePreference: NativeMode? {
        guard let preference = library.preference, preference != library.mode else { return nil }
        return preference
    }

    private func selectMode(_ mode: NativeMode) {
        overrides.perform {
            try overrides.provider.setMode(mode)
            library.preference = mode
            library.notice = nil
        }
    }

    private var modePicker: some View {
        UpscalerPicker(library: library, select: selectMode)
            .disabled(model.busy || plugin.busy)
    }

    // MARK: Games and bottles

    private var items: [LibraryItem] {
        LibraryItem.sorted(games: library.visible, steam: library.visibleNotProtonGames, bottles: model.bottles)
    }

    private var librarySection: some View {
        Section {
            HStack {
                Menu {
                    Button("Add Game…") { library.choose() }
                    Button("Add Game Folder…") { library.chooseFolder() }
                    if !library.folders.isEmpty {
                        Menu("Stop Scanning Folder") {
                            ForEach(library.folders, id: \.self) { path in
                                Button(path) { library.forgetFolder(path) }
                            }
                        }
                    }
                    Divider()
                    Button("Choose bottle folder…") {
                        if let bottle = model.chooseBottle() { openSetup(.bottle(bottle)) }
                    }
                    if model.hasMultipleApps {
                        Button("Choose CrossOver…") { model.chooseCrossOver() }
                    }
                } label: { Label("Add", systemImage: "plus") }
                .menuIndicator(.hidden)
                .menuStyle(.borderlessButton)
                .fixedSize()
                Button { library.refresh(); model.refresh() } label: {
                    Label("Refresh List", systemImage: "arrow.clockwise")
                }
                if library.scanning || model.checking { ProgressView().controlSize(.small) }
                Spacer()
                Picker("Filter", selection: Bindable(library).showAll) {
                    Text("Supported Games").tag(false)
                    Text("All").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            .disabled(model.busy || library.scanning)
            if let banner = model.banner {
                BannerView(banner: banner) { model.banner = nil }
            }
            if let message = library.notice {
                Text(message).foregroundStyle(.secondary)
            }
            if items.isEmpty && !library.scanning && !model.checking {
                Text("No matches. Add a game or bottle, or show all candidates.")
                    .foregroundStyle(.secondary)
            }
            ForEach(items) { item in
                libraryRow(item)
                    .listRowInsets(EdgeInsets(top: 2, leading: 4, bottom: 2, trailing: 4))
            }
        } header: {
            Text("Games and bottles")
        }
    }

    private func libraryRow(_ item: LibraryItem) -> some View {
        HStack(spacing: 12) {
            itemLabel(item)
                .help(item.id)
            primaryAction(item)
                .disabled(model.busy || library.scanning || plugin.busy)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .contextMenu {
            if case .mac(let game) = item, game.steamID != nil, !game.signing.unsupported, library.launch.ready {
                Button("Steam Launch Options…") { openSetup(item) }
                    .disabled(model.busy || library.scanning || plugin.busy)
            } else if case .notProton = item {
                Button("Steam Compatibility Settings…") { openSetup(item) }
                    .disabled(model.busy || library.scanning || plugin.busy)
            }
        }
    }

    private var fieldSeparator: some View {
        Text(verbatim: "·").accessibilityHidden(true)
    }

    private func warningField(_ title: LocalizedStringKey) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text(title).foregroundStyle(colorScheme == .dark ? Color.yellow : Color(red: 0.49, green: 0.36, blue: 0))
        }
    }

    private func itemLabel(_ item: LibraryItem) -> some View {
        HStack(spacing: 12) {
            switch item {
            case .mac(let game):
                Image(nsImage: NSWorkspace.shared.icon(forFile: game.id))
                    .resizable().frame(width: 36, height: 36)
            case .notProton:
                Image(systemName: "gamecontroller.fill").font(.title2).frame(width: 36)
            case .bottle:
                Image(systemName: "shippingbox.fill").font(.title2).frame(width: 36)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).fontWeight(.medium).lineLimit(1)
                HStack(spacing: 6) {
                    switch item {
                    case .mac(let game):
                        Text(game.steamID == nil ? "Mac" : "Mac · Steam")
                        fieldSeparator
                        Text(game.temporal ? "MetalFX Temporal detected" : "MetalFX Temporal unconfirmed")
                        if game.signing.unsupported || game.signing == .unknown {
                            fieldSeparator
                            switch game.signing {
                            case .blocked(let hardened, _):
                                warningField(hardened ? "Hardened Runtime" : "Library Validation")
                            case .unknown: Text("Signing unknown")
                            case .ordinary, .hardenedWithExceptions: EmptyView()
                            }
                        }
                    case .notProton(let game):
                        Text("NotProton · Steam")
                        fieldSeparator
                        if game.dlssDetected { Text("DLSS detected") }
                        else { warningField("No upscaler detected") }
                    case .bottle(let bottle):
                        Text("CrossOver bottle")
                        fieldSeparator
                        Text(status(of: bottle))
                            .foregroundStyle(bottle.installed ? (bottle.runtimeCurrent ? Color.green : .orange) : .secondary)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    @ViewBuilder
    private func primaryAction(_ item: LibraryItem) -> some View {
        switch item.action(runtimeReady: library.launch.ready, supportsPlugins: plugin.supported,
                           plugin: plugin.state, steamConfirmed: library.confirmedGames.contains(item.id)) {
        case .setup:
            Button("Setup") {
                if case .notProton(let game) = item, plugin.ready(game) {
                    plugin.error = nil
                    launchGuide = game
                } else { openSetup(item) }
            }.buttonStyle(.bordered)
        case .install:
            Button("Install") { openSetup(item) }.buttonStyle(.borderedProminent)
        case .launch:
            Button("Launch") {
                switch item {
                case .mac(let game):
                    if game.steamID != nil { library.playInSteam(game) }
                    else { library.play(game) }
                case .notProton(let game):
                    if !plugin.play(game) && !plugin.ready(game) {
                        openSetup(item)
                    }
                case .bottle: break
                }
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func openSetup(_ item: LibraryItem) {
        if case .bottle(let bottle) = item {
            model.selectedID = bottle.id
        }
        plugin.error = nil
        setup = item
    }

    private func setupHeight(_ item: LibraryItem) -> CGFloat {
        switch item {
        case .mac: 310
        case .bottle: 520
        case .notProton(let game):
            (plugin.ready(game) ? 380 : 520) + (game.dlssDetected ? 0 : 96)
        }
    }

    private func setupSheet(_ item: LibraryItem, launching: NotProtonGame? = nil) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(item.name).font(.title2.bold()).lineLimit(1)
                Spacer()
                if let launching {
                    SteamDetailsButton(steamID: launching.id) { plugin.error = String(localized: "Could not open Steam.") }
                }
            }.padding()
            Divider()
            Form {
                switch item {
                case .mac:
                    Text("The native runtime is missing. Rebuild the app with the native package.")
                case .notProton(let game):
                    NotProtonSection(plugin: plugin, game: game)
                case .bottle(let bottle):
                    if let selected = model.selected, selected.id == bottle.id {
                        if let banner = model.banner { BannerView(banner: banner) { model.banner = nil } }
                        if !model.requirements.isEmpty && !model.requirementsMet { requirementsSection }
                        Section {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    if selected.installed {
                                        StatusIcon(ok: selected.runtimeCurrent)
                                    }
                                    Text(status(of: selected)).font(.headline)
                                }
                                Text("Enable DLSS Super Resolution in the game to use your selected upscaler.")
                                    .foregroundStyle(.secondary)
                            }
                            actionRow(for: selected)
                            bottleTools
                        }
                        logSection
                    } else {
                        Text("Pick a bottle.")
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                if let launching, plugin.ready(launching) {
                    Button("Cancel", role: .cancel) { launchGuide = nil }.keyboardShortcut(.cancelAction)
                    Button("Launch") {
                        if plugin.play(launching) { launchGuide = nil }
                    }
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Done") { setup = nil; launchGuide = nil }.keyboardShortcut(.cancelAction)
                        .disabled(model.busy || plugin.busy)
                }
            }.padding()
        }
        .frame(width: 560, height: setupHeight(item))
        .interactiveDismissDisabled(model.busy || plugin.busy)
        .alert("A CrossOver bottle is running", isPresented: Binding(get: { confirmRunning != nil }, set: { if !$0 { confirmRunning = nil } }), presenting: confirmRunning) { bottle in
            Button("Install Anyway") {
                if model.selectedID == bottle.id { model.install() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Quit the game and close its bottle first: a bottle reads its settings only when it starts.")
        }
        .alert(item: $confirmRemove) { bottle in
            Alert(title: Text("Remove OmniScale from “\(bottle.name)”?"),
                  message: Text("The bottle goes back to CrossOver's own D3DMetal. Games and saves are not touched."),
                  primaryButton: .destructive(Text("Remove")) { model.restore(bottle) },
                  secondaryButton: .cancel())
        }
    }

    // MARK: Requirements

    private var requirementsSection: some View {
        Section {
            ForEach(model.requirements.filter { !$0.ok }) { requirement in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    StatusIcon(ok: requirement.ok)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(requirement.title)
                        Text(requirement.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    if let fix = requirement.secondaryFix, let title = requirement.secondaryFixTitle {
                        Button(title) { model.fix(fix, for: requirement) }
                            .disabled(model.busy)
                    }
                    if let fix = requirement.fix, let title = requirement.fixTitle {
                        Button(title) { model.fix(fix, for: requirement) }
                            .disabled(model.busy)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Bottle installation")
        }
    }

    // MARK: Bottles

    private func status(of bottle: Bottle) -> String {
        guard bottle.installed else { return String(localized: "OmniScale not installed") }
        if bottle.needsRuntimeUpdate { return String(localized: "CrossOver integration needs an update") }
        return bottle.usesMFXSwitch ? String(localized: "OmniScale installed") :
            String(localized: "Legacy FSR 4 installation · Upgrade available")
    }

    @ViewBuilder
    private func actionRow(for bottle: Bottle) -> some View {
        if let activity = model.activity {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(activity).bold()
                    if !model.step.isEmpty {
                        Text(model.step).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .accessibilityElement(children: .combine)
        } else {
            HStack {
                if let hint = installHint {
                    Text(hint).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if bottle.installed {
                    Button("Remove…", role: .destructive) { confirmRemove = bottle }
                }
                Group {
                    if bottle.needsRuntimeUpdate {
                        Button("Update Integration") { startInstall() }
                            .buttonStyle(.borderedProminent)
                    } else if bottle.installed && bottle.usesMFXSwitch {
                        Button("Reinstall") { startInstall() }
                    } else {
                        Button(bottle.installed ? String(localized: "Upgrade to OmniScale") :
                            String(localized: "Install in “\(bottle.name)”")) { startInstall() }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .disabled(!model.canInstall)
            }
        }
    }

    private var installHint: String? {
        if model.payload == nil { return String(localized: "CrossOver support is missing. Reinstall OmniScale.") }
        if model.selected == nil { return String(localized: "Pick a bottle.") }
        return nil
    }

    private func startInstall() {
        guard case .bottle(let bottle) = setup else { return }
        Task {
            let running = await model.bottleRunning()
            guard setup?.id == LibraryItem.bottle(bottle).id, model.selectedID == bottle.id else { return }
            if running {
                confirmRunning = bottle
            } else {
                model.install()
            }
        }
    }

    // MARK: Log

    private var logSection: some View {
        Section {
            DisclosureGroup("Log", isExpanded: $model.showLog) {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(model.log.isEmpty ? String(localized: "Nothing yet.") : model.log)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(6)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(minHeight: 140, maxHeight: 260)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
                    .onChange(of: model.log) { proxy.scrollTo("end", anchor: .bottom) }
                    .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                }
                HStack {
                    Spacer()
                    Button("Copy Log") { model.copyLog() }
                        .disabled(model.log.isEmpty)
                }
            }
        }
    }

    private var bottleTools: some View {
        HStack(spacing: 12) {
            Button("Show Files") { model.revealFolder() }
                .disabled(!FileManager.default.fileExists(atPath: model.root.path))
            Spacer()
            Link("Guide", destination: Self.guideURL)
        }
        .controlSize(.small)
    }
}

private struct StatusIcon: View {
    let ok: Bool

    var body: some View {
        Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .foregroundStyle(ok ? .green : .orange)
            .accessibilityLabel(ok ? Text("Ready") : Text("Needs attention"))
    }
}

private struct BannerView: View {
    let banner: Banner
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .font(.title3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(banner.title).bold()
                Text(banner.message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if banner.showAppManagement {
                    Button("Open App Management") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles")!)
                    }
                    .padding(.top, 5)
                }
            }
            Spacer()
            Button(action: dismiss) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("Dismiss"))
        }
        .padding(10)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
    }

    private var icon: String {
        switch banner.style {
        case .success: "checkmark.circle.fill"
        case .failure: "xmark.octagon.fill"
        case .info: "info.circle.fill"
        }
    }

    private var color: Color {
        switch banner.style {
        case .success: .green
        case .failure: .red
        case .info: .blue
        }
    }
}

private struct GameActivityStatus: View {
    let activity: ActivityMonitor
    @State private var gamesHeight: CGFloat = 36
    @State private var showHelp = false

    var body: some View {
        VStack(spacing: 14) {
            Divider()
            if activity.hosts.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Circle().fill(.secondary).frame(width: 9, height: 9).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("No game detected").fontWeight(.medium)
                            Spacer()
                            detectionHelp
                        }
                        Text("Any game that is actively using \(AppInstallation.appName) will appear here.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                ScrollView {
                    games.frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { gamesHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(gamesHeight.rounded(.up), 150))
            }
            if let message = activity.capture.message {
                HStack {
                    Text(verbatim: message)
                    Spacer()
                    if let file = activity.capture.saved {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    }
                    if activity.capture.active {
                        Button("Stop Capture") { activity.capture.toggle() }
                    } else {
                        Button { activity.capture.dismiss() } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss")
                    }
                }.font(.callout)
            }
        }
    }

    private var detectionHelp: some View {
        Button { showHelp.toggle() } label: {
            HStack(spacing: 4) {
                Text("Troubleshoot").font(.callout)
                Image(systemName: "questionmark.circle").accessibilityHidden(true)
            }
        }
        .buttonStyle(.link)
        .help("Game detection help")
        .popover(isPresented: $showHelp, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Game detection").font(.headline)
                Text("If your game is running but doesn’t appear here, it probably isn’t using \(AppInstallation.appName). Check the game’s setup below and relaunch it.")
                Text("Games must be launched through NotProton, CrossOver, or \(AppInstallation.appName).")
                Text("To use \(AppInstallation.appName) for upscaling, enable MetalFX Temporal in Mac games or DLSS Super Resolution in compatible Windows games.")
            }
            .frame(width: 300, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
        }
    }

    private var games: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(activity.hosts) { host in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Group {
                        switch host.indicator {
                        case .active: Circle().fill(Color.green)
                        case .recent: Circle().strokeBorder(Color.green, lineWidth: 1.5)
                        case .loaded: Circle().fill(Color.yellow)
                        }
                    }
                        .frame(width: 9, height: 9)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: host.displayName(titles: activity.titles))
                            .fontWeight(.medium).lineLimit(1).help(host.name)
                        Group {
                            if host.secondsSinceFrame != nil || host.frameGeneration == nil {
                                Text(verbatim: host.message)
                            }
                            if let fg = host.frameGeneration {
                                Text(verbatim: fg.message)
                            }
                        }
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct SteamDetailsButton: View {
    let steamID: String
    let onFailure: () -> Void

    var body: some View {
        Button {
            guard let id = UInt32(steamID), id > 0,
                  let url = URL(string: "steam://nav/games/details/\(id)"),
                  NSWorkspace.shared.open(url) else { onFailure(); return }
        } label: {
            Label("Open in Steam", systemImage: "arrow.up.right.square")
        }
    }
}

private struct SteamSetup: View {
    let game: NativeGame
    let steamID: String
    let library: NativeLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: game.id))
                    .resizable().frame(width: 44, height: 44).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(game.name).font(.title2.bold()).lineLimit(1)
                    Text("Launch through Steam").foregroundStyle(.secondary)
                }
                Spacer()
                SteamDetailsButton(steamID: steamID) { failed = true }
            }
            Text("In your Steam library, right-click the game and choose **Properties → General**. Save any existing launch options, then paste this command into **Launch Options**.")
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: library.launch.steamOptions)
                    .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    copied = library.copySteamOption()
                } label: {
                    if copied { Label("Copied", systemImage: "checkmark") }
                    else { Label("Copy Launch Option", systemImage: "doc.on.doc") }
                }
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(for: .seconds(2))
                    copied = false
                }
            }
            .padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            Text("Close Properties, then launch the game and select **MetalFX Temporal** in its graphics settings. You can use **Play** in Steam from now on.")
            if failed { Text("Could not open Steam.").foregroundStyle(.red) }
            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Launch") {
                    guard library.playInSteam(game) else { failed = true; return }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 540).fixedSize(horizontal: false, vertical: true)
    }
}

private struct SigningHelp: View {
    let game: NativeGame
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    private var instructions: String {
        guard case let .blocked(_, missing) = game.signing else { return "" }
        let keys = missing.joined(separator: "\n")
        return [
            String(localized: "Check the installed game for OmniScale compatibility. Leave the original app untouched."),
            game.executable.path,
            String(localized: "1. Check whether you have permission to modify a local test copy. Inspect the app’s signature and entitlements. OmniScale found these missing exceptions:"),
            keys,
            String(localized: "2. A separate test copy may be possible without source code. If the game requires the publisher’s signature or restricted entitlements you cannot retain, request a compatible build from the publisher."),
            String(localized: "3. If authorized, prepare a separately signed test copy. Keep Hardened Runtime enabled and limit any exceptions to those listed above. These exceptions allow external code to load."),
            String(localized: "4. Verify the copy’s signature and entitlements. Choose Add → Add Game… in OmniScale, select the copy, then launch it. Enable MetalFX Temporal in the game and check the activity row in OmniScale.")
        ].joined(separator: "\n\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: game.id))
                    .resizable().frame(width: 48, height: 48).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(game.name).font(.title2.bold()).lineLimit(1)
                    if case .blocked(let hardened, _) = game.signing {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                            Text(hardened ? "Hardened Runtime" : "Library Validation")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Text("This game’s signing settings prevent OmniScale from loading. A developer or coding agent can try to follow the instructions below to create a compatible build.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "chevron.left.forwardslash.chevron.right").foregroundStyle(.secondary)
                    Text("Developer instructions").font(.headline)
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(instructions, forType: .string)
                    } label: {
                        if copied { Label("Copied", systemImage: "checkmark") }
                        else { Label("Copy instructions", systemImage: "doc.on.doc") }
                    }
                    .controlSize(.small)
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(for: .seconds(2))
                        copied = false
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                Divider()
                ScrollView {
                    Text(verbatim: instructions)
                        .font(.system(size: 12, design: .monospaced))
                        .lineSpacing(3).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
                .background(.background)
            }
            .background(.quaternary.opacity(0.4))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .onExitCommand { dismiss() }
        .padding(22)
        .frame(width: 590, height: 540)
    }
}

struct SelectorHeading: View {
    let title: Text
    let symbol: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(.tint).accessibilityHidden(true)
            title
        }
        .font(.subheadline.weight(.semibold))
        .frame(height: 16)
    }
}

struct SelectorValue: View {
    let title: Text
    let detail: Text

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                title.font(.body.weight(.medium))
                detail.font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            Image(systemName: "chevron.up.chevron.down").font(.caption.bold())
        }
        .padding(.horizontal, 3)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }
}

private struct UpscalerPicker: View {
    let library: NativeLibrary
    let select: (NativeMode) -> Void
    @State private var expanded = false
    @State private var highlighted: NativeMode?
    @FocusState private var keyboardActive: Bool

    private var plugins: [UpscalerPlugin] {
        library.upscalers.installed.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    @State private var contentHeight: CGFloat = 0

    private struct Section {
        let title: LocalizedStringKey
        let modes: [NativeMode]
    }

    private var sections: [Section] {
        let installed = plugins
        let recommended = UpscalerPlugin.recommendedModes(in: installed, hasNeuralAccelerators: Chip.hasNeuralAccelerators)
        let reduced = [NativeMode.liteRG, .fullRG].filter { mode in
            installed.contains { $0.mode == mode }
        }
        let others = installed.map(\.mode).filter { !recommended.contains($0) && !reduced.contains($0) }
        return [
            Section(title: "Recommended Upscalers", modes: recommended + [.system]),
            Section(title: "Reduced Grid", modes: reduced),
            Section(title: "Other Upscalers", modes: others),
            Section(title: "MetalFX", modes: [.v3, .v4, .bbr])
        ].filter { !$0.modes.isEmpty }
    }

    private func available(_ mode: NativeMode) -> Bool {
        if mode == .system { return true }
        if [.v3, .v4, .bbr].contains(mode) {
            return library.variants.contains(mode)
        }
        return library.upscalers.plugin(for: mode)?.available == true
    }

    private func title(_ mode: NativeMode) -> Text {
        if mode == .system { return Text("Use system default") }
        return Text(verbatim: library.upscalers.plugin(for: mode)?.displayName ?? mode.name)
    }

    private func detail(_ mode: NativeMode) -> Text {
        if let plugin = library.upscalers.plugin(for: mode) {
            if !plugin.available { return Text(plugin.status) }
            if plugins.contains(where: { $0.displayName == plugin.displayName && $0.id != plugin.id }) {
                return plugin.identifierText()
            }
        } else if !available(mode) {
            return Text(library.probing ? "Checking GPU…" : "Unavailable")
        }
        switch mode {
        case .full: return Text("Full neural model")
        case .lite: return Text("Compact neural model")
        case .fullRG: return Text("Full model on a smaller grid")
        case .liteRG: return Text("Compact model on a smaller grid")
        case .system:
            if let system = library.systemVariant { return Text(verbatim: system.name) }
            return Text("Let macOS choose the upscaler")
        case .v3, .v4, .bbr:
            if mode == library.systemVariant { return Text("Current system default") }
            return mode == .bbr ? Text("Neural reconstruction") : Text("Temporal reconstruction")
        case .plugin(let id):
            return library.upscalers.plugin(for: mode)?.identifierText() ?? Text(verbatim: id)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            SelectorHeading(title: Text("Upscaler"), symbol: "arrow.up.left.and.arrow.down.right")
            Button { expanded.toggle() } label: {
                SelectorValue(title: title(library.mode),
                              detail: library.upscalers.plugin(for: library.mode)?.experimental == true
                                ? Text("Experimental") : detail(library.mode))
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Upscaler")
            .accessibilityValue(title(library.mode))
        }
        .frame(maxWidth: .infinity)
        .popover(isPresented: $expanded, arrowEdge: .bottom) {
            choices
        }
    }

    private var choices: some View {
        let groups = sections
        return ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(groups.indices, id: \.self) { index in
                        if index > 0 { Divider().padding(.vertical, 4) }
                        Text(groups[index].title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary).padding(.leading, 30)
                        ForEach(groups[index].modes, id: \.self) { mode in row(mode).id(mode) }
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: contentHeight > 0 ? min(contentHeight.rounded(.up), 560) : 420)
            .onChange(of: highlighted) { _, mode in
                if let mode { reader.scrollTo(mode) }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 14)
        .frame(width: 300)
        .focusable()
        .focused($keyboardActive)
        .focusEffectDisabled()
        .onAppear {
            highlighted = nil
            keyboardActive = true
        }
        .onKeyPress(keys: [.return, .space]) { _ in
            choose(highlighted ?? library.mode)
            return .handled
        }
        .onExitCommand { expanded = false }
        .onMoveCommand { direction in
            guard direction == .up || direction == .down else { return }
            let modes = groups.flatMap(\.modes).filter(available)
            let index = modes.firstIndex(of: highlighted ?? library.mode) ?? (direction == .up ? 0 : -1)
            highlighted = modes[(index + (direction == .up ? -1 : 1) + modes.count) % modes.count]
        }
    }

    private func choose(_ mode: NativeMode) {
        guard available(mode) else { return }
        expanded = false
        if mode != library.mode { select(mode) }
    }

    private func row(_ mode: NativeMode) -> some View {
        let selected = library.mode == mode
        let enabled = available(mode)
        return Button { choose(mode) } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.body.bold()).foregroundStyle(Color.accentColor)
                    .frame(width: 14).opacity(selected ? 1 : 0).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        title(mode)
                        if library.upscalers.plugin(for: mode)?.experimental == true { ExperimentalBadge() }
                        Spacer()
                        if Chip.warnsAboutPerformance(mode) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                .help("FSR 4 may run slowly on this Mac without GPU tensor acceleration. Try “Use system default” for better performance.")
                        }
                    }
                    .fontWeight(selected ? .semibold : .medium)
                    detail(mode).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(highlighted == mode ? Color.accentColor.opacity(0.14) : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onContinuousHover { phase in
            switch phase {
            case .active:
                if enabled && highlighted != mode { highlighted = mode }
            case .ended:
                if highlighted == mode { highlighted = nil }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(!enabled)
    }
}

private struct AutomaticUpdatesNotice: View {
    let updates: AppUpdates
    let plugins: UpscalerPlugins
    @State private var confirming = false
    @State private var includePlugins = true

    var body: some View {
        HStack {
            Label("Do you want to install app updates automatically?", systemImage: "arrow.triangle.2.circlepath")
            Spacer()
            Button("No") { updates.setAutomatic(false) }
            Button("Yes") {
                includePlugins = plugins.automaticChoice ?? true
                confirming = true
            }
        }
        .sheet(isPresented: $confirming) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Install app updates automatically?").font(.headline)
                Toggle("Automatically Install App Updates", isOn: .constant(true))
                    .toggleStyle(.checkbox)
                    .disabled(true)
                Toggle("Automatically Update Plugins", isOn: $includePlugins)
                    .toggleStyle(.checkbox)
                HStack {
                    Spacer()
                    Button("Cancel") { confirming = false }.keyboardShortcut(.cancelAction)
                    Button("Enable") {
                        confirming = false
                        plugins.setAutomaticUpdates(includePlugins)
                        updates.setAutomatic(true)
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 350, alignment: .leading)
            .padding(24)
        }
    }
}
