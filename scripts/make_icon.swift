import AppKit
// Draws the app icon: a magnifying glass over a result list, with the match marked.
// Usage: swift make_icon.swift <out.iconset>
let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

/// Draws on a 1024 point canvas, scaled to `px` pixels.
func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let k = CGFloat(px) / 1024
    ctx.scaleBy(x: k, y: k)
    // Shadows are in pixels, not canvas points.
    func shadow(_ y: CGFloat, _ blur: CGFloat, _ color: NSColor) {
        ctx.setShadow(offset: CGSize(width: 0, height: y * k), blur: blur * k, color: color.cgColor)
    }
    func pill(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: h / 2, yRadius: h / 2).fill()
    }

    // The tile, on the macOS icon grid.
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    ctx.saveGState()
    shadow(-12, 28, rgb(0x000000, 0.28))
    rgb(0x3d4047).setFill()
    tile.fill()
    ctx.restoreGState()
    NSGradient(starting: rgb(0x55585f), ending: rgb(0x26282d))!.draw(in: tile, angle: -90)

    // Handle first, so that the lens covers its top end.
    let center = NSPoint(x: 462, y: 566)
    let handle = NSBezierPath()
    handle.move(to: NSPoint(x: 615, y: 413))
    handle.line(to: NSPoint(x: 752, y: 276))
    handle.lineWidth = 104
    handle.lineCapStyle = .round
    let lens = NSBezierPath(ovalIn: NSRect(x: center.x - 250, y: center.y - 250, width: 500, height: 500))
    ctx.saveGState()
    shadow(-18, 40, rgb(0x000000, 0.45))
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    rgb(0xffffff).set()
    handle.stroke()
    lens.fill()
    ctx.endTransparencyLayer()
    ctx.restoreGState()

    // Inside the lens: the match. Small sizes show only the marker, so that it stays clear.
    if px > 64 {
        pill(330, 667, 236, 40, rgb(0xc9cbd1))
        pill(276, 529, 372, 82, rgb(0x6b6f78))
        pill(318, 553, 196, 34, rgb(0xffffff))
        pill(330, 429, 196, 40, rgb(0xc9cbd1))
    } else {
        pill(292, 510, 340, 116, rgb(0x6b6f78))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try! render(points * scale).write(to: URL(fileURLWithPath: "\(out)/\(name)"))
    }
}
