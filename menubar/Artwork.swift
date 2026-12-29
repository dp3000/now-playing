import SwiftUI

// The build tool passes the full-resolution source. The app loads its bundled copy.
struct Sorbet: View {
    var image = NSImage(named: "Sorbet")
    let size: CGFloat

    var body: some View {
        (image.map { Image(nsImage: $0) } ?? Image(systemName: "waveform"))
            .resizable().interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    @MainActor static let menuBarIcon: NSImage? = {
        guard let icon = NSImage(named: "SorbetMenu") else {
            return NSImage(systemSymbolName: "waveform", accessibilityDescription: "Now Playing")
        }
        icon.isTemplate = false
        icon.accessibilityDescription = "Now Playing"
        return icon
    }()
}

extension Color {
    init(hex: Int) {
        self.init(red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255)
    }
}
