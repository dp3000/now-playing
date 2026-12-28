// Menu bar companion for now_playing.py.
//
// - Shows the current track in the menu bar, updating instantly from the players' own
//   track-change notifications, and kicks the sync agent on every change so enabled outputs
//   update right away instead of on the next 20s tick.
// - Left-click: mini player popover (artwork, progress, controls, synced lyrics), which can pop
//   the lyrics out into their own resizable window (LyricsWindow.swift).
// - Right-click: menu with each output's status, Sync Now, Open Log, Quit.
//
// Build: install.sh compiles menubar/*.swift into NowPlaying.app.

import Cocoa
import Combine
import SwiftUI

let maxTitleLength = 40
let popoverSize = NSSize(width: 340, height: 520)

// Player name -> distributed notification it posts on play/pause/track change.
let playerNotifications = [
    ("Music", "com.apple.Music.playerInfo"),
    ("Spotify", "com.spotify.client.PlaybackStateChanged"),
]

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let model = NowPlayingModel()
    private lazy var lyricsWindow = LyricsWindowController(model: model)
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var playing: [String: String] = [:]  // player -> "Title — Artist", for the menu bar title
    private var fallbackTrack: String?           // from state.json until the first notification
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var deactivateObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var snapshotSub: AnyCancellable?
    private var stateWatcher: DispatchSourceFileSystemObject?
    private var stateDirFD: CInt = -1
    private var streamRecheck: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        popover.behavior = .transient
        popover.delegate = self
        let host = NSHostingController(rootView: PopoverView(model: model))
        host.sizingOptions = []  // we set popover.contentSize ourselves; see statusItemClicked
        popover.contentViewController = host
        model.popOut = { [weak self] in self?.popOutLyrics() }

        let center = DistributedNotificationCenter.default()
        for (player, name) in playerNotifications {
            center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] note in
                self?.playerChanged(player, note.userInfo)
            }
        }
        snapshotSub = model.$snapshot.dropFirst().sink { [weak self] snap in
            self?.applySnapshot(snap)
        }
        startStateWatcher()
        fallbackTrack = readJSON(stateURL)["track"] as? String
        render()
    }

    func applicationWillTerminate(_ notification: Notification) {
        streamRecheck?.cancel()
        streamRecheck = nil
        stateWatcher?.cancel()
        stateWatcher = nil
    }

    private func applySnapshot(_ snap: PlayerSnapshot?) {
        fallbackTrack = nil
        if let s = snap, s.isPlaying {
            let label = s.artist.isEmpty ? s.title : "\(s.title) — \(s.artist)"
            if label.isEmpty {
                playing.removeValue(forKey: s.player)
            } else {
                playing[s.player] = label
            }
        } else if let s = snap {
            playing.removeValue(forKey: s.player)
        } else {
            playing.removeAll()
        }
        render()
    }

    private func startStateWatcher() {
        let fd = open(supportDir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        stateDirFD = fd
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            self?.stateFileChanged()
        }
        source.setCancelHandler { [weak self] in
            if let fd = self?.stateDirFD, fd >= 0 {
                close(fd)
                self?.stateDirFD = -1
            }
        }
        stateWatcher = source
        source.resume()
    }

    private func stateFileChanged() {
        let stateTrack = readJSON(stateURL)["track"] as? String
        guard stateTrack != currentTrack else { return }
        let snaps = Players.all.compactMap(Players.snapshot)
        if let active = snaps.first(where: { $0.isPlaying }) {
            applySnapshot(active)
            if model.isOpen { model.refresh() }
        } else if !snaps.isEmpty {
            playing.removeAll()
            fallbackTrack = nil
            render()
        } else {
            playing.removeAll()
            fallbackTrack = stateTrack
            render()
        }
    }

    private var currentTrack: String? {
        playerNotifications.lazy.compactMap { self.playing[$0.0] }.first ?? fallbackTrack
    }

    private func playerChanged(_ player: String, _ info: [AnyHashable: Any]?) {
        streamRecheck?.cancel()
        streamRecheck = nil
        fallbackTrack = nil
        if info?["Player State"] as? String == "Playing" {
            if player == "Music", let s = Players.snapshot("Music") {
                applySnapshot(s)
                model.syncNow()
                model.playerNotification(player, info, snapshot: s)
                if s.isPlaying && s.isStream {
                    let initialKey = s.trackKey
                    let work = DispatchWorkItem { [weak self] in
                        guard let self = self, let fresh = Players.snapshot("Music"),
                              fresh.isPlaying, fresh.trackKey != initialKey else { return }
                        self.applySnapshot(fresh)
                        self.model.syncNow()
                        if self.model.isOpen {
                            self.model.refresh()
                        } else {
                            self.model.warmLyrics(for: fresh)
                        }
                    }
                    streamRecheck = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
                }
                return
            }
            if let name = info?["Name"] as? String {
                let artist = info?["Artist"] as? String ?? ""
                playing[player] = artist.isEmpty ? name : "\(name) — \(artist)"
            }
        } else {
            playing.removeValue(forKey: player)
        }
        render()
        model.syncNow()
        model.playerNotification(player, info, snapshot: nil)
    }

    private func render() {
        guard let button = statusItem.button else { return }
        button.image = NSImage(systemSymbolName: "music.quarternote.3", accessibilityDescription: "Now Playing")
        button.imagePosition = .imageLeading
        if let track = currentTrack {
            button.title = " " + (track.count > maxTitleLength ? track.prefix(maxTitleLength - 1) + "…" : track)
        } else {
            button.title = ""
        }
        button.toolTip = currentTrack ?? "Nothing playing"
    }

    // MARK: clicks

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            popover.close()
            statusItem.menu = buildMenu()
            statusItem.button?.performClick(nil)  // shows the menu
            statusItem.menu = nil                 // so the next left-click opens the popover again
        } else if popover.isShown {
            popover.close()
        } else if let button = statusItem.button {
            model.opened()
            // Size the popover before showing it. If SwiftUI resizes it afterwards, AppKit grows the
            // window upward from where it was placed, pushing the top off-screen (seen on external
            // displays that sit higher than the main one). Cap to the room below the menu bar.
            let room = button.window.flatMap { w in w.screen.map { w.frame.minY - $0.visibleFrame.minY - 12 } } ?? popoverSize.height
            popover.contentSize = NSSize(width: popoverSize.width, height: min(popoverSize.height, max(room, 260)))
            if #available(macOS 14.0, *) {
                NSApp.activate()
            } else {
                NSApp.activate(ignoringOtherApps: true)
            }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        if let buttonWindow = statusItem.button?.window, NSApp.currentEvent?.window === buttonWindow {
            return false
        }
        return true
    }

    func popoverWillShow(_ notification: Notification) {
        stopDismissMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            if self?.popover.isShown == true {
                self?.popover.close()
            }
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self = self, self.popover.isShown else { return event }
            let mouse = NSEvent.mouseLocation
            let popoverWindow = self.popover.contentViewController?.view.window
            let buttonWindow = self.statusItem.button?.window
            let inPopover = popoverWindow.map {
                event.window === $0 || event.window?.parent === $0 || $0.frame.contains(mouse)
            } ?? false
            let onButton = buttonWindow.map {
                event.window === $0 || $0.frame.contains(mouse)
            } ?? false
            let inMenu = (event.window?.level ?? .normal) >= .popUpMenu
                || event.window?.className.contains("Menu") == true
            if !inPopover && !onButton && !inMenu {
                self.popover.close()
            }
            return event
        }
        deactivateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            if self?.popover.isShown == true {
                self?.popover.close()
            }
        }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            if self?.popover.isShown == true {
                self?.popover.close()
            }
        }
    }

    func popoverWillClose(_ notification: Notification) {
        stopDismissMonitors()
    }

    func popoverDidClose(_ notification: Notification) {
        stopDismissMonitors()
        model.closed()
    }

    private func stopDismissMonitors() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
        if let monitor = localClickMonitor {
            NSEvent.removeMonitor(monitor)
            localClickMonitor = nil
        }
        if let observer = deactivateObserver {
            NotificationCenter.default.removeObserver(observer)
            deactivateObserver = nil
        }
        if let observer = spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            spaceObserver = nil
        }
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(disabled(currentTrack ?? "Nothing playing"))
        menu.addItem(.separator())
        model.reloadTargets()
        let outputs = model.outputs
        if outputs.isEmpty { menu.addItem(disabled("No status outputs")) }
        for o in outputs { menu.addItem(disabled("\(o.label): \(o.note)")) }
        menu.addItem(.separator())

        let targets = NSMenu()
        targets.autoenablesItems = false
        for target in model.targets {
            let toggle = item(target.menuTitle, #selector(toggleTarget(_:)), "")
            toggle.representedObject = target
            toggle.state = target.enabled ? .on : .off
            toggle.isEnabled = model.pendingTarget == nil
            targets.addItem(toggle)
        }
        menu.addItem(withTitle: "Sync Targets", action: nil, keyEquivalent: "").submenu = targets

        if let target = model.pendingTarget {
            menu.addItem(disabled("Updating \(target.label)…"))
        } else if outputs.isEmpty {
            menu.addItem(disabled("Sync Status Now"))
        } else {
            let sync = NSMenu()
            sync.addItem(item("All Enabled Targets", #selector(syncNow), "s"))
            sync.addItem(.separator())
            for target in outputs {
                let action = item(target.menuTitle, #selector(syncTarget(_:)), "")
                action.representedObject = target
                sync.addItem(action)
            }
            menu.addItem(withTitle: "Sync Status Now", action: nil, keyEquivalent: "").submenu = sync
        }
        if outputs.contains(where: { $0.name == "x-tab" }) {
            menu.addItem(item("Show X Profile Images", #selector(openXImages), ""))
        }
        menu.addItem(.separator())
        let lyrics = item("Show Lyrics", #selector(toggleLyrics), "")
        lyrics.state = model.lyricsEnabled ? .on : .off
        menu.addItem(lyrics)
        menu.addItem(item("Pop Out Lyrics", #selector(popOutLyrics), "o"))
        menu.addItem(item("Open Log", #selector(openLog), "l"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Now Playing", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return menu
    }

    @objc private func popOutLyrics() {
        popover.close()
        lyricsWindow.show()
    }

    @objc private func toggleLyrics() { model.lyricsEnabled.toggle() }
    @objc private func toggleTarget(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? SyncTarget else { return }
        model.setEnabled(!target.enabled, for: target)
    }
    @objc private func syncTarget(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? SyncTarget else { return }
        model.syncNow(target)
    }
    @objc private func syncNow() { model.syncNow() }
    @objc private func openXImages() {
        NSWorkspace.shared.open(supportDir.appendingPathComponent("X Profile"))
    }
    @objc private func openLog() { model.openLog() }

    private func disabled(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    private func item(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)  // menu bar only, no Dock icon
app.run()
