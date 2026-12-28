// Artwork for X. No credentials, network access or third-party graphics libraries required.
import AppKit

func render(_ file: String, _ width: Int, _ height: Int, draw: () -> Void) throws {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current?.imageInterpolation = .high
    NSColor.black.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    draw()
    NSGraphicsContext.restoreGraphicsState()
    let bytes = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.91])!
    try bytes.write(to: URL(fileURLWithPath: file), options: .atomic)
}

func label(_ text: String, at x: CGFloat, midY: CGFloat, width: CGFloat, size: CGFloat,
           weight: NSFont.Weight, ink: NSColor, tracking: CGFloat = 0) {
    var pts = size
    let clean = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    while true {
        let font = NSFont.systemFont(ofSize: pts, weight: weight)
        let line = NSAttributedString(string: clean, attributes: [.font: font, .kern: tracking,
            .foregroundColor: ink, .paragraphStyle: style])
        if line.size().width <= width || pts <= min(size, 36) {
            let h = ceil(line.size().height)
            line.draw(in: NSRect(x: x, y: midY - h/2, width: width, height: h+1))
            return
        }
        pts -= 1
    }
}

func hueOf(_ image: NSImage) -> CGFloat {
    guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return 0.5 }
    var weights = [Double](repeating: 0, count: 24)
    for i in 0..<24 {
        for j in 0..<24 {
            guard let c = rep.colorAt(x: i*rep.pixelsWide/24, y: j*rep.pixelsHigh/24)?.usingColorSpace(.sRGB) else { continue }
            let sat = Double(c.saturationComponent)
            weights[Int(c.hueComponent*24)%24] += sat*sat*Double(c.brightnessComponent)
        }
    }
    guard let strong = weights.max(), strong > 3, let bin = weights.firstIndex(of: strong) else { return 0.5 }
    return (CGFloat(bin)+0.5)/24
}

func record(_ accent: NSColor) {
    func disc(_ r: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn: NSRect(x: 1188-r, y: 250-r, width: r*2, height: r*2))
    }
    NSColor(white: 0.05, alpha: 1).setFill()
    disc(173).fill()
    NSGraphicsContext.saveGraphicsState()
    disc(170).addClip()
    let shine = [0.04, 0.13, 0.045, 0.21, 0.055, 0.09].map { NSColor(white: $0, alpha: 1) }
    NSGradient(colors: shine)!.draw(in: disc(170).bounds, angle: 65)
    for i in stride(from: 65, through: 168, by: 3) {
        let groove = disc(CGFloat(i))
        groove.lineWidth = i % 7 == 0 ? 1.6 : 0.7
        NSColor(white: 0.7, alpha: 0.19).setStroke()
        groove.stroke()
    }
    accent.setFill()
    disc(56).fill()
    NSColor(white: 0.04, alpha: 1).setFill()
    disc(6).fill()
    NSGraphicsContext.restoreGraphicsState()
}

let args = CommandLine.arguments
guard args.count == 5, let cover = NSImage(contentsOfFile: args[1]),
      cover.size.width > 0, cover.size.height > 0 else {
    fputs("Usage: XArtwork cover-file output-directory title artist\n", stderr)
    exit(1)
}
let side = min(cover.size.width, cover.size.height)
let crop = NSRect(x: (cover.size.width-side)/2, y: (cover.size.height-side)/2, width: side, height: side)
func sleeve(in rect: NSRect) {
    cover.draw(in: rect, from: crop, operation: .sourceOver, fraction: 1)
}
let hue = hueOf(cover)
let accent = NSColor(srgbRed: 0.74, green: 1, blue: 0.89, alpha: 1)
    .blended(withFraction: 0.85, of: NSColor(hue: hue, saturation: 0.53, brightness: 1, alpha: 1))!
try render(args[2]+"/Avatar.jpg", 400, 400) {
    sleeve(in: NSRect(x: 0, y: 0, width: 400, height: 400))
}
try render(args[2]+"/Header.jpg", 1500, 500) {
    let bg = NSRect(x: 0, y: 0, width: 1500, height: 500)
    NSGradient(colors: [NSColor(white: 0.045, alpha: 1),
                        NSColor(hue: hue, saturation: 0.52, brightness: 0.15, alpha: 1),
                        NSColor(hue: hue, saturation: 0.67, brightness: 0.48, alpha: 1)])!
        .draw(in: bg, angle: 8)
    record(accent)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowBlurRadius = 28
    shadow.shadowOffset = NSSize(width: 5, height: -12)
    shadow.shadowColor = .black.withAlphaComponent(0.58)
    shadow.set()
    let jacket = NSRect(x: 852, y: 92, width: 316, height: 316)
    NSColor.black.setFill()
    jacket.fill()
    NSGraphicsContext.restoreGraphicsState()
    sleeve(in: jacket)
    NSColor.white.withAlphaComponent(0.15).setStroke()
    NSBezierPath(rect: jacket.insetBy(dx: 0.5, dy: 0.5)).stroke()
    // X also center-crops 3:1 banners to 2.5:1. Keep text clear of both edges and the avatar.
    accent.setFill()
    for (i, h) in [14, 26, 38, 21, 30, 12].enumerated() {
        let bar = NSRect(x: 196+i*10, y: 380-h/2, width: 6, height: h)
        NSBezierPath(roundedRect: bar, xRadius: 3, yRadius: 3).fill()
    }
    label("NOW PLAYING", at: 272, midY: 380, width: 600, size: 24, weight: .bold, ink: accent, tracking: 5)
    label(args[3], at: 192, midY: 288, width: 610, size: 85, weight: .bold, ink: .white, tracking: -1.4)
    label(args[4], at: 196, midY: 200, width: 606, size: 45, weight: .medium, ink: accent)
}
