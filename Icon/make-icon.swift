// Draws Peek's app icon (a window preview popping up over a Dock icon, on a
// deep-sea gradient) at every size and packs them into AppIcon.icns.
// Same tile, shadow and 1024 grid as Lumen's icon (github.com/chris-reusch/lumen, macos/Icon).
//   swift Icon/make-icon.swift Icon/AppIcon.icns [preview.png]
import AppKit

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write("usage: make-icon.swift <out.icns> [preview.png]\n".data(using: .utf8)!)
    exit(1)
}

func rounded(_ r: NSRect, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
}

/// Draws the icon into the current context, in a `side`×`side` square.
func draw(side: CGFloat) {
    let ctx = NSGraphicsContext.current!.cgContext
    let u = side / 1024 // design units: a 1024 grid
    let tile = NSRect(x: 100 * u, y: 100 * u, width: 824 * u, height: 824 * u)
    let shape = rounded(tile, 185 * u)

    // Soft drop shadow under the tile.
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(white: 0, alpha: 0.35)
    shadow.shadowBlurRadius = 28 * u
    shadow.shadowOffset = NSSize(width: 0, height: -12 * u)
    shadow.set()
    NSColor(red: 0.05, green: 0.20, blue: 0.30, alpha: 1).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    // Deep sea: navy at the bottom to teal at the top.
    NSGradient(colors: [
        NSColor(red: 0.04, green: 0.12, blue: 0.26, alpha: 1),
        NSColor(red: 0.06, green: 0.36, blue: 0.52, alpha: 1),
        NSColor(red: 0.20, green: 0.72, blue: 0.74, alpha: 1),
    ], atLocations: [0, 0.55, 1], colorSpace: .sRGB)!.draw(in: tile, angle: 70)
    // A glow behind the preview.
    let c = CGPoint(x: 512 * u, y: 560 * u)
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [CGColor(srgbRed: 0.75, green: 1, blue: 0.97, alpha: 0.45),
                                   CGColor(srgbRed: 0.5, green: 0.9, blue: 0.9, alpha: 0)] as CFArray,
                          locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: c, startRadius: 0, endCenter: c, endRadius: 360 * u, options: [])

    // The Dock: a frosted shelf along the bottom with three app tiles.
    let dock = NSRect(x: 190 * u, y: 160 * u, width: 644 * u, height: 150 * u)
    NSColor(white: 1, alpha: 0.18).setFill()
    rounded(dock, 48 * u).fill()
    NSColor(white: 1, alpha: 0.35).setStroke()
    let rim = rounded(dock.insetBy(dx: 2 * u, dy: 2 * u), 46 * u)
    rim.lineWidth = 4 * u
    rim.stroke()
    let appColors = [NSColor(red: 0.98, green: 0.62, blue: 0.36, alpha: 1),
                     NSColor(white: 1, alpha: 1),
                     NSColor(red: 0.55, green: 0.78, blue: 1.0, alpha: 1)]
    for (i, color) in appColors.enumerated() {
        let x = (262 + CGFloat(i) * 190) * u
        color.withAlphaComponent(i == 1 ? 1 : 0.85).setFill()
        rounded(NSRect(x: x, y: 185 * u, width: 120 * u, height: 100 * u), 28 * u).fill()
    }
    // The hovered app's indicator dot.
    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: 503 * u, y: 168 * u, width: 18 * u, height: 12 * u)).fill()
    NSGraphicsContext.restoreGraphicsState()

    // The preview: a window card floating over the middle app, with a pointer.
    let card = NSRect(x: 262 * u, y: 395 * u, width: 500 * u, height: 380 * u)
    NSGraphicsContext.saveGraphicsState()
    let cardShadow = NSShadow()
    cardShadow.shadowColor = NSColor(white: 0, alpha: 0.4)
    cardShadow.shadowBlurRadius = 34 * u
    cardShadow.shadowOffset = NSSize(width: 0, height: -10 * u)
    cardShadow.set()
    let bubble = rounded(card, 44 * u)
    let pointer = NSBezierPath()
    pointer.move(to: NSPoint(x: 472 * u, y: card.minY + 1 * u))
    pointer.line(to: NSPoint(x: 512 * u, y: 340 * u))
    pointer.line(to: NSPoint(x: 552 * u, y: card.minY + 1 * u))
    pointer.close()
    bubble.append(pointer)
    NSColor(red: 0.97, green: 0.99, blue: 1.0, alpha: 1).setFill()
    bubble.fill()
    NSGraphicsContext.restoreGraphicsState()

    // Inside the card: a title bar with traffic lights, and a few content lines.
    NSGraphicsContext.saveGraphicsState()
    rounded(card, 44 * u).addClip()
    NSColor(red: 0.86, green: 0.91, blue: 0.95, alpha: 1).setFill()
    NSRect(x: card.minX, y: card.maxY - 78 * u, width: card.width, height: 78 * u).fill()
    for (i, color) in [NSColor(red: 1, green: 0.37, blue: 0.34, alpha: 1),
                       NSColor(red: 1, green: 0.74, blue: 0.18, alpha: 1),
                       NSColor(red: 0.16, green: 0.79, blue: 0.25, alpha: 1)].enumerated() {
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: card.minX + (40 + CGFloat(i) * 46) * u, y: card.maxY - 56 * u,
                                    width: 32 * u, height: 32 * u)).fill()
    }
    let ink = NSColor(red: 0.06, green: 0.36, blue: 0.52, alpha: 1)
    for (i, w) in [CGFloat(380), 300, 340, 220].enumerated() {
        ink.withAlphaComponent(i == 0 ? 0.85 : 0.35).setFill()
        rounded(NSRect(x: card.minX + 50 * u, y: card.maxY - (140 + CGFloat(i) * 58) * u,
                       width: w * u, height: 26 * u), 13 * u).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
}

func render(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(side: CGFloat(px))
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("PeekIcon-\(getpid()).iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(pt)x\(pt).png" : "icon_\(pt)x\(pt)@2x.png"
        try! render(pt * scale).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
    }
}
if args.count >= 3 {
    try! render(1024).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", args[1]]
try! p.run()
p.waitUntilExit()
try? FileManager.default.removeItem(at: set)
exit(p.terminationStatus)
