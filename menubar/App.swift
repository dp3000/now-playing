import Cocoa
import SwiftUI
import Combine
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private lazy var model = Model()
    private let recaps = RecapController(archive: RecapArchive(
        root: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/io.github.dp3000.nowplaying/Recaps"),
        resources: Bundle.main.resourceURL ?? Bundle.main.bundleURL))
    private var recapWindow: NSWindow?
    private let updates = Updates()
    private var item: NSStatusItem!
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 432, height: 575),
                                  styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
    private var timer: Timer?
    private var iconUpdates: AnyCancellable?
    private var terminating = false

    // Opening an app from a read-only image or Downloads can prevent future
    // updates. Leave the move and any replacement decision to Finder.
    private func offerInstall() -> Bool {
        let app = Bundle.main.bundleURL
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard app.path.hasPrefix("/Volumes/Now Playing") || app.path.contains("/AppTranslocation/")
              || downloads.map({ app.path.hasPrefix($0.path + "/") }) == true else { return false }
        let alert = NSAlert()
        alert.messageText = "Drag Now Playing to Applications"
        alert.informativeText = "In Finder, drag Now Playing.app to the Applications folder. Open it there so updates can install."
        alert.addButton(withTitle: "Show Applications and Quit")
        alert.addButton(withTitle: "Continue Here")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if offerInstall() { NSApp.terminate(nil); return }
        // The accessory app has no storyboard to install standard editor shortcuts.
        let main = NSMenu()
        let edit = NSMenu(title: "Edit")
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        NSApp.mainMenu = main
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(clicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        window.title = "Now Playing"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.contentView = NSHostingView(rootView: Panel(model: model, recaps: recaps) { [weak self] in
            self?.showRecap()
        })
        window.center()
        model.present = { [weak self] in self?.show() }
        model.onQuit = { [weak self] in self?.finishQuit(restored: $0) }
        updates.start()
        iconUpdates = model.$error.removeDuplicates().sink { [weak self] in self?.displayIcon(error: $0) }
        let sources = PlaybackSources.shared
        sources.onChange = { [weak self] in
            self?.recaps.cancelPoll()
            self?.recaps.tick()
            self?.model.refresh()
        }
        for name in sources.all.compactMap(\.notification) {
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(trackChanged), name: name, object: nil)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(trackChanged), name: NSWorkspace.didWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(suspendRecaps), name: NSWorkspace.willSleepNotification, object: nil)
        UNUserNotificationCenter.current().delegate = self
        recaps.onReady = { recap in
            guard UserDefaults.standard.bool(forKey: "recapReminders") else { return }
            let content = UNMutableNotificationContent()
            content.title = "Your daily recap is ready"
            content.body = "Review \(recap.shortDate) in Now Playing."
            let request = UNNotificationRequest(identifier: "daily-recap", content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { _ in }
        }
        recaps.tick()
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.recaps.tick()
                self?.model.tick()
            }
        }
        if CommandLine.arguments.contains("--show-recap") { showRecap() }
        else if (!model.started && !recaps.enabled) || model.error != nil || recaps.failure != nil { show() }
    }

    private func displayIcon(error: String?) {
        guard let button = item.button else { return }
        if let error {
            button.toolTip = error
            button.setAccessibilityLabel("Now Playing. " + error)
            button.image = NSImage(systemSymbolName: "exclamationmark.circle", accessibilityDescription: error)
        } else {
            button.toolTip = "Now Playing"
            button.setAccessibilityLabel("Now Playing")
            button.image = Sorbet.menuBarIcon
        }
    }

    @objc private func trackChanged(_ notification: Notification) {
        if notification.name == NSWorkspace.didWakeNotification { recaps.suspend() }
        else if !PlaybackSources.shared.handles(notification.name) { return }
        recaps.tick()
        if notification.name == NSWorkspace.didWakeNotification { model.refresh() }
        else if model.started { model.refresh(afterChange: true) }
    }

    @objc private func suspendRecaps() {
        recaps.suspend()
        model.suspendPlayback()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse, withCompletionHandler completion: @escaping () -> Void) {
        Task { @MainActor in
            recaps.selection = recaps.drafts.first(where: { !$0.preview })?.id
            showRecap()
            completion()
        }
    }

    @objc private func showRecap() {
        if recapWindow == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 828, height: 632),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                 backing: .buffered, defer: false)
            panel.title = "Listening Recap"
            panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(rootView: RecapView(controller: recaps))
            panel.center()
            recapWindow = panel
        }
        NSApp.activate(ignoringOtherApps: true)
        recapWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func deleteLocalData() {
        show()
        model.confirmErase = true
    }

    @objc private func clicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(withTitle: "Now Playing…", action: #selector(show), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Listening Recap…", action: #selector(showRecap), keyEquivalent: "").target = self
            menu.addItem(.separator())
            updates.addItems(to: menu)
            if model.canErase {
                menu.addItem(.separator())
                menu.addItem(withTitle: "Delete Local Slack Data…", action: #selector(deleteLocalData),
                             keyEquivalent: "").target = self
            }
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit Now Playing", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil
        } else if window.isKeyWindow && window.isVisible {
            window.orderOut(nil)
        } else { show() }
    }

    @objc func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { model.callback(url) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if item == nil { return .terminateNow }
        if !terminating {
            terminating = true
            model.quit()
        }
        return .terminateLater
    }

    private func finishQuit(restored: Bool) {
        var quit = true
        if !restored {
            let alert = NSAlert()
            alert.messageText = "Couldn’t finish restoring Slack"
            alert.informativeText = "Your status will expire, but your photo may stay changed. Keep Now Playing open to retry."
            alert.addButton(withTitle: "Keep Open")
            alert.addButton(withTitle: "Quit Anyway")
            quit = alert.runModal() == .alertSecondButtonReturn
        }
        terminating = quit
        NSApp.reply(toApplicationShouldTerminate: quit)
    }
}

@main
struct NowPlaying {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
