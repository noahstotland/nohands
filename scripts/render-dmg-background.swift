#!/usr/bin/env swift
// Renders the disk image window background (660 x 400 points; Finder's title bar covers about the bottom 30) at 1x and 2x into the given folder, as background.png
// and background@2x.png. scripts/make-installer.sh runs it and joins the two into one TIFF. The icon places in
// scripts/dmg-settings.py must match `appX`, `appsX` and `iconY` below.
// Usage: swift scripts/render-dmg-background.swift <output folder>
import AppKit

let width: CGFloat = 660
let height: CGFloat = 400
let appX: CGFloat = 180
let appsX: CGFloat = 480
let iconY: CGFloat = 192

let green = NSColor(srgbRed: 5 / 255, green: 150 / 255, blue: 105 / 255, alpha: 1)
let ink = NSColor(srgbRed: 28 / 255, green: 25 / 255, blue: 23 / 255, alpha: 1)
let muted = NSColor(srgbRed: 87 / 255, green: 83 / 255, blue: 78 / 255, alpha: 1)

func drawCentered(_ text: String, y: CGFloat, font: NSFont, color: NSColor) {
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .kern: font.pointSize > 20 ? -0.3 : 0]
    let size = (text as NSString).size(withAttributes: attributes)
    (text as NSString).draw(at: NSPoint(x: (width - size.width) / 2, y: y), withAttributes: attributes)
}

/// Draws in top-left points (y grows downward), like Finder's icon positions.
func draw() {
    // Background: white into a faint mint, with a soft glow behind the icons.
    let gradient = NSGradient(starting: .white, ending: NSColor(srgbRed: 236 / 255, green: 253 / 255, blue: 245 / 255, alpha: 1))!
    gradient.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: 90)
    // A circular gradient squashed into an ellipse, unclipped, so it fades out with no edge.
    let glow = NSGradient(colors: [green.withAlphaComponent(0.09), green.withAlphaComponent(0)])!
    NSGraphicsContext.saveGraphicsState()
    let squash = NSAffineTransform()
    squash.translateX(by: width / 2, yBy: iconY)
    squash.scaleX(by: 1, yBy: 0.45)
    squash.concat()
    glow.draw(fromCenter: .zero, radius: 0, toCenter: .zero, radius: 300, options: [])
    NSGraphicsContext.restoreGraphicsState()

    drawCentered("Install NoHands", y: 28, font: .systemFont(ofSize: 26, weight: .bold), color: ink)
    drawCentered("Drag the NoHands icon onto the Applications folder.", y: 64,
                 font: .systemFont(ofSize: 14, weight: .regular), color: muted)

    // The arrow from the app to Applications: a gentle arc with a rounded head.
    let start = NSPoint(x: appX + 84, y: iconY)
    let end = NSPoint(x: appsX - 92, y: iconY)
    let arrow = NSBezierPath()
    arrow.move(to: start)
    arrow.curve(to: end, controlPoint1: NSPoint(x: start.x + 50, y: iconY - 30), controlPoint2: NSPoint(x: end.x - 60, y: iconY - 8))
    arrow.lineWidth = 5
    arrow.lineCapStyle = .round
    green.setStroke()
    arrow.setLineDash([0.1, 12], count: 2, phase: 0)
    arrow.stroke()
    // The head points along the curve's direction at its end (from the last control point to the end).
    let angle = atan2(end.y - (iconY - 8), CGFloat(60))
    let tip = NSPoint(x: end.x + 4 * cos(angle), y: end.y + 4 * sin(angle))
    let head = NSBezierPath()
    for (i, side) in [CGFloat.pi * 0.78, -CGFloat.pi * 0.78].enumerated() {
        let wing = NSPoint(x: tip.x + 14 * cos(angle + side), y: tip.y + 14 * sin(angle + side))
        if i == 0 { head.move(to: wing); head.line(to: tip) } else { head.line(to: wing) }
    }
    head.lineWidth = 5
    head.lineCapStyle = .round
    head.lineJoinStyle = .round
    head.stroke()

    drawCentered("Then open NoHands from Applications. It walks you through the rest.", y: 318,
                 font: .systemFont(ofSize: 12, weight: .medium), color: muted)
}

func render(scale: CGFloat, to url: URL) throws {
    let pixelsWide = Int(width * scale), pixelsHigh = Int(height * scale)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixelsWide, pixelsHigh: pixelsHigh,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let bitmap = NSGraphicsContext(bitmapImageRep: rep) else { throw CocoaError(.fileWriteUnknown) }
    rep.size = NSSize(width: width, height: height)   // 72 dpi at 1x, 144 at 2x
    let cg = bitmap.cgContext
    cg.translateBy(x: 0, y: CGFloat(pixelsHigh))
    cg.scaleBy(x: scale, y: -scale)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try png.write(to: url)
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: swift scripts/render-dmg-background.swift <output folder>\n".utf8))
    exit(2)
}
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
do {
    try render(scale: 1, to: folder.appendingPathComponent("background.png"))
    try render(scale: 2, to: folder.appendingPathComponent("background@2x.png"))
} catch {
    FileHandle.standardError.write(Data("could not render the background: \(error)\n".utf8))
    exit(1)
}
