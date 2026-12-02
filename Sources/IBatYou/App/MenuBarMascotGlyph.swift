import AppKit

/// Easter-egg menu bar icon: the real app-icon artwork (girl + battery) in full color, only lightly
/// simplified for ~20pt (background plate removed, tight crop, small boost in contrast, thin white
/// outline so it reads on light and dark menu bars). The pre-scaled 1x/2x/3x PNGs live in
/// `MenuBarMascotArtwork` (generated from `Resources/AppIcon.png`).
///
/// NOT a template image — it keeps its colors. Decoded once and cached: no redraws, no timers.
@MainActor
enum MenuBarMascotGlyph {
    static let pointSize = NSSize(width: MenuBarMascotArtwork.pointWidth, height: MenuBarMascotArtwork.pointHeight)

    private static var cached: NSImage?

    static func image() -> NSImage {
        if let cached { return cached }
        let image = NSImage(size: pointSize)
        for b64 in [MenuBarMascotArtwork.png1x, MenuBarMascotArtwork.png2x, MenuBarMascotArtwork.png3x] {
            guard let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                  let rep = NSBitmapImageRep(data: data) else { continue }
            rep.size = pointSize
            image.addRepresentation(rep)
        }
        image.isTemplate = false
        image.accessibilityDescription = "I bat you"
        cached = image
        return image
    }

    /// Documentation render: light + dark mock menu bars at real size (battery + "85%" next to the
    /// mascot with a "6.2W · 85%" label) plus a pixel-true 8x zoom of the 3x artwork.
    static func renderPreviews(to dirURL: URL) throws {
        let glyph = image()
        let battery = NSImage(systemSymbolName: "battery.100percent", accessibilityDescription: nil)

        for (name, dark) in [("light", false), ("dark", true)] {
            let canvasW: CGFloat = 400, canvasH: CGFloat = 190
            let barH: CGFloat = 24
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(canvasW * 4), pixelsHigh: Int(canvasH * 4), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0
            ), let ctx = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            rep.size = NSSize(width: canvasW, height: canvasH)

            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            ctx.cgContext.scaleBy(x: 4, y: 4)
            ctx.imageInterpolation = .high
            let bg = dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.96, alpha: 1)
            let ink = dark ? NSColor.white : NSColor.black
            bg.setFill()
            NSRect(x: 0, y: 0, width: canvasW, height: canvasH).fill()

            // Large zoom (left)
            glyph.draw(in: NSRect(x: 16, y: 16, width: pointSize.width * 8, height: pointSize.height * 8))

            // Real-size mock menu bar strip (right)
            let stripRect = NSRect(x: 190, y: canvasH - barH - 12, width: 200, height: barH)
            (dark ? NSColor(white: 0.22, alpha: 1) : NSColor(white: 0.86, alpha: 1)).setFill()
            NSBezierPath(roundedRect: stripRect, xRadius: 6, yRadius: 6).fill()
            let gy = stripRect.minY + (barH - pointSize.height) / 2
            glyph.draw(in: NSRect(x: stripRect.minX + 10, y: gy, width: pointSize.width, height: pointSize.height))
            if let battery {
                let b = battery.copy() as! NSImage
                b.isTemplate = true
                tinted(b, color: ink).draw(in: NSRect(x: stripRect.minX + 44, y: stripRect.minY + 4, width: 26, height: 16))
            }
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.menuBarFont(ofSize: 0), .foregroundColor: ink]
            NSAttributedString(string: "85%", attributes: attrs)
                .draw(at: NSPoint(x: stripRect.minX + 74, y: stripRect.minY + 4))
            glyph.draw(in: NSRect(x: stripRect.minX + 110, y: gy, width: pointSize.width, height: pointSize.height))
            NSAttributedString(string: "6.2W · 85%", attributes: attrs)
                .draw(at: NSPoint(x: stripRect.minX + 134, y: stripRect.minY + 4))
            NSGraphicsContext.restoreGraphicsState()

            try rep.representation(using: .png, properties: [:])?
                .write(to: dirURL.appendingPathComponent("8_menubar_glyph_\(name).png"))
        }
    }

    private static func tinted(_ image: NSImage, color: NSColor) -> NSImage {
        NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            color.set()
            rect.fill(using: .sourceIn)
            return true
        }
    }
}
