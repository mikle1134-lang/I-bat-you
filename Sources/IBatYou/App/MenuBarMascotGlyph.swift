import AppKit

/// Easter-egg menu bar icon: crisp full-quality character holding a 17° left-tilted,
/// high-contrast vector battery whose fill & color track the current charge
/// (green >= 50% or charging + lightning bolt, orange 21-49%, red <= 20%).
///
/// Layers (`sticker`, `body`, `front`) are pre-scaled 1x/2x/3x in `MenuBarMascotArtwork`.
/// The glyph is redrawn only when `percent` or `isCharging` changes, then cached.
@MainActor
enum MenuBarMascotGlyph {
    static let pointSize = NSSize(width: MenuBarMascotArtwork.pointWidth, height: MenuBarMascotArtwork.pointHeight)

    private struct CacheKey: Equatable {
        var percent: Int
        var isCharging: Bool
    }

    private static var cached: (key: CacheKey, image: NSImage)?
    private static var layers: (sticker: NSImage, body: NSImage, front: NSImage)?

    /// Convenience for settings previews when live battery state is not needed.
    static func image() -> NSImage {
        image(percent: 80, isCharging: false)
    }

    static func image(percent: Int, isCharging: Bool) -> NSImage {
        let clamped = min(100, max(0, percent))
        let key = CacheKey(percent: clamped, isCharging: isCharging)
        if let cached, cached.key == key { return cached.image }

        let image = NSImage(size: pointSize)
        image.isTemplate = false
        image.accessibilityDescription = "I bat you"
        // Render only 1x and 2x for live menu bar use (saves >65% bitmap allocation & CoreGraphics work);
        // add 3x only if a >2x backing display is attached.
        let maxBacking = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2.0
        let scales = maxBacking > 2.0 ? [1, 2, 3] : [1, 2]
        for scale in scales {
            if let rep = makeRepresentation(percent: clamped, isCharging: isCharging, scale: scale) {
                image.addRepresentation(rep)
            }
        }
        cached = (key, image)
        return image
    }

    /// Documentation / inspection renders: light + dark mock menu bars at real size, plus an
    /// 8x zoom, at several charge levels.
    static func renderPreviews(to dirURL: URL) throws {
        let levels: [(String, Int, Bool)] = [
            ("100", 100, false),
            ("85", 85, false),
            ("45", 45, false),
            ("20", 20, false),
            ("08", 8, false),
            ("00", 0, false),
            ("60c", 60, true),
            ("100c", 100, true),
        ]

        for (name, percent, charging) in levels {
            let glyph = image(percent: percent, isCharging: charging)
            for (theme, dark) in [("light", false), ("dark", true)] {
                try writePreview(glyph: glyph, label: "\(percent)%", name: "menubar_mascot_\(name)_\(theme)", dark: dark, to: dirURL)
            }
        }

        try writePreview(glyph: image(percent: 85, isCharging: false), label: "85%", name: "8_menubar_glyph_light", dark: false, to: dirURL)
        try writePreview(glyph: image(percent: 85, isCharging: false), label: "85%", name: "8_menubar_glyph_dark", dark: true, to: dirURL)
    }

    private static func writePreview(glyph: NSImage, label: String, name: String, dark: Bool, to dirURL: URL) throws {
        let zoomW = pointSize.width * 8
        let zoomH = pointSize.height * 8
        let canvasW: CGFloat = max(440, zoomW + 240)
        let canvasH: CGFloat = max(212, zoomH + 32)
        let barH: CGFloat = 24
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(canvasW * 4), pixelsHigh: Int(canvasH * 4), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ), let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
        rep.size = NSSize(width: canvasW, height: canvasH)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.cgContext.scaleBy(x: 4, y: 4)
        ctx.imageInterpolation = .high
        let bg = dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.96, alpha: 1)
        let ink = dark ? NSColor.white : NSColor.black
        bg.setFill()
        NSRect(x: 0, y: 0, width: canvasW, height: canvasH).fill()

        glyph.draw(in: NSRect(x: 16, y: 16, width: zoomW, height: zoomH))

        let stripX = 16 + zoomW + 24
        let stripRect = NSRect(x: stripX, y: canvasH - barH - 16, width: 190, height: barH)
        (dark ? NSColor(white: 0.22, alpha: 1) : NSColor(white: 0.86, alpha: 1)).setFill()
        NSBezierPath(roundedRect: stripRect, xRadius: 6, yRadius: 6).fill()
        let gy = stripRect.minY + (barH - pointSize.height) / 2
        glyph.draw(in: NSRect(x: stripRect.minX + 8, y: gy, width: pointSize.width, height: pointSize.height))
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.menuBarFont(ofSize: 0), .foregroundColor: ink]
        NSAttributedString(string: label, attributes: attrs)
            .draw(at: NSPoint(x: stripRect.minX + 8 + pointSize.width + 2, y: stripRect.minY + 4))
        NSGraphicsContext.restoreGraphicsState()

        try rep.representation(using: .png, properties: [:])?
            .write(to: dirURL.appendingPathComponent("\(name).png"))
    }

    // MARK: - Raster

    private static func makeRepresentation(percent: Int, isCharging: Bool, scale: Int) -> NSBitmapImageRep? {
        let pxW = Int((pointSize.width * CGFloat(scale)).rounded())
        let pxH = Int((pointSize.height * CGFloat(scale)).rounded())
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pxW, pixelsHigh: pxH, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        rep.size = pointSize

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high
        ctx.shouldAntialias = true
        ctx.cgContext.setShouldAntialias(true)

        let canvas = NSRect(x: 0, y: 0, width: pointSize.width, height: pointSize.height)
        let packed = loadedLayers()
        packed.sticker.draw(in: canvas, from: .zero, operation: .sourceOver, fraction: 1)
        packed.body.draw(in: canvas, from: .zero, operation: .sourceOver, fraction: 1)
        drawBattery(percent: percent, isCharging: isCharging)
        packed.front.draw(in: canvas, from: .zero, operation: .sourceOver, fraction: 1)
        return rep
    }

    private static func loadedLayers() -> (sticker: NSImage, body: NSImage, front: NSImage) {
        if let layers { return layers }
        func pack(_ b64: [String]) -> NSImage {
            let image = NSImage(size: pointSize)
            for dataB64 in b64 {
                guard let data = Data(base64Encoded: dataB64, options: .ignoreUnknownCharacters),
                      let rep = NSBitmapImageRep(data: data) else { continue }
                rep.size = pointSize
                image.addRepresentation(rep)
            }
            image.isTemplate = false
            return image
        }
        let loaded = (
            sticker: pack([MenuBarMascotArtwork.stickerPng1x, MenuBarMascotArtwork.stickerPng2x, MenuBarMascotArtwork.stickerPng3x]),
            body: pack([MenuBarMascotArtwork.bodyPng1x, MenuBarMascotArtwork.bodyPng2x, MenuBarMascotArtwork.bodyPng3x]),
            front: pack([MenuBarMascotArtwork.frontPng1x, MenuBarMascotArtwork.frontPng2x, MenuBarMascotArtwork.frontPng3x])
        )
        layers = loaded
        return loaded
    }

    // MARK: - Enlarged 17° Left-Tilted Vector Battery Gauge

    private static func drawBattery(percent: Int, isCharging: Bool) {
        let art = MenuBarMascotArtwork.self
        // Convert y-down center into AppKit y-up coordinates.
        let center = CGPoint(
            x: art.batteryCenterX,
            y: art.pointHeight - art.batteryCenterYFromTop
        )
        let bodyW = CGFloat(art.batteryBodyWidth)
        let bodyH = CGFloat(art.batteryBodyHeight)
        let capW = CGFloat(art.batteryCapWidth)
        let capH = CGFloat(art.batteryCapHeight)
        let stroke = CGFloat(art.batteryStroke)
        // Positive radians in y-up rotates counter-clockwise -> top leans LEFT (\)!
        let angle = CGFloat(art.batteryTiltLeftDegrees) * .pi / 180.0

        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: angle)
        ctx.translateBy(x: -center.x, y: -center.y)

        let capOverlap = stroke * 0.28
        let bodyRect = CGRect(x: center.x - bodyW / 2, y: center.y - bodyH / 2, width: bodyW, height: bodyH)
        let capRect = CGRect(
            x: center.x - capW / 2,
            y: bodyRect.maxY - capOverlap,
            width: capW,
            height: capH
        )
        let rad = bodyW * 0.17
        let capRad = capW * 0.30
        let whiteW = stroke * 0.85
        let darkW = stroke

        let white = NSColor.white
        let dark = NSColor(srgbRed: 30 / 255, green: 18 / 255, blue: 10 / 255, alpha: 1)
        let capFill = NSColor(srgbRed: 208 / 255, green: 212 / 255, blue: 220 / 255, alpha: 1)
        let capHi = NSColor(srgbRed: 244 / 255, green: 246 / 255, blue: 250 / 255, alpha: 1)
        let empty = NSColor(srgbRed: 242 / 255, green: 244 / 255, blue: 248 / 255, alpha: 1)

        // Color states:
        // - Charging OR >= 50%: vivid Green
        // - 21% .. 49%: vivid Orange
        // - <= 20%: vivid Red
        let fill: NSColor
        let fillHi: NSColor
        if isCharging || percent >= 50 {
            fill = NSColor(srgbRed: 40 / 255, green: 198 / 255, blue: 72 / 255, alpha: 1)
            fillHi = NSColor(srgbRed: 152 / 255, green: 242 / 255, blue: 140 / 255, alpha: 1)
        } else if percent <= 20 {
            fill = NSColor(srgbRed: 232 / 255, green: 40 / 255, blue: 34 / 255, alpha: 1)
            fillHi = NSColor(srgbRed: 255 / 255, green: 126 / 255, blue: 112 / 255, alpha: 1)
        } else {
            fill = NSColor(srgbRed: 255 / 255, green: 138 / 255, blue: 10 / 255, alpha: 1)
            fillHi = NSColor(srgbRed: 255 / 255, green: 206 / 255, blue: 84 / 255, alpha: 1)
        }

        func rounded(_ rect: CGRect, _ radius: CGFloat) -> NSBezierPath {
            NSBezierPath(roundedRect: rect, xRadius: max(0.4, radius), yRadius: max(0.4, radius))
        }

        // 1. Crisp white outer sticker
        let halo = darkW + whiteW
        white.setFill()
        rounded(bodyRect.insetBy(dx: -halo, dy: -halo), rad + halo).fill()
        rounded(capRect.insetBy(dx: -halo, dy: -halo), capRad + halo).fill()

        // 2. Bold dark outline
        dark.setFill()
        rounded(bodyRect.insetBy(dx: -darkW, dy: -darkW), rad + darkW).fill()
        rounded(capRect.insetBy(dx: -darkW, dy: -darkW), capRad + darkW).fill()

        // 3. Silver positive terminal cap
        capFill.setFill()
        rounded(capRect, capRad).fill()
        capHi.setFill()
        let capHiRect = capRect.insetBy(dx: capW * 0.14, dy: 0)
        let capHiTop = CGRect(
            x: capHiRect.minX,
            y: capRect.maxY - capH * 0.52,
            width: capHiRect.width,
            height: capH * 0.36
        )
        rounded(capHiTop, capRad * 0.45).fill()

        // 4. High-contrast empty chamber
        empty.setFill()
        rounded(bodyRect, rad).fill()

        // 5. Charge liquid fill + meniscus line + subtle left glass sheen
        let inner = bodyRect.insetBy(dx: 0.12, dy: 0.12)
        let innerR = max(0.4, rad - 0.12)
        let pct = max(0, min(1, CGFloat(percent) / 100))
        if pct > 0.001 {
            ctx.saveGState()
            rounded(inner, innerR).addClip()
            let fillHeight = inner.height * pct
            fill.setFill()
            CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: fillHeight).fill()

            if percent >= 4 && percent <= 96 {
                let hiH = max(0.50, stroke * 0.52)
                let surface = inner.minY + fillHeight
                fillHi.setFill()
                CGRect(x: inner.minX, y: surface - hiH, width: inner.width, height: hiH).fill()
                dark.withAlphaComponent(0.86).setFill()
                let lineH = max(0.50, stroke * 0.50)
                CGRect(x: inner.minX, y: surface - lineH * 0.35, width: inner.width, height: lineH).fill()
            }

            NSColor(calibratedWhite: 1.0, alpha: 0.24).setFill()
            let sheen = CGRect(
                x: inner.minX + bodyW * 0.09,
                y: inner.minY + 0.65,
                width: max(0.78, bodyW * 0.13),
                height: max(1.0, inner.height - 1.3)
            )
            rounded(sheen, sheen.width * 0.5).fill()
            ctx.restoreGState()
        }

        // 6. Bold lightning bolt when charging
        if isCharging {
            let bw = inner.width * 0.58
            let bh = inner.height * 0.48
            let bx = center.x
            let by = center.y
            let pts: [CGPoint] = [
                CGPoint(x: bx + bw * 0.10, y: by + bh * 0.50),
                CGPoint(x: bx - bw * 0.36, y: by - bh * 0.04),
                CGPoint(x: bx - bw * 0.03, y: by - bh * 0.04),
                CGPoint(x: bx - bw * 0.10, y: by - bh * 0.50),
                CGPoint(x: bx + bw * 0.36, y: by + bh * 0.04),
                CGPoint(x: bx + bw * 0.03, y: by + bh * 0.04),
            ]
            let bolt = NSBezierPath()
            bolt.move(to: pts[0])
            pts.dropFirst().forEach { bolt.line(to: $0) }
            bolt.close()
            bolt.lineJoinStyle = .round
            bolt.lineWidth = max(1.05, stroke * 1.12)
            dark.setStroke()
            bolt.stroke()
            NSColor(srgbRed: 255 / 255, green: 236 / 255, blue: 56 / 255, alpha: 1).setFill()
            bolt.fill()
        }

        ctx.restoreGState()
    }
}
