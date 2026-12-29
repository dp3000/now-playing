import AppKit

/// Owns one Music-only tap while the menu bar is in playback mode.
@MainActor
final class MusicVisualizer {
    private let button: NSStatusBarButton
    private let status: (String) -> Void
    private let audio = MusicAudioTap()
    private var equalizer: Equalizer?
    private var timer: Timer?
    private var lastSound = CACurrentMediaTime()
    private var waiting = false

    @available(macOS 14.2, *)
    init(button: NSStatusBarButton, status: @escaping (String) -> Void) {
        self.button = button
        self.status = status
        guard let music = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").first else {
            return
        }
        audio.start(pid: music.processIdentifier)
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        audio.stop()
        equalizer?.removeFromSuperview()
        equalizer = nil
        button.image = Sorbet.menuBarIcon
    }

    private func tick() {
        let reading = audio.read()
        if reading.failed {
            stop()
            status("Audio unavailable. Check System Audio Recording.")
            return
        }
        let now = CACurrentMediaTime()
        let levels = reading.levels ?? .zero
        if levels.max() > 0.02 {
            lastSound = now
            if equalizer == nil {
                button.image = nil
                equalizer = Equalizer.attach(to: button)
                status("Following the beat")
                waiting = false
            }
        } else if !waiting && now - lastSound > 3 {
            // Permission denied, unavailable output or an extended silent passage.
            // Keep listening for audio, but never simulate a beat.
            equalizer?.removeFromSuperview()
            equalizer = nil
            button.image = Sorbet.menuBarIcon
            status("Waiting for Music audio")
            waiting = true
        }
        equalizer?.update(levels)
    }
}
