import Cocoa
import SwiftUI
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private lazy var model = Model()
    private var item: NSStatusItem!
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 396, height: 492),
                                  styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
    private var timer: Timer?
    private var iconUpdates: AnyCancellable?
    private var visualizer: MusicVisualizer?
    @Published private var followBeat = !UserDefaults.standard.bool(forKey: "disableBeat")
    private let playbackHints = PassthroughSubject<Bool, Never>()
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
        observeIcon()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(trackChanged), name: .init("com.apple.Music.playerInfo"), object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(trackChanged), name: NSWorkspace.didWakeNotification, object: nil)
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.model.tick() }
        }
        if !model.started || model.error != nil { show() }
    }

    private func observeIcon() {
        let workspace = NSWorkspace.shared
        let reduceMotion = workspace.notificationCenter
            .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .map { _ in workspace.accessibilityDisplayShouldReduceMotion }
            .prepend(workspace.accessibilityDisplayShouldReduceMotion)
        let enabled = model.$started.combineLatest(model.$choices, $followBeat).map { $0 && $1.active && $2 }
        iconUpdates = model.$song.map { $0 != nil }.merge(with: playbackHints)
            .combineLatest(enabled, model.$error, reduceMotion)
            .map { MenuBarIcon(playing: $0, syncing: $1, error: $2, reduceMotion: $3) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.displayIcon($0) }
    }

    private func displayIcon(_ icon: MenuBarIcon) {
        guard let button = item.button else { return }
        visualizer?.stop()
        visualizer = nil
        model.beatStatus = nil
        button.toolTip = "Now Playing"
        button.setAccessibilityLabel("Now Playing")
        button.image = Sorbet.menuBarIcon
        switch icon {
        case .idle:
            break
        case .warning(let message):
            button.toolTip = message
            button.setAccessibilityLabel("Now Playing. " + message)
            button.image = NSImage(systemSymbolName: "exclamationmark.circle", accessibilityDescription: message)
        case .animated:
            if #available(macOS 14.2, *) {
                visualizer = MusicVisualizer(button: button) { [weak self] in self?.model.beatStatus = $0 }
            }
        }
    }

    @objc private func trackChanged(_ notification: Notification) {
        guard model.started else { return }
        // Update the icon immediately, ahead of the debounced profile sync.
        if model.choices.active,
           let playing = MenuBarIcon.playbackHint(notification.userInfo?["Player State"] as? String) {
            playbackHints.send(playing)
        }
        model.refresh(afterChange: true)
    }

    @objc private func clicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(withTitle: "Now Playing…", action: #selector(show), keyEquivalent: "").target = self
            if #available(macOS 14.2, *) {
                let beat = menu.addItem(withTitle: "Follow the Beat", action: #selector(toggleBeat), keyEquivalent: "")
                beat.target = self
                beat.state = followBeat ? .on : .off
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

    @objc private func toggleBeat() {
        followBeat.toggle()
        UserDefaults.standard.set(!followBeat, forKey: "disableBeat")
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
        if quit { visualizer?.stop() }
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
