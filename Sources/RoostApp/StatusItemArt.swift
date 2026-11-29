import AppKit
import RoostAppModel

/// Resolution-independent status-item image for one `StatusItemPresentation`.
/// Off and on are template images so the menu bar tints them. Ending soon and
/// problem bake colors at draw time against the current appearance.
public enum StatusItemArt {
    public static let height: CGFloat = 18
    private static let symbolPointSize: CGFloat = 13
    private static let countdownPointSize: CGFloat = 11
    private static let horizontalInset: CGFloat = 2
    private static let symbolTextGap: CGFloat = 3
    private static let badgeSize: CGFloat = 8

    public static func image(
        for presentation: StatusItemPresentation, appearance: NSAppearance? = nil
    ) -> NSImage {
        let size = measuredSize(presentation)
        let isTemplate = presentation.tint == .none && presentation.badge == .none
        let image = NSImage(size: size, flipped: false) { rect in
            let draw = {
                drawContents(presentation, in: rect, template: isTemplate)
                return true
            }
            if let appearance {
                var ok = false
                appearance.performAsCurrentDrawingAppearance { ok = draw() }
                return ok
            }
            return draw()
        }
        image.isTemplate = isTemplate
        image.accessibilityDescription = presentation.voiceOverLabel
        return image
    }

    public static func pngData(
        for presentation: StatusItemPresentation, appearance: NSAppearance, scale: CGFloat = 2
    ) -> Data? {
        let art = image(for: presentation, appearance: appearance)
        return pngData(from: art, appearance: appearance, scale: scale)
    }

    public static func stripPNGData(
        for presentation: StatusItemPresentation, appearance: NSAppearance,
        stripSize: NSSize = NSSize(width: 96, height: 24), scale: CGFloat = 2
    ) -> Data? {
        let art = image(for: presentation, appearance: appearance)
        let strip = NSImage(size: stripSize, flipped: false) { rect in
            appearance.performAsCurrentDrawingAppearance {
                stripFillColor(appearance).setFill()
                rect.fill()
                let artRect = NSRect(
                    x: (rect.width - art.size.width) / 2,
                    y: (rect.height - art.size.height) / 2,
                    width: art.size.width, height: art.size.height)
                drawArt(art, in: artRect, templateTint: NSColor.labelColor)
                NSColor.separatorColor.withAlphaComponent(0.6).setFill()
                NSRect(x: 0, y: 0, width: rect.width, height: 1).fill()
            }
            return true
        }
        strip.isTemplate = false
        return pngData(from: strip, appearance: appearance, scale: scale)
    }

    public static func pngData(from image: NSImage, appearance: NSAppearance, scale: CGFloat = 2)
        -> Data?
    {
        let pixelWidth = max(Int((image.size.width * scale).rounded()), 1)
        let pixelHeight = max(Int((image.size.height * scale).rounded()), 1)
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: pixelWidth, pixelsHigh: pixelHeight,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        appearance.performAsCurrentDrawingAppearance {
            NSColor.clear.setFill()
            NSRect(origin: .zero, size: image.size).fill()
            image.draw(
                in: NSRect(origin: .zero, size: image.size), from: .zero, operation: .sourceOver,
                fraction: 1, respectFlipped: true, hints: [.interpolation: NSNumber(value: 3)])
        }
        return rep.representation(using: .png, properties: [:])
    }

    private static func measuredSize(_ presentation: StatusItemPresentation) -> NSSize {
        var width = horizontalInset * 2 + symbolWidth
        if presentation.badge != .none { width += badgeSize * 0.35 }
        if let countdown = presentation.countdown {
            width += symbolTextGap + countdownSize(countdown).width
        }
        return NSSize(width: ceil(width), height: height)
    }

    private static var symbolWidth: CGFloat { symbolPointSize + 3 }

    private static func countdownSize(_ text: String) -> NSSize {
        (text as NSString).size(withAttributes: countdownAttributes(color: .black))
    }

    private static func countdownAttributes(color: NSColor) -> [NSAttributedString.Key: Any] {
        [
            .font: NSFont.monospacedDigitSystemFont(ofSize: countdownPointSize, weight: .semibold),
            .foregroundColor: color,
            .kern: -0.2,
        ]
    }

    private static func drawContents(
        _ presentation: StatusItemPresentation, in rect: NSRect, template: Bool
    ) {
        let glyphColor: NSColor
        if template {
            glyphColor = NSColor.black
        } else if presentation.tint == .orange {
            glyphColor = NSColor.systemOrange
        } else {
            glyphColor = NSColor.labelColor
        }
        var x = rect.minX + horizontalInset
        let symbolRect = NSRect(
            x: x, y: rect.midY - symbolWidth / 2, width: symbolWidth, height: symbolWidth)
        drawSymbol(presentation.glyph, in: symbolRect, color: glyphColor)
        if presentation.badge == .exclamationmark {
            drawBadge(in: symbolRect)
        }
        x = symbolRect.maxX
        if let countdown = presentation.countdown {
            x += symbolTextGap
            let attrs = countdownAttributes(color: glyphColor)
            let size = (countdown as NSString).size(withAttributes: attrs)
            let textOrigin = CGPoint(x: x, y: rect.midY - size.height / 2 - 0.5)
            (countdown as NSString).draw(at: textOrigin, withAttributes: attrs)
        }
    }

    private static func drawSymbol(_ name: String, in rect: NSRect, color: NSColor) {
        let config = NSImage.SymbolConfiguration(pointSize: symbolPointSize, weight: .medium)
            .applying(.init(paletteColors: [color]))
        guard
            let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
        else { return }
        let size = symbol.size
        let drawRect = NSRect(
            x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width,
            height: size.height)
        symbol.draw(
            in: drawRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
            hints: nil)
    }

    private static func drawBadge(in symbolRect: NSRect) {
        let badgeRect = NSRect(
            x: symbolRect.maxX - badgeSize + 1, y: symbolRect.maxY - badgeSize + 0.5,
            width: badgeSize, height: badgeSize)
        NSColor.systemRed.setFill()
        NSBezierPath(ovalIn: badgeRect).fill()
        let config = NSImage.SymbolConfiguration(pointSize: 6, weight: .bold)
            .applying(.init(paletteColors: [NSColor.white]))
        guard
            let mark = NSImage(
                systemSymbolName: "exclamationmark", accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
        else { return }
        let markSize = mark.size
        let markRect = NSRect(
            x: badgeRect.midX - markSize.width / 2, y: badgeRect.midY - markSize.height / 2,
            width: markSize.width, height: markSize.height)
        mark.draw(
            in: markRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
            hints: nil)
    }

    private static func drawArt(_ art: NSImage, in rect: NSRect, templateTint: NSColor) {
        if art.isTemplate {
            guard let copy = art.copy() as? NSImage else {
                art.draw(in: rect)
                return
            }
            copy.isTemplate = false
            let tinted = NSImage(size: copy.size, flipped: false) { inner in
                copy.draw(in: inner)
                templateTint.setFill()
                inner.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: rect)
        } else {
            art.draw(in: rect)
        }
    }

    private static func stripFillColor(_ appearance: NSAppearance) -> NSColor {
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return dark
            ? NSColor(calibratedWhite: 0.17, alpha: 1)
            : NSColor(calibratedWhite: 0.93, alpha: 1)
    }
}
