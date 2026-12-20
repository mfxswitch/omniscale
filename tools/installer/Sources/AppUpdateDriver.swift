// SPDX-License-Identifier: MIT
import AppKit
import Sparkle

// Sparkle's userDidMakeChoice delegate is only a notification. Decide before
// replying to the standard alert so a cancelled prompt can't start its installer.
@MainActor
final class AppUpdateDriver: SPUStandardUserDriver {
    enum Approval { case ready, cancelled, failed }
    private var useStandardAuthorization = false

    override func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        super.showUpdateFound(with: item, state: state) { [self] choice in
            reply(installationChoice(choice, stage: state.stage, informational: item.isInformationOnlyUpdate,
                                     approve: approveOwnership))
        }
    }

    func installationChoice(_ choice: SPUUserUpdateChoice, stage: SPUUserUpdateStage,
                            informational: Bool, approve: () -> Approval) -> SPUUserUpdateChoice {
        guard choice == .install, !informational, stage != .installing,
              !useStandardAuthorization else { return choice }
        switch approve() {
        case .ready: return .install
        case .cancelled: return .dismiss
        case .failed:
            // Leave Sparkle's regular authorization available on a later retry.
            useStandardAuthorization = true
            return .dismiss
        }
    }

    private func approveOwnership() -> Approval {
        let app = Bundle.main.bundleURL
        guard let plan = UpdateOwnership.candidate(for: app) else { return .ready }
        let prompt = String(localized: "Allow this account to install this and future OmniScale updates for everyone on this Mac.")
        let source = "do shell script \"\(plan.appleScriptCommand)\" with prompt \"\(prompt)\" with administrator privileges"
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if (error?["NSAppleScriptErrorNumber"] as? Int) == -128 { return .cancelled }
        guard result != nil, error == nil, FileManager.default.isWritableFile(atPath: app.path) else {
            let alert = NSAlert()
            alert.messageText = String(localized: "Couldn’t change update permissions. Check for updates again to install with administrator approval.")
            alert.runModal()
            return .failed
        }
        return .ready
    }
}
