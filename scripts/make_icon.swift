import AppKit
// Usage: swift make_icon.swift <out.iconset>
let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func render(_ px: Int) -> Data {
    let img = NSImage(size: NSSize(width: px, height: px))
    img.lockFocus()
    let r = NSRect(x: 0, y: 0, width: px, height: px).insetBy(dx: CGFloat(px) * 0.06, dy: CGFloat(px) * 0.06)
    let path = NSBezierPath(roundedRect: r, xRadius: CGFloat(px) * 0.22, yRadius: CGFloat(px) * 0.22)
    NSGradient(colors: [NSColor(red: 0.28, green: 0.45, blue: 1, alpha: 1), NSColor(red: 0.45, green: 0.25, blue: 0.95, alpha: 1)])!.draw(in: path, angle: -60)
    let cfg = NSImage.SymbolConfiguration(pointSize: CGFloat(px) * 0.5, weight: .semibold)
    if let sym = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
        let tinted = NSImage(size: sym.size)
        tinted.lockFocus(); sym.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
        NSColor.white.set(); NSRect(origin: .zero, size: sym.size).fill(using: .sourceAtop); tinted.unlockFocus()
        tinted.draw(at: NSPoint(x: (CGFloat(px) - sym.size.width) / 2, y: (CGFloat(px) - sym.size.height) / 2), from: .zero, operation: .sourceOver, fraction: 1)
    }
    img.unlockFocus()
    let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
    return rep.representation(using: .png, properties: [:])!
}
for (n, s) in [("16",16),("16@2x",32),("32",32),("32@2x",64),("128",128),("128@2x",256),("256",256),("256@2x",512),("512",512),("512@2x",1024)] {
    try! render(s).write(to: URL(fileURLWithPath: "\(out)/icon_\(n.replacingOccurrences(of: "@2x", with: ""))\(n.contains("@2x") ? "@2x" : "").png".replacingOccurrences(of: "icon_\(n.replacingOccurrences(of: "@2x", with: ""))", with: "icon_\(n.replacingOccurrences(of: "@2x", with: ""))x\(n.replacingOccurrences(of: "@2x", with: ""))")))
}
