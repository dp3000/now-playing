import AppKit
import Sparkle

@MainActor
final class Updates: NSObject, @preconcurrency SPUStandardUserDriverDelegate {
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: self)
    private var availableVersion: String?

    func start() {
        controller.startUpdater()
    }

    func addItems(to menu: NSMenu) {
        if let availableVersion {
            menu.addItem(withTitle: "Version \(availableVersion) available", action: nil, keyEquivalent: "")
        }
        menu.addItem(withTitle: "Check for Updates…",
                     action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                     keyEquivalent: "").target = controller
        let automatic = menu.addItem(withTitle: "Automatically Check for Updates",
                                     action: #selector(toggleChecks), keyEquivalent: "")
        automatic.target = self
        automatic.state = controller.updater.automaticallyChecksForUpdates ? .on : .off
    }

    @objc private func toggleChecks() {
        controller.updater.automaticallyChecksForUpdates.toggle()
    }

    // Scheduled alerts for menu bar apps can appear behind other windows.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                   state: SPUUserUpdateState) {
        if !state.userInitiated { availableVersion = update.displayVersionString }
    }

    func standardUserDriverWillFinishUpdateSession() {
        availableVersion = nil
    }
}
