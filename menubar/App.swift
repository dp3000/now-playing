import Cocoa
import SwiftUI
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private lazy var model = Model()
    private let updates = Updates()
    private var item: NSStatusItem!
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 396, height: 492),
                                  styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
    private var timer: Timer?
    private var iconUpdates: AnyCancellable?
    private var terminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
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
        window.contentView = NSHostingView(rootView: Panel(model: model))
        window.center()
        model.present = { [weak self] in self?.show() }
        model.onQuit = { [weak self] in self?.finishQuit(restored: $0) }
        updates.start()
        iconUpdates = model.$error.removeDuplicates().sink { [weak self] in self?.displayIcon(error: $0) }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(trackChanged), name: .init("com.apple.Music.playerInfo"), object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil)
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.model.tick() }
        }
        if !model.started || model.error != nil { show() }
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

    @objc private func trackChanged(_: Notification) {
        guard model.started else { return }
        model.refresh(afterChange: true)
    }

    @objc private func woke(_: Notification) {
        model.tick()
    }

    @objc private func deleteLocalData() {
        show()
        model.confirmErase = true
    }

    @objc private func clicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(withTitle: "Now Playing…", action: #selector(show), keyEquivalent: "").target = self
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
