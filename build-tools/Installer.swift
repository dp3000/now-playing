import AppKit

// Native resolution and Retina representations of the Finder background.
// Keep the graphic and the two icon coordinates in installer.py in sync.
let size = NSSize(width: 592, height: 376)
func rgb(_ value: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 255) / 255,
            blue: CGFloat(value & 255) / 255, alpha: 1)
}
func centered(_ text: String, y: CGFloat, font: NSFont, color: Int) {
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: rgb(color)]
    let width = text.size(withAttributes: attributes).width
    text.draw(at: NSPoint(x: ((size.width - width) / 2).rounded(), y: y), withAttributes: attributes)
}

for scale in [1, 2] {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale,
        pixelsHigh: Int(size.height) * scale, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGradient(colors: [rgb(0xfff3f5), rgb(0xfffcff), rgb(0xf1eeff)])!
        .draw(in: NSRect(origin: .zero, size: size), angle: -36)
    let heights: [CGFloat] = [14, 24, 34, 24, 16]
    for (i, color) in [0xff506b, 0xff8a24, 0xffbc19, 0x14b4db, 0x9450f5].enumerated() {
        rgb(color).setFill()
        let h = heights[i]
        NSBezierPath(roundedRect: NSRect(x: 275 + CGFloat(i) * 9, y: 333 - h / 2, width: 6, height: h),
                     xRadius: 3, yRadius: 3).fill()
    }
    let font = NSFont.systemFont(ofSize: 24, weight: .bold)
    let rounded = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 24) }
    centered("Drag Now Playing to Applications", y: 277, font: rounded ?? font, color: 0x2a2336)
    let arrow = NSBezierPath()
    arrow.lineWidth = 7
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.move(to: NSPoint(x: 263, y: 192))
    arrow.line(to: NSPoint(x: 328, y: 192))
    arrow.move(to: NSPoint(x: 307, y: 213))
    arrow.line(to: NSPoint(x: 328, y: 192))
    arrow.line(to: NSPoint(x: 307, y: 171))
    rgb(0xbc2458).setStroke()
    arrow.stroke()
    centered("Then open Now Playing from your Applications folder.", y: 58,
             font: .systemFont(ofSize: 14, weight: .medium), color: 0x62596e)
    NSGraphicsContext.restoreGraphicsState()
    let name = scale == 1 ? "background.png" : "background@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(
        to: URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name))
}
