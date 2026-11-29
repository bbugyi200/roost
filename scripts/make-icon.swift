#!/usr/bin/env swift
// scripts/make-icon.swift - draw the Roost app icon and build the .icns.
//
// Twilight-indigo squircle gradient, an original bird silhouette perched on a
// closed-laptop "branch", and a small amber pilot light (#FFC777). No SF Symbols.
// Builds the full iconset (16-512 at 1x and 2x) and runs iconutil -c icns.
// Also writes docs/gallery/app-icon.png (1024 px).
// Runs with `swift` under Command Line Tools (AppKit + CoreGraphics only).
import AppKit
import CoreGraphics
import Foundation

let args = CommandLine.arguments
func flag(_ name: String) -> String? {
    if let i = args.firstIndex(of: name), i + 1 < args.count { return args[i + 1] }
    return nil
}

let fm = FileManager.default
let scriptURL = URL(fileURLWithPath: args[0]).standardized
let repoRoot: URL = {
    var u = scriptURL
    if u.pathExtension == "swift" {
        u = u.deletingLastPathComponent()
        u = u.deletingLastPathComponent()
        if fm.fileExists(atPath: u.appendingPathComponent("Package.swift").path) { return u }
    }
    return URL(fileURLWithPath: fm.currentDirectoryPath)
}()

let icnsOut = flag("--out").map { URL(fileURLWithPath: $0) }
    ?? repoRoot.appendingPathComponent("packaging/AppIcon.icns")
let pngOut = flag("--png").map { URL(fileURLWithPath: $0) }
    ?? repoRoot.appendingPathComponent("docs/gallery/app-icon.png")

func indigoTop() -> NSColor {
    NSColor(calibratedRed: 0.247, green: 0.270, blue: 0.576, alpha: 1.0)
}

func indigoMid() -> NSColor {
    NSColor(calibratedRed: 0.165, green: 0.176, blue: 0.388, alpha: 1.0)
}

func indigoBottom() -> NSColor {
    NSColor(calibratedRed: 0.090, green: 0.090, blue: 0.200, alpha: 1.0)
}

func amberLight() -> NSColor {
    NSColor(calibratedRed: 1.0, green: 0.780, blue: 0.466, alpha: 1.0)
}

func birdWhite() -> NSColor {
    NSColor(calibratedWhite: 0.94, alpha: 1.0)
}

// Draw into the current graphics context at exactly px x px pixels.
// Uses a 1024-unit design space scaled to px.
func paintIcon(px: Int) {
    let s = CGFloat(px)
    let u = s / 1024.0
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    ctx.setShouldAntialias(true)
    ctx.setAllowsAntialiasing(true)
    ctx.interpolationQuality = .high

    let bgRect = NSRect(x: 0, y: 0, width: s, height: s)
    let radius = 228 * u
    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: radius, yRadius: radius)
    let grad = NSGradient(colors: [indigoTop(), indigoMid(), indigoBottom()])!
    grad.draw(in: bgPath, angle: 90.0)

    NSGraphicsContext.saveGraphicsState()
    bgPath.addClip()

    // Top sheen.
    let sheen = NSBezierPath(ovalIn: NSRect(x: 120 * u, y: 640 * u, width: 784 * u, height: 420 * u))
    NSColor(calibratedWhite: 1.0, alpha: 0.07).setFill()
    sheen.fill()

    // Closed-laptop "branch".
    let slab = NSRect(x: 168 * u, y: 296 * u, width: 688 * u, height: 64 * u)
    let slabPath = NSBezierPath(roundedRect: slab, xRadius: 22 * u, yRadius: 22 * u)
    NSColor(calibratedRed: 0.05, green: 0.05, blue: 0.11, alpha: 1.0).setFill()
    slabPath.fill()
    let lidEdge = NSRect(x: 168 * u, y: 340 * u, width: 688 * u, height: 10 * u)
    let lidPath = NSBezierPath(roundedRect: lidEdge, xRadius: 5 * u, yRadius: 5 * u)
    NSColor(calibratedRed: 0.32, green: 0.35, blue: 0.62, alpha: 1.0).setFill()
    lidPath.fill()

    // Bird silhouette (original geometry), facing right.
    birdWhite().setFill()
    ctx.saveGState()
    ctx.translateBy(x: 500 * u, y: 540 * u)
    ctx.rotate(by: -0.18)
    let body = NSBezierPath(ovalIn: NSRect(x: -130 * u, y: -150 * u, width: 260 * u, height: 300 * u))
    // Fill in the rotated frame: NSBezierPath uses the current context transform.
    body.fill()
    ctx.restoreGState()
    let head = NSBezierPath(ovalIn: NSRect(x: 528 * u, y: 640 * u, width: 176 * u, height: 176 * u))
    head.fill()
    let beak = NSBezierPath()
    beak.move(to: NSPoint(x: 692 * u, y: 742 * u))
    beak.line(to: NSPoint(x: 760 * u, y: 712 * u))
    beak.line(to: NSPoint(x: 690 * u, y: 684 * u))
    beak.close()
    beak.fill()
    let tail = NSBezierPath()
    tail.move(to: NSPoint(x: 400 * u, y: 480 * u))
    tail.line(to: NSPoint(x: 252 * u, y: 400 * u))
    tail.line(to: NSPoint(x: 268 * u, y: 368 * u))
    tail.line(to: NSPoint(x: 428 * u, y: 420 * u))
    tail.close()
    tail.fill()
    // Wing slash for depth.
    NSColor(calibratedRed: 0.20, green: 0.22, blue: 0.45, alpha: 1.0).setFill()
    let wing = NSBezierPath()
    wing.move(to: NSPoint(x: 430 * u, y: 600 * u))
    wing.line(to: NSPoint(x: 560 * u, y: 560 * u))
    wing.line(to: NSPoint(x: 500 * u, y: 440 * u))
    wing.line(to: NSPoint(x: 400 * u, y: 480 * u))
    wing.close()
    wing.fill()
    // Legs and feet.
    birdWhite().setStroke()
    let leg = NSBezierPath()
    leg.lineWidth = max(1.0, 14 * u)
    leg.lineCapStyle = .round
    leg.move(to: NSPoint(x: 470 * u, y: 400 * u))
    leg.line(to: NSPoint(x: 470 * u, y: 360 * u))
    leg.move(to: NSPoint(x: 540 * u, y: 398 * u))
    leg.line(to: NSPoint(x: 540 * u, y: 360 * u))
    leg.stroke()
    let foot = NSBezierPath()
    foot.lineWidth = max(1.0, 12 * u)
    foot.move(to: NSPoint(x: 444 * u, y: 360 * u))
    foot.line(to: NSPoint(x: 496 * u, y: 360 * u))
    foot.move(to: NSPoint(x: 514 * u, y: 360 * u))
    foot.line(to: NSPoint(x: 566 * u, y: 360 * u))
    foot.stroke()
    // Eye knockout.
    indigoBottom().setFill()
    let eye = NSBezierPath(ovalIn: NSRect(x: 620 * u, y: 738 * u, width: 30 * u, height: 30 * u))
    eye.fill()

    // Amber pilot light with glow.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize.zero, blur: 28 * u,
                  color: NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.38, alpha: 0.85).cgColor)
    amberLight().setFill()
    let lamp = NSBezierPath(ovalIn: NSRect(x: 748 * u, y: 306 * u, width: 44 * u, height: 44 * u))
    lamp.fill()
    ctx.restoreGState()
    NSColor(calibratedWhite: 1.0, alpha: 0.9).setFill()
    let core = NSBezierPath(ovalIn: NSRect(x: 760 * u, y: 318 * u, width: 20 * u, height: 20 * u))
    core.fill()

    NSGraphicsContext.restoreGraphicsState()
}

// Render exactly px x px pixels via an explicit bitmap (no retina doubling).
func render(px: Int) -> NSBitmapImageRep? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { return nil }
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    paintIcon(px: px)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func pngData(_ rep: NSBitmapImageRep) -> Data? {
    rep.representation(using: .png, properties: [:])
}

// 1024 px gallery PNG.
do {
    try fm.createDirectory(at: pngOut.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let rep = render(px: 1024), let data = pngData(rep) else {
        fputs("make-icon: PNG render failed\n", stderr)
        exit(1)
    }
    try data.write(to: pngOut)
    fputs("icon png \(pngOut.path)\n", stderr)
} catch {
    fputs("make-icon: PNG write failed: \(error)\n", stderr)
    exit(1)
}

// Iconset: 16,32,128,256,512 at 1x and 2x.
let tmpSet = fm.temporaryDirectory.appendingPathComponent("roost-iconset-\(ProcessInfo.processInfo.processIdentifier).iconset")
try? fm.removeItem(at: tmpSet)
do {
    try fm.createDirectory(at: tmpSet, withIntermediateDirectories: true)
} catch {
    fputs("make-icon: iconset dir failed: \(error)\n", stderr)
    exit(1)
}
let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png"),
]
for (px, name) in sizes {
    guard let rep = render(px: px), let data = pngData(rep) else {
        fputs("make-icon: encode failed for \(name)\n", stderr)
        exit(1)
    }
    do {
        try data.write(to: tmpSet.appendingPathComponent(name))
    } catch {
        fputs("make-icon: write failed for \(name): \(error)\n", stderr)
        exit(1)
    }
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", tmpSet.path, "-o", icnsOut.path]
do {
    try fm.createDirectory(at: icnsOut.deletingLastPathComponent(), withIntermediateDirectories: true)
    try proc.run()
    proc.waitUntilExit()
} catch {
    fputs("make-icon: iconutil launch failed: \(error)\n", stderr)
    exit(1)
}
try? fm.removeItem(at: tmpSet)
if proc.terminationStatus != 0 {
    fputs("make-icon: iconutil failed\n", stderr)
    exit(1)
}
fputs("icon icns \(icnsOut.path)\n", stderr)
