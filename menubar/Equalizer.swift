import AppKit
import QuartzCore

enum MenuBarIcon: Equatable {
    case idle, animated, warning(String)

    init(playing: Bool, syncing: Bool, error: String?, reduceMotion: Bool) {
        if let error {
            self = .warning(error)
        } else {
            self = playing && syncing && !reduceMotion ? .animated : .idle
        }
    }

    static func playbackHint(_ state: String?) -> Bool? {
        switch state {
        case "Playing": return true
        case "Paused", "Stopped": return false
        default: return nil
        }
    }
}

// Keep the bottom of each Sorbet capsule anchored as its frequency band changes.
final class Equalizer: NSView {
    private var levels = BeatMeter.Levels.zero

    func update(_ input: BeatMeter.Levels) {
        guard let layer else { return }
        levels = Self.apply(input, previous: levels, to: layer)
    }

    static func apply(_ input: BeatMeter.Levels, previous: BeatMeter.Levels, to layer: CALayer) -> BeatMeter.Levels {
        var next = BeatMeter.Levels.zero
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in (layer.sublayers ?? []).enumerated() {
            // Snap up on a hit, then ease down for about 120 ms.
            let strength = min(1, max(input[index], previous[index] * 0.76))
            next[index] = strength < 0.01 ? 0 : strength
            bar.bounds.size.height = 3.5 + CGFloat(next[index]) * 12.5
        }
        CATransaction.commit()
        return next
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static func attach(to button: NSView) -> Equalizer {
        let root = makeLayer()
        let view = Equalizer(frame: root.bounds)
        view.layer = root
        view.wantsLayer = true
        view.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(view)
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: root.bounds.width),
            view.heightAnchor.constraint(equalToConstant: root.bounds.height),
            view.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            view.centerYAnchor.constraint(equalTo: button.centerYAnchor)
        ])
        return view
    }

    static func makeLayer() -> CALayer {
        let root = CALayer()
        root.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        let colors: [NSColor] = [
            .init(srgbRed: 1, green: 0.08, blue: 0.45, alpha: 1),
            .init(srgbRed: 1, green: 0.55, blue: 0, alpha: 1),
            .init(srgbRed: 0, green: 0.85, blue: 0.52, alpha: 1),
            .init(srgbRed: 0, green: 0.65, blue: 1, alpha: 1),
            .init(srgbRed: 0.68, green: 0.09, blue: 1, alpha: 1)
        ]
        for (index, color) in colors.enumerated() {
            let bar = CAGradientLayer()
            bar.anchorPoint = CGPoint(x: 0.5, y: 0)
            bar.position = CGPoint(x: 2.5 + CGFloat(index) * 3.75, y: 3)
            bar.bounds.size = CGSize(width: 3.25, height: 3.5)
            bar.cornerRadius = bar.bounds.width / 2
            bar.masksToBounds = true
            let rim = color.blended(withFraction: 0.52, of: .white) ?? color
            let shade = color.blended(withFraction: 0.16, of: .black) ?? color
            bar.colors = [rim.cgColor, color.cgColor, color.cgColor, shade.cgColor, rim.cgColor]
            bar.locations = [0, 0.16, 0.47, 0.83, 1]

            // Clip a fixed reflection to the moving capsule so it keeps its width.
            let gloss = CAGradientLayer()
            gloss.frame = CGRect(x: 0, y: 0, width: bar.bounds.width, height: root.bounds.height)
            gloss.startPoint = CGPoint(x: 0, y: 0.5)
            gloss.endPoint = CGPoint(x: 1, y: 0.5)
            gloss.colors = [0, 0.65, 0, 0, 0.48].map { CGColor(gray: 1, alpha: $0) }
            gloss.locations = [0, 0.22, 0.44, 0.78, 1]
            bar.addSublayer(gloss)
            root.addSublayer(bar)
        }
        return root
    }
}
