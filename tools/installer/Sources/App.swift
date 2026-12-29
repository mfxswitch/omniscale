import AppKit
import ServiceManagement
import Sparkle
import SwiftUI

@main
struct OmniScaleApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow
    @State private var model = InstallerModel()
    @State private var plugin = NotProtonController(library: NativeLibrary())
    @State private var confirmUninstall = false
    private var overrides: MFXSwitchController { delegate.overrides }

    var body: some Scene {
        let _ = delegate.openLauncher = openWindow
        let _ = delegate.upscalers = plugin.library.upscalers
        let _ = delegate.hasPendingChanges = { [model, plugin] in
            model.activity != nil || plugin.busy || plugin.library.upscalers.writing
        }
        Window(AppInstallation.appName, id: "main") {
            ContentView(model: model, activity: delegate.activity, appUpdates: delegate.appUpdates, overrides: overrides, plugin: plugin)
                .onChange(of: delegate.activity.hosts.map(\.session), initial: true) {
                    plugin.library.refreshConfirmations()
                }
                .onChange(of: plugin.library.notProtonGames, initial: true) { _, games in
                    delegate.updateGameTitles(games)
                }
                .alert("Uninstall the NotProton plugin?", isPresented: $confirmUninstall) {
                    Button("Uninstall", role: .destructive) { plugin.change(.remove) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This removes the plugin for all NotProton games. Your games and NotProton will stay installed.")
                }
                .frame(minWidth: 600, minHeight: 560)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    // Pick up CrossOver or bottles installed meanwhile.
                    if !model.busy { model.refresh() }
                }
        }
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .defaultSize(width: 640, height: 720)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                if delegate.appUpdates.supported {
                    Button("Check for Updates…") { delegate.appUpdates.checkNow() }
                }
            }
            CommandGroup(after: .appSettings) {
                Toggle("Launch at Login", isOn: Binding(
                    get: { delegate.login.enabled },
                    set: { delegate.login.setEnabled($0) }
                ))
                if delegate.appUpdates.supported {
                    Toggle("Automatically Install App Updates", isOn: Binding(
                        get: { delegate.appUpdates.automatic },
                        set: { delegate.appUpdates.setAutomatic($0) }
                    ))
                }
                Toggle("Automatically Update Plugins", isOn: Binding(
                    get: { PluginUpdates.shared.enabled },
                    set: { PluginUpdates.shared.setEnabled($0) }
                ))
            }
            CommandMenu("Plugins") {
                Button("Manage Upscalers…") {
                    delegate.openLauncher?(id: "main")
                    plugin.library.upscalers.showing = true
                }
                Button("Manage Frame Generators…") { delegate.openLauncher?(id: "framegen") }
                Button("Manage Weights…") { delegate.openLauncher?(id: "weights") }
                Divider()
                Button("Benchmark Upscalers…") { delegate.openLauncher?(id: "benchmark") }
                Divider()
                Button(delegate.activity.capture.active ? "Stop Capture" : "Capture Upscaler Inputs  ⌃⌥⌘C") {
                    delegate.activity.capture.toggle()
                }
                .disabled(delegate.activity.hosts.isEmpty && !delegate.activity.capture.active)
                Button("Show Captures in Finder") {
                    do {
                        try FileManager.default.createDirectory(at: InputCapture.folder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(InputCapture.folder)
                    } catch { NSApp.presentError(error) }
                }
            }
            CommandMenu("Integrations") {
                Button("Copy Steam Launch Option") { plugin.library.copySteamOption() }
                    .disabled(!plugin.library.launch.ready)
                if !plugin.library.steamBackups.isEmpty {
                    Menu("Restore Steam Launch Options") {
                        ForEach(plugin.library.steamBackups) { backup in
                            Button("Steam account \(backup.account) · \(backup.date.formatted(date: .abbreviated, time: .standard))…") {
                                plugin.library.reviewSteamOptions(account: backup.account, restore: backup)
                            }
                        }
                        Divider()
                        Button("Show Backups in Finder") {
                            NSWorkspace.shared.open(plugin.library.steamMigration.backups)
                        }
                    }
                }
                Button("Uninstall NotProton Plugin…") {
                    delegate.openLauncher?(id: "main")
                    confirmUninstall = true
                }
                .disabled(!plugin.canUninstall || plugin.busy || model.busy)
                Section {
                    if overrides.isDefault {
                        Text("\(AppInstallation.appName) Is the Default")
                    } else {
                        Button("Make Default") {
                            if case .other = overrides.provider.current {
                                delegate.openLauncher?(id: "main")
                            }
                            overrides.makeDefault()
                        }
                        .disabled(!overrides.canMakeDefault)
                    }
                    Button("Unregister OmniScale") {
                        overrides.unregister()
                    }
                    .disabled(overrides.registration != .ours || !overrides.canManageRegistry)
                } header: {
                    Text(verbatim: "MFXSwitch")
                }
            }
            CommandGroup(replacing: .help) {
                Link(String(localized: "OmniScale Guide"), destination: ContentView.guideURL)
            }
        }
        Window("Upscaler Benchmark", id: "benchmark") {
            BenchmarkView(library: plugin.library)
        }
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .windowResizability(.contentSize)
        Window("Frame Generators", id: "framegen") {
            FrameGeneratorView(generators: overrides.generators)
        }
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .defaultSize(width: 600, height: 450)
        Window("Weight Manager", id: "weights") {
            WeightManager(plugins: plugin.library.upscalers)
        }
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .defaultSize(width: 820, height: 520)
    }
}

@MainActor
@Observable
final class LoginItem {
    private(set) var enabled = SMAppService.mainApp.status == .enabled

    func refresh() {
        enabled = SMAppService.mainApp.status == .enabled
    }

    func setEnabled(_ value: Bool) {
        let service = SMAppService.mainApp
        defer { refresh() }
        do {
            if !value {
                try service.unregister()
            } else if service.status != .requiresApproval {
                try service.register()
            }
            if value && service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch {
            if value && service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            } else {
                NSAlert(error: error).runModal()
            }
        }
    }
}

@MainActor
@Observable
final class ActivityMonitor {
    let capture = InputCapture()
    var hosts: [HookActivity] = []
    var titles: [String: String] = [:]
}

// Separate from plugin updaters. Only official stable builds contain a feed.
@MainActor @Observable
final class AppUpdates: NSObject, SPUUpdaterDelegate {
    let supported = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil
    private var updater: SPUUpdater?
    private(set) var automatic = false
    private static let dismissedKey = "DismissedAutomaticUpdatesNotice"
    private var dismissed = UserDefaults.standard.bool(forKey: dismissedKey)
    var shouldOffer: Bool { updater != nil && !dismissed && !automatic }

    func dismissOffer() {
        dismissed = true
        UserDefaults.standard.set(true, forKey: Self.dismissedKey)
    }

    func setAutomatic(_ enabled: Bool) {
        updater?.automaticallyDownloadsUpdates = enabled
        dismissOffer()
    }

    func checkNow() {
        guard let updater, updater.canCheckForUpdates else { return }
        updater.checkForUpdates()
    }

    // Sparkle couples automatic downloads with silent installation on quit.
    // Keep daily discovery enabled even when installation is manual.
    private static let promptedKey = "LastAppUpdatePromptVersion"

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        guard updateCheck == .updatesInBackground, !updater.automaticallyDownloadsUpdates,
              UserDefaults.standard.string(forKey: Self.promptedKey) == item.versionString else { return }
        throw CocoaError(.userCancelled)
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice,
                 forUpdate item: SUAppcastItem, state: SPUUserUpdateState) {
        if choice != .install && !updater.automaticallyDownloadsUpdates {
            UserDefaults.standard.set(item.versionString, forKey: Self.promptedKey)
        }
    }

    @ObservationIgnored private var observer: NSKeyValueObservation?

    func start() {
        guard updater == nil, supported else { return }
        let driver = AppUpdateDriver(hostBundle: .main, delegate: nil)
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        do { try updater.start() }
        catch {
            NSAlert(error: error).runModal()
            return
        }
        self.updater = updater
        observer = updater.observe(\.automaticallyDownloadsUpdates, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.automatic = self?.updater?.automaticallyDownloadsUpdates == true }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var openLauncher: OpenWindowAction?
    var hasPendingChanges: () -> Bool = { false }
    let login = LoginItem()
    let appUpdates = AppUpdates()
    let overrides = MFXSwitchController()
    let activity = ActivityMonitor()
    private var installations: [UInt32: URL] = [:]
    private let scanner = GameActivityScanner()
    private var discovery: SandboxDiscovery?
    private var statusItem: NSStatusItem?
    private final class StatusDot: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    private var statusDot: StatusDot?

    weak var upscalers: UpscalerPlugins?

    private func monitorActivity() {
        Task { [weak self] in
            self?.upscalers?.refresh()
        }
        // Keep polling when the launcher window closes and only the menu item remains.
        Task { [weak self] in
            while !Task.isCancelled {
                guard let scanner = self?.scanner, let folders = self?.installations else { return }
                let hosts = await scanner.snapshot(installations: folders)
                guard let self else { return }
                if hosts != activity.hosts {
                    for host in hosts where host.steamRoute != nil && !activity.hosts.contains(where: {
                        $0.id == host.id && $0.steamID == host.steamID && $0.steamRoute == host.steamRoute
                    }) {
                        let launch = NativeLaunch(contents: Bundle.main.bundleURL.appendingPathComponent("Contents"))
                        host.rememberSteamSetup(options: launch.steamOptions)
                    }
                    activity.hosts = hosts
                    activity.capture.update(hosts)
                    updateIndicator()
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func updateGameTitles(_ games: [NotProtonGame]) {
        installations = Dictionary(uniqueKeysWithValues: games.compactMap { game in
            UInt32(game.id).map { ($0, game.installation) }
        })
        activity.titles = Dictionary(uniqueKeysWithValues: games.map { ($0.id, $0.name) })
        updateIndicator()
    }

    private func updateIndicator() {
        guard let button = statusItem?.button, let dot = statusDot else { return }
        let state = HookActivity.indicator(for: activity.hosts)
        dot.isHidden = state == nil
        let ring = state == .recent
        let color = state == .loaded ? NSColor.systemYellow : NSColor.systemGreen
        dot.layer?.backgroundColor = ring ? nil : color.cgColor
        dot.layer?.borderWidth = ring ? 1.5 : 0.5
        dot.layer?.borderColor = (ring ? color : NSColor.black.withAlphaComponent(0.35)).cgColor
        let summary = activity.hosts.map { host in
            let upscaling = host.secondsSinceFrame != nil || host.frameGeneration == nil ? host.message : nil
            return [host.displayName(titles: activity.titles), upscaling, host.frameGeneration?.message]
                .compactMap { $0 }.joined(separator: " · ")
        }.joined(separator: "\n")
        button.toolTip = summary.isEmpty ? AppInstallation.appName : summary
        button.setAccessibilityLabel(summary.isEmpty ? AppInstallation.appName : AppInstallation.appName + ". " + summary)
    }

    // Keep AppKit's responder-chain shortcuts available in fields and sheets.
    // SwiftUI can rebuild the main menu when a different window becomes key.
    private func simplifyMainMenu() {
        guard let menu = NSApp.mainMenu else { return }
        for item in menu.items where !item.isHidden {
            guard item.title == String(localized: "Edit") || item.title == String(localized: "View") else { continue }
            item.allowsKeyEquivalentWhenHidden = true
            item.isHidden = true
        }
    }

    @objc private func windowBecameKey(_ notification: Notification) {
        simplifyMainMenu()
        guard let window = notification.object as? NSWindow,
              window.isSheet || window === NSApp.modalWindow,
              !(window is NSSavePanel) else { return }
        window.preventsApplicationTerminationWhenModal = false
    }

    // Let Quit finish automatically once an in-flight installation or file write completes.
    private var quitPending = false
    func applicationWillTerminate(_ notification: Notification) { activity.capture.shutdown() }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard hasPendingChanges() || overrides.generators.importing else { return .terminateNow }
        // Keep the normal event loop running so main-actor completion handlers
        // can finish even while the sheet is open.
        if !quitPending {
            quitPending = true
            finishQuitWhenIdle()
        }
        return .terminateCancel
    }

    private func finishQuitWhenIdle() {
        let pending = withObservationTracking {
            hasPendingChanges() || overrides.generators.importing
        } onChange: { [weak self] in
            Task { @MainActor in self?.finishQuitWhenIdle() }
        }
        if !pending {
            quitPending = false
            NSApp.terminate(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        login.refresh()
        overrides.refresh()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showLauncher()
        return false
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = NSImage(named: "ControllerTemplate") ?? NSImage(systemSymbolName: "gamecontroller", accessibilityDescription: nil)
        icon?.isTemplate = true
        item.button?.image = icon
        if let button = item.button {
            // Keep the glyph a template so the system can adapt it to the wallpaper.
            let dot = StatusDot()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 3
            dot.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(dot)
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 6),
                dot.heightAnchor.constraint(equalToConstant: 6),
                dot.centerXAnchor.constraint(equalTo: button.centerXAnchor, constant: 8),
                dot.centerYAnchor.constraint(equalTo: button.centerYAnchor, constant: button.isFlipped ? -5 : 5)
            ])
            statusDot = dot
        }
        item.button?.target = self
        item.button?.action = #selector(showLauncher)
        statusItem = item
        updateIndicator()
    }

    @objc private func showLauncher() {
        NSApp.activate()
        openLauncher?(id: "main")
    }

    /// `--snapshot <png>`: render the window once the checks finish, then quit
    /// (README screenshots).
    func applicationDidFinishLaunching(_ notification: Notification) {
        simplifyMainMenu()
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
        let arguments = CommandLine.arguments
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.eventID == kAEOpenApplication &&
            event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if !atLogin && !arguments.contains("--snapshot") {
            Task {
                if await offerMoveToApplications() {
                    NSApp.terminate(nil)
                } else {
                    finishLaunch(atLogin: false, arguments: arguments)
                }
            }
            return
        }
        finishLaunch(atLogin: atLogin, arguments: arguments)
    }

    private func offerMoveToApplications() async -> Bool {
        do {
            guard let install = try AppInstallation(source: Bundle.main.bundleURL) else { return false }
            let alert = NSAlert()
            alert.messageText = String(localized: "Move \(AppInstallation.appName) to Applications?")
            alert.informativeText = String(localized: "Some sandboxed games can only load \(AppInstallation.appName) from /Applications. \(AppInstallation.appName) will reopen there.")
            if install.replacesApp {
                alert.informativeText += "\n\n" + String(localized: "This will replace the existing copy of \(AppInstallation.appName) in Applications.")
                alert.addButton(withTitle: String(localized: "Move and Replace"))
            } else {
                alert.addButton(withTitle: String(localized: "Move to Applications"))
            }
            alert.addButton(withTitle: String(localized: "Continue Here")).keyEquivalent = "\u{1b}"
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
            if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.path == install.destination.path }) {
                let warning = NSAlert()
                warning.messageText = String(localized: "Quit the copy of \(AppInstallation.appName) in Applications before replacing it.")
                warning.runModal()
                return false
            }
            try await install.installAndOpen { destination in
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.createsNewApplicationInstance = true
                _ = try await NSWorkspace.shared.openApplication(at: destination, configuration: configuration)
            }
            return true
        } catch {
            let warning = NSAlert(error: error)
            warning.messageText = String(localized: "Couldn’t move \(AppInstallation.appName) to Applications. You can keep using it here.")
            warning.runModal()
            return false
        }
    }

    private func finishLaunch(atLogin: Bool, arguments: [String]) {
        overrides.start()
        if !arguments.contains("--snapshot") {
            appUpdates.start()
            installStatusItem()
            discovery = SandboxDiscovery(scanner: scanner)
            monitorActivity()
        }
        if atLogin {
            // The window normally supplies Steam metadata. Avoid scanning for DLSS at login.
            Task {
                let games = await Task.detached(priority: .utility) {
                    NativeGames.notProtonGames(scanForDLSS: false)
                }.value
                updateGameTitles(games)
            }
            return
        }
        openLauncher?(id: "main")
        guard let index = arguments.firstIndex(of: "--snapshot"), index + 1 < arguments.count else { return }
        let path = arguments[index + 1]
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            // The frame view includes the window background behind the content.
            guard let content = NSApp.windows.first(where: \.isVisible)?.contentView,
                  let view = content.superview ?? Optional(content),
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let written = (try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))) != nil
            exit(written ? 0 : 1)
        }
    }
}

@MainActor
@Observable
final class MFXSwitchController {
    let generators = FrameGenerators()
    let provider = MFXSwitch(support: .applicationSupportDirectory,
        runtime: MFXSwitch.bundledRuntime(in: Bundle.main.bundleURL))
    private(set) var registration = MFXSwitch.Entry.missing
    private(set) var current = MFXSwitch.Entry.missing
    private(set) var failure: String?
    var pending: String?
    private var started = false

    var conflict: Bool {
        switch registration {
        case .blocked, .other: true
        case .missing, .ours, .previousCopy: false
        }
    }
    var isDefault: Bool { current == .ours && registration == .ours }
    var registryHelperReady: Bool {
        let tool = MFXSwitch.registryTool(for: AppInstallation.appName)
        return provider.registryProtected && MFXSwitch.protectedItem(tool, type: S_IFREG)
    }
    var canManageRegistry: Bool {
        registryHelperReady && provider.runtime.path == "/Applications/\(AppInstallation.appName).app/Contents/Resources/MFXSwitch"
    }
    var canMakeDefault: Bool {
        started && canManageRegistry && !conflict && current != .blocked && !isDefault
    }

    func start() {
        guard !started else { return }
        started = true
        if CommandLine.arguments.contains("--snapshot") { refresh(); return }
        refresh()
        generators.prepareDefaults()
        updateANR()
        #if !MFXSWITCH_TEST_EMPTY_WEIGHTS
        if FileManager.default.isWritableFile(atPath: provider.directory.appendingPathComponent("weights/sha256").path) {
            perform { try provider.installSharedWeights() }
        }
        #endif
    }

    /// An app update can bring new ANR code. The user's converted model is reused.
    private func updateANR() {
        guard provider.hasANR else { return }
        Task {
            do { try await generators.updateANR() }
            catch { failure = error.localizedDescription }
        }
    }

    func refresh() {
        registration = provider.registration
        current = provider.current
    }

    func perform(_ action: () throws -> Void) {
        do { try action(); failure = nil }
        catch { failure = error.localizedDescription }
        refresh()
    }

    func makeDefault(replacing approved: String? = nil) {
        refresh()
        if approved == nil, case .other(let path) = current {
            pending = path
            return
        }
        authorize(select: true, previous: approved)
    }

    func unregister() {
        authorize(select: false, previous: nil)
    }

    // Execute only the installed root-owned command. No untrusted path is
    // interpolated into AppleScript or the shell, even for a foreign default.
    private func authorize(select: Bool, previous: String?) {
        guard canManageRegistry else { refresh(); return }
        let tool = MFXSwitch.registryTool(for: AppInstallation.appName)
        let token = previous.map { Data($0.utf8).base64EncodedString() } ?? "-"
        let action = select ? "select " + token : "unregister"
        let source = "do shell script \"'\(tool.path)' \(action)\" with administrator privileges"
        var error: NSDictionary?
        failure = nil
        if NSAppleScript(source: source)?.executeAndReturnError(&error) == nil,
           (error?["NSAppleScriptErrorNumber"] as? Int) != -128 {
            failure = error?["NSAppleScriptErrorMessage"] as? String ??
                String(localized: "Couldn’t update game integration. Run the OmniScale installer again.")
        }
        refresh()
    }

    func reveal() {
        NSWorkspace.shared.activateFileViewerSelecting([provider.provider])
    }
}
