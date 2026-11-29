import AppKit
import Foundation
import RoostAppModel
import SwiftUI

enum GalleryRenderError: Error, CustomStringConvertible {
    case imageFailed(String)
    case writeFailed(String, Error)

    var description: String {
        switch self {
        case .imageFailed(let name): "failed to render \(name)"
        case .writeFailed(let name, let error): "failed to write \(name): \(error)"
        }
    }
}

/// Offscreen gallery for every panel and status-item fixture in light and dark.
@MainActor
enum GalleryRenderer {
    static let scale: CGFloat = 2

    static let panelSlugs = [
        "off", "custom-entry", "below-floor", "not-installed", "on", "ending-soon", "problem",
        "first-run",
    ]
    static let statusSlugs = ["off", "on", "ending-soon", "problem"]
    static let schemes = ["light", "dark"]

    static var expectedPNGNames: [String] {
        var names: [String] = []
        for slug in panelSlugs {
            for scheme in schemes { names.append("panel-\(slug)-\(scheme).png") }
        }
        for slug in statusSlugs {
            for scheme in schemes { names.append("status-\(slug)-\(scheme).png") }
        }
        return names
    }

    static func render(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let light = NSAppearance(named: .aqua)!
        let dark = NSAppearance(named: .darkAqua)!
        let appearances: [(String, ColorScheme, NSAppearance)] = [
            ("light", .light, light), ("dark", .dark, dark),
        ]

        for (slug, state) in GalleryFixtures.panelStates {
            let presentation = AppPresenter.panel(state)
            for (schemeName, scheme, appearance) in appearances {
                let view = PanelView(
                    presentation: presentation, customDurationText: state.customDurationText,
                    usesSolidBackground: true, onAction: { _ in }
                )
                .environment(\.colorScheme, scheme)
                .preferredColorScheme(scheme)
                let name = "panel-\(slug)-\(schemeName).png"
                try writeView(view, appearance: appearance, to: directory.appending(name))
            }
        }

        for (slug, state) in GalleryFixtures.statusStates {
            let presentation = AppPresenter.statusItem(state)
            for (schemeName, _, appearance) in appearances {
                let name = "status-\(slug)-\(schemeName).png"
                guard
                    let data = StatusItemArt.stripPNGData(
                        for: presentation, appearance: appearance, scale: scale)
                else { throw GalleryRenderError.imageFailed(name) }
                try write(data, to: directory.appending(name), name: name)
            }
        }

        let readme = directory.appendingPathComponent("README.md")
        try galleryREADME.write(to: readme, atomically: true, encoding: .utf8)
        let count = expectedPNGNames.count
        fputs("gallery \(directory.path) files \(count) png + README.md\n", stderr)
        for name in expectedPNGNames {
            fputs("  \(name)\n", stderr)
        }
    }

    private static func writeView<V: View>(
        _ view: V, appearance: NSAppearance, to url: URL
    ) throws {
        let name = url.lastPathComponent
        if let data = imageRendererPNG(view, appearance: appearance)
            ?? hostingViewPNG(view, appearance: appearance)
        {
            try write(data, to: url, name: name)
            return
        }
        throw GalleryRenderError.imageFailed(name)
    }

    private static func imageRendererPNG<V: View>(_ view: V, appearance: NSAppearance) -> Data? {
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            let content =
                view
                .frame(width: PanelMetrics.width)
                .fixedSize(horizontal: true, vertical: true)
                .padding(12)
            let renderer = ImageRenderer(content: content)
            renderer.scale = scale
            renderer.proposedSize = ProposedViewSize(width: PanelMetrics.width + 24, height: nil)
            guard let image = renderer.nsImage else { return }
            if let tiff = image.tiffRepresentation,
                let rep = NSBitmapImageRep(data: tiff),
                let png = rep.representation(using: .png, properties: [:]), !png.isEmpty
            {
                data = png
            } else {
                data = StatusItemArt.pngData(from: image, appearance: appearance, scale: scale)
            }
        }
        return data
    }

    private static func hostingViewPNG<V: View>(_ view: V, appearance: NSAppearance) -> Data? {
        let content =
            view
            .frame(width: PanelMetrics.width)
            .fixedSize(horizontal: true, vertical: true)
        let hosting = NSHostingView(rootView: content)
        hosting.appearance = appearance
        hosting.wantsLayer = true
        let fitting = hosting.fittingSize
        let size = NSSize(
            width: max(fitting.width, PanelMetrics.width), height: max(fitting.height, 40))
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.backgroundColor = .clear
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()

        let pixelWidth = max(Int((size.width * scale).rounded()), 1)
        let pixelHeight = max(Int((size.height * scale).rounded()), 1)
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: pixelWidth, pixelsHigh: pixelHeight,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        defer {
            NSGraphicsContext.restoreGraphicsState()
            window.contentView = nil
            window.close()
        }
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        appearance.performAsCurrentDrawingAppearance {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
        }
        return rep.representation(using: .png, properties: [:])
    }

    private static func write(_ data: Data, to url: URL, name: String) throws {
        guard !data.isEmpty else { throw GalleryRenderError.imageFailed(name) }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw GalleryRenderError.writeFailed(name, error)
        }
    }

    private static let galleryREADME = """
        # Roost gallery

        Rendered at 2× by `Roost --render-gallery` (`just gallery`). These snapshots
        are the contract for the panel and status-item views; compare them with the
        mockups in [`docs/design.md`](../design.md).

        Gallery mode uses a solid popover-like background because materials do not
        render offscreen. Live mode uses the real menu-bar popover material.

        ## App icon

        ![App icon](app-icon.png)

        Twilight-indigo squircle, original bird silhouette perched on a closed-laptop
        bar, amber pilot light (`#FFC777`). Drawn by `scripts/make-icon.swift`
        (`just icon`). SF Symbols are not used in the app icon.

        ## Panel states

        Each panel is 320 pt wide.

        | State | Light | Dark |
        | --- | --- | --- |
        | Off — duration and floor chips, start | ![off light](panel-off-light.png) | ![off dark](panel-off-dark.png) |
        | Custom entry — `45m` with live end preview | ![custom light](panel-custom-entry-light.png) | ![custom dark](panel-custom-entry-dark.png) |
        | Below floor — start disabled, one-line reason | ![below light](panel-below-floor-light.png) | ![below dark](panel-below-floor-dark.png) |
        | Not installed — selectable `sudo roost install` | ![not-installed light](panel-not-installed-light.png) | ![not-installed dark](panel-not-installed-dark.png) |
        | On — countdown, progress, extend and stop | ![on light](panel-on-light.png) | ![on dark](panel-on-dark.png) |
        | Ending soon — same layout, orange countdown | ![ending light](panel-ending-soon-light.png) | ![ending dark](panel-ending-soon-dark.png) |
        | Problem — daemon unreachable | ![problem light](panel-problem-light.png) | ![problem dark](panel-problem-dark.png) |
        | First run — card plus Allow notifications | ![first-run light](panel-first-run-light.png) | ![first-run dark](panel-first-run-dark.png) |

        ## Status-item states

        Drawn on light and dark menu-bar strips. Off and on are template glyphs;
        ending soon is system orange; problem adds a red exclamation badge.

        | State | Light | Dark |
        | --- | --- | --- |
        | Off — `bird` | ![status off light](status-off-light.png) | ![status off dark](status-off-dark.png) |
        | On — `bird.fill` + `1:42` | ![status on light](status-on-light.png) | ![status on dark](status-on-dark.png) |
        | Ending soon — orange tint | ![status ending light](status-ending-soon-light.png) | ![status ending dark](status-ending-soon-dark.png) |
        | Problem — red badge | ![status problem light](status-problem-light.png) | ![status problem dark](status-problem-dark.png) |
        """
}

extension URL {
    fileprivate func appending(_ file: String) -> URL { appendingPathComponent(file) }
}
