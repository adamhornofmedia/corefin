// Vykreslí ikonu aplikace: světelný kužel promítačky na plátno.
import AppKit
let out = CommandLine.arguments[1]
func draw(_ px: Int) -> Data {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()
    func c(_ h: Int) -> NSColor { NSColor(red: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }
    let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(colors: [c(0x16323A), c(0x0B1A20)])!.draw(in: body, angle: -90)
    body.addClip()
    let beam = NSBezierPath(); beam.move(to: NSPoint(x: 318, y: 512)); beam.line(to: NSPoint(x: 924, y: 800)); beam.line(to: NSPoint(x: 924, y: 224)); beam.close()
    NSGradient(colors: [c(0xFFC857), c(0xF7E3B0)])!.draw(in: beam, angle: 0)
    c(0xF4EFE4).setFill(); NSBezierPath(ovalIn: NSRect(x: 188, y: 392, width: 240, height: 240)).fill()
    c(0xD1495B).setFill(); NSBezierPath(ovalIn: NSRect(x: 248, y: 452, width: 120, height: 120)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return r.representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] { for k in [1, 2] { try! draw(s * k).write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s)\(k == 2 ? "@2x" : "").png")) } }
