// Vykreslí ikonu aplikace: jádřinec, který má místo pecky trojúhelník přehrávání.
import AppKit
let out = CommandLine.arguments[1]
func draw(_ px: Int) -> Data {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()
    func c(_ h: Int) -> NSColor { NSColor(red: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }
    let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }
    NSGradient(colors: [c(0xD8413A), c(0xA3202B)])!.draw(in: body, angle: -90)
    body.addClip()
    // Stopka
    let stem = NSBezierPath(); stem.move(to: p(512, 716)); stem.curve(to: p(560, 846), controlPoint1: p(512, 770), controlPoint2: p(530, 816))
    stem.lineWidth = 34; stem.lineCapStyle = .round; c(0x4A2417).setStroke(); stem.stroke()
    // Jádřinec: nahoře a dole slupka, uprostřed vykousaný z obou stran
    let core = NSBezierPath(); core.move(to: p(512, 730))
    core.curve(to: p(724, 716), controlPoint1: p(570, 776), controlPoint2: p(680, 780))
    core.curve(to: p(724, 318), controlPoint1: p(572, 640), controlPoint2: p(572, 394))
    core.curve(to: p(512, 232), controlPoint1: p(690, 226), controlPoint2: p(580, 196))
    core.curve(to: p(300, 318), controlPoint1: p(444, 196), controlPoint2: p(334, 226))
    core.curve(to: p(300, 716), controlPoint1: p(452, 394), controlPoint2: p(452, 640))
    core.curve(to: p(512, 730), controlPoint1: p(344, 780), controlPoint2: p(454, 776))
    core.close()
    c(0xFFF1D6).setFill(); core.fill()
    NSGraphicsContext.saveGraphicsState(); core.addClip(); c(0xF2B63C).setFill()
    let top = NSBezierPath(); top.move(to: p(250, 800)); top.line(to: p(774, 800)); top.line(to: p(774, 690)); top.curve(to: p(250, 690), controlPoint1: p(620, 650), controlPoint2: p(404, 650)); top.close(); top.fill()
    let low = NSBezierPath(); low.move(to: p(250, 180)); low.line(to: p(774, 180)); low.line(to: p(774, 330)); low.curve(to: p(250, 330), controlPoint1: p(620, 290), controlPoint2: p(404, 290)); low.close(); low.fill()
    NSGraphicsContext.restoreGraphicsState()
    // Pecka
    let play = NSBezierPath(); play.move(to: p(476, 574)); play.line(to: p(476, 454)); play.line(to: p(572, 514)); play.close()
    play.lineJoinStyle = .round; play.lineWidth = 26; c(0x4A2417).set(); play.fill(); play.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return r.representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] { for k in [1, 2] { try! draw(s * k).write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s)\(k == 2 ? "@2x" : "").png")) } }
