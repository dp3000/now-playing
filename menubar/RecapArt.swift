import AppKit

// Draw the 800-point Sorbet card off the main thread with local resources.
private func color(_ v: Int, _ opacity: CGFloat = 1) -> NSColor {
    .init(
        srgbRed: CGFloat(v >> 16) / 255, green: CGFloat((v >> 8) & 255) / 255,
        blue: CGFloat(v & 255) / 255, alpha: opacity)
}

struct RecapArt {
    private let brand: NSImage
    private let record: NSImage
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private let full: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]

    init(resources: URL) throws {
        func image(_ name: String) throws -> NSImage {
            guard let image = NSImage(contentsOf: resources.appendingPathComponent(name)), image.isValid else {
                throw Problem("Missing recap artwork. Reinstall Now Playing and try again.")
            }
            return image
        }
        brand = try image("Sorbet.png")
        record = try image("SorbetRecord.png")
    }

    func render(_ recap: Recap, to folder: URL) throws {
        try paint(recap.summaryImage, in: folder, height: 580) { mainCard(recap) }
    }

    private func paint(_ image: RecapImage, in folder: URL, height: CGFloat, _ draw: () -> Void) throws {
        let failure = Problem("Couldn't draw the recap image.")
        for scale: CGFloat in [2, 1.5, 1] {
            let data = try autoreleasepool {
                guard
                    let ctx = CGContext(
                        data: nil, width: Int(800 * scale), height: Int(height * scale),
                        bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { throw failure }
                ctx.translateBy(x: 0, y: CGFloat(ctx.height))
                ctx.scaleBy(x: scale, y: -scale)
                ctx.interpolationQuality = .high
                ctx.setShouldSmoothFonts(false)
                NSGraphicsContext.saveGraphicsState()
                defer { NSGraphicsContext.restoreGraphicsState() }
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
                draw()
                guard let raw = ctx.makeImage(),
                    let data = NSBitmapImageRep(cgImage: raw).representation(using: .png, properties: [:])
                else { throw failure }
                return data
            }
            if data.count < 5_000_000 {
                try data.write(to: folder.appendingPathComponent(image.id))
                return
            }
        }
        throw failure
    }

    private let ink = color(0x29152e), muted = color(0x684e70)
    private let hair = color(0x402545, 0.13)
    private let colors = [0xff1473, 0xff8c00, 0x00d985, 0x00a6ff, 0xad17ff].map { color($0) }
    private func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        .init(x: x, y: y, width: w, height: h)
    }
    private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { .init(x: x, y: y) }
    private var cg: CGContext { NSGraphicsContext.current!.cgContext }
    private func area(_ r: CGRect, _ col: NSColor, _ rad: CGFloat = 0) {
        cg.setFillColor(col.cgColor)
        cg.addPath(CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil))
        cg.fillPath()
    }
    private func ball(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ c: NSColor) {
        cg.setFillColor(c.cgColor)
        cg.fillEllipse(in: rect(x - r, y - r, 2 * r, 2 * r))
    }
    private func ring(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ w: CGFloat, _ c: NSColor) {
        cg.setStrokeColor(c.cgColor)
        cg.setLineWidth(w)
        cg.strokeEllipse(in: rect(x - r, y - r, 2 * r, 2 * r))
    }
    private func faded(_ col: NSColor, _ a: CGFloat) -> NSColor { col.withAlphaComponent(a) }
    private func gradient(_ shades: [NSColor], _ from: CGPoint, _ to: CGPoint, _ loc: [CGFloat]? = nil) {
        let gr = CGGradient(colorsSpace: space, colors: shades.map { $0.cgColor } as CFArray, locations: loc)!
        cg.drawLinearGradient(gr, start: from, end: to, options: full)
    }
    private func glow(
        _ x: CGFloat, _ y: CGFloat, _ d: CGFloat, _ shade: NSColor, _ a: CGFloat = 1, _ aspect: CGFloat = 1
    ) {
        cg.saveGState()
        cg.translateBy(x: x, y: y)
        cg.scaleBy(x: 1, y: aspect)
        let cols = [a, a * 0.64, a * 0.21, 0].map { faded(shade, $0).cgColor }
        let gr = CGGradient(colorsSpace: space, colors: cols as CFArray, locations: [0, 0.35, 0.7, 1])!
        cg.drawRadialGradient(gr, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: d, options: [])
        cg.restoreGState()
    }
    private func photo(_ im: NSImage, _ r: CGRect, _ a: CGFloat = 1) {
        im.draw(
            in: r, from: .zero, operation: .sourceOver, fraction: a, respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high])
    }
    private func font(_ size: CGFloat, _ w: NSFont.Weight, _ style: NSFontDescriptor.SystemDesign) -> NSFont {
        let f = NSFont.systemFont(ofSize: size, weight: w)
        return NSFont(descriptor: f.fontDescriptor.withDesign(style) ?? f.fontDescriptor, size: size) ?? f
    }

    // Fit unusually long names without colliding with the neighboring column.
    // The transcript always retains the complete Music metadata.
    @discardableResult
    private func text(
        _ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ weight: NSFont.Weight,
        _ col: NSColor, _ kern: CGFloat = 0, _ align: CGFloat = 0, _ width: CGFloat = 10000,
        _ style: NSFontDescriptor.SystemDesign = .rounded
    ) -> CGFloat {
        func build(_ string: String, _ scale: CGFloat) -> NSAttributedString {
            NSAttributedString(
                string: string,
                attributes: [
                    .font: font(size * scale, weight, style),
                    .foregroundColor: col, .kern: kern * scale,
                ])
        }
        var str = build(text, 1)
        if str.size().width > width {
            let scale = max(0.72, width / str.size().width)
            str = build(text, scale)
            if str.size().width > width {
                var short = String(text.prefix(80))
                repeat {
                    short.removeLast()
                    str = build(short + "…", scale)
                } while str.size().width > width && !short.isEmpty
            }
        }
        let bounds = str.size()
        str.draw(at: point(x - align * bounds.width, y - bounds.height / 2))
        return bounds.width
    }

    private func lockup(_ x: CGFloat, _ y: CGFloat, _ s: CGFloat, _ tint: NSColor) {
        photo(brand, rect(x - 2 * s, y - 24 * s, 48 * s, 48 * s))
        text("Now Playing", x + 54 * s, y, 25 * s, .bold, tint, -0.83 * s)
    }

    private func album(_ x: CGFloat, _ y: CGFloat, _ size: CGFloat) {
        let k = size / 480
        let cx = x + size * 0.493
        let cy = y + size * 0.502
        cg.saveGState()
        cg.setShadow(offset: .init(width: 1, height: -6), blur: 27 * k, color: color(0x532248, 0.24).cgColor)
        photo(record, rect(x, y, size, size))
        cg.restoreGState()
        ring(cx, cy, 95 * k, 0.7, color(0x844986, 0.21))
        photo(brand, rect(cx - 36 * k, cy - 85 * k, 72 * k, 72 * k))
        text("MY RECAP", cx, cy + 35 * k, 15.3 * k, .heavy, ink, 1.45 * k, 0.5)
        text("SIDE  A", cx, cy + 58 * k, 11 * k, .bold, muted, 1.25 * k, 0.5)
    }
    private func mainCard(_ recap: Recap) {
        gradient([color(0xfffcf9), color(0xfff3fc), color(0xeeeaff)], point(35, 400), point(775, 10))
        glow(305, -40, 370, color(0xffcddc), 0.64)
        glow(491, 247, 266, color(0xffb465), 0.45)
        glow(691, 361, 349, color(0x7af5df), 0.53)
        glow(19, 335, 250, color(0xcab2ff), 0.29)
        album(412, -70, 475)
        lockup(45, 49, 1.03, ink)
        text(recap.date.uppercased(), 46, 125, 17, .heavy, color(0x9d3156), 1.62, 0, 347)
        text(recap.duration, 38, 198, 105, .heavy, ink, -4.9, 0, 341)
        text("\(recap.playCount)   ·   \(recap.artistCount)", 46, 275, 29, .semibold, ink, -0.65, 0, 346)
        let panel = rect(20, 331, 760, 229)
        cg.saveGState()
        cg.setShadow(offset: .init(width: 0, height: -4), blur: 22, color: color(0x3b2058, 0.08).cgColor)
        area(panel, color(0xfffeff, 0.965), 29)
        cg.restoreGState()
        area(rect(396, 361, 1, 165), hair)
        text(recap.rankingTitle.uppercased(), 48, 372, 16.5, .heavy, muted, 1.65)
        text("PLAYS", 364, 372, 14.5, .bold, muted, 1.25, 1)
        for (i, artist) in recap.top.enumerated() {
            let y = 419 + CGFloat(i) * 46
            let tone = [0xbd1359, 0xa94300, 0x056451][i]
            ball(65, y, 16.5, faded(colors[i], 0.144))
            text("\(i+1)", 65, y - 0.5, 19, .bold, color(tone), 0, 0.5)
            text(artist.name, 97, y - 0.5, 25.5, .bold, ink, -0.71, 0, 199)
            text(String(artist.count), 363, y, 25.5, .semibold, ink, -0.7, 1)
        }
        text(recap.repeats > 1 ? "ON REPEAT" : "FIRST TRACK", 430, 372, 16.5, .heavy, muted, 1.65)
        text(recap.favorite.title, 429, 416, 30, .bold, ink, -0.83, 0, 323)
        text(recap.favorite.artist, 430, 452, 23.5, .medium, muted, -0.4, 0, 320)
        let c = color(0xb42551)
        if let arr = symbol(recap.repeats > 1 ? "repeat" : "music.note", c) {
            photo(arr, rect(427, 488, 34, 32))
        }
        text(recap.repeats == 1 ? "1 play" : "\(recap.repeats) plays", 466, 503, 24, .bold, c, -0.5)
    }

    private func symbol(_ name: String, _ tone: NSColor) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 36, weight: .bold))?
            .withSymbolConfiguration(.init(paletteColors: [tone]))
    }
}
