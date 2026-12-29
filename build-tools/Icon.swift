import SwiftUI

@main
struct Icon {
    @MainActor static func main() throws {
        guard let sorbet = NSImage(contentsOfFile: CommandLine.arguments[1]) else {
            fatalError("Could not load Sorbet artwork")
        }
        let icon = ZStack {
            RoundedRectangle(cornerRadius: 47, style: .continuous)
                .fill(LinearGradient(colors: [.white, Color(hex: 0xebe6ff)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 47, style: .continuous)
                    .strokeBorder(.white.opacity(0.7), lineWidth: 1))
                .frame(width: 216, height: 216)
                .shadow(color: .black.opacity(0.18), radius: 3, y: 3)
            Sorbet(image: sorbet, size: 190)
                .shadow(color: Color(hex: 0x4a2388).opacity(0.15), radius: 4, y: 4)
        }.frame(width: 256, height: 256)
        let renderer = ImageRenderer(content: icon)
        renderer.scale = 4
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            fatalError("App icon rendering failed")
        }
        try png.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
    }
}
