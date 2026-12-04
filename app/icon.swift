// Draws the app icon: two overlapping account badges inside a usage ring on a warm squircle.
// Usage: swift icon.swift out.png
import AppKit

let S: CGFloat = 1024
let img = NSImage(size: NSSize(width: S, height: S), flipped: false) { _ in
    let ctx = NSGraphicsContext.current!.cgContext
    // macOS icon grid: 824pt body centred in 1024 with a soft shadow
    let body = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: body, xRadius: 186, yRadius: 186)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.28).cgColor)
    NSColor(red: 0.80, green: 0.38, blue: 0.27, alpha: 1).setFill(); shape.fill()
    ctx.restoreGState()
    shape.addClip()
    NSGradient(colors: [NSColor(red: 0.93, green: 0.55, blue: 0.40, alpha: 1),
                        NSColor(red: 0.76, green: 0.33, blue: 0.23, alpha: 1)])!.draw(in: body, angle: -60)
    // subtle top sheen
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.18), NSColor.white.withAlphaComponent(0)])!
        .draw(in: NSRect(x: 100, y: 560, width: 824, height: 364), angle: -90)

    let c = NSPoint(x: 512, y: 512)
    // usage ring: faint track + 70% arc
    let track = NSBezierPath(); track.appendArc(withCenter: c, radius: 300, startAngle: 0, endAngle: 360)
    track.lineWidth = 44; NSColor.white.withAlphaComponent(0.22).setStroke(); track.stroke()
    let arc = NSBezierPath(); arc.appendArc(withCenter: c, radius: 300, startAngle: 90, endAngle: 90 - 250, clockwise: true)
    arc.lineWidth = 44; arc.lineCapStyle = .round; NSColor.white.setStroke(); arc.stroke()

    func person(at p: NSPoint, scale k: CGFloat, color: NSColor) {
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: p.x - 62 * k, y: p.y + 30 * k, width: 124 * k, height: 124 * k)).fill()
        let shoulders = NSBezierPath()
        shoulders.move(to: NSPoint(x: p.x - 118 * k, y: p.y - 130 * k))
        shoulders.curve(to: NSPoint(x: p.x + 118 * k, y: p.y - 130 * k),
                        controlPoint1: NSPoint(x: p.x - 118 * k, y: p.y + 20 * k),
                        controlPoint2: NSPoint(x: p.x + 118 * k, y: p.y + 20 * k))
        shoulders.close(); shoulders.fill()
    }
    person(at: NSPoint(x: 590, y: 520), scale: 0.95, color: NSColor.white.withAlphaComponent(0.55))
    person(at: NSPoint(x: 455, y: 490), scale: 1.12, color: .white)
    return true
}
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
