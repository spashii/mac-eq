// swift tools/icon.swift out.png — the app icon: a black EQ curve on white, a red dot at its peak.
import AppKit

let s = 1024.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(s), pixelsHigh: Int(s), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ink = NSColor(white: 0.07, alpha: 1)
let red = NSColor(red: 0.886, green: 0.137, blue: 0.102, alpha: 1)

// Tile with a soft shadow, as macOS icons have.
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let shadow = NSShadow(); shadow.shadowColor = NSColor(white: 0, alpha: 0.25); shadow.shadowBlurRadius = 24; shadow.shadowOffset = NSSize(width: 0, height: -10)
NSGraphicsContext.saveGraphicsState(); shadow.set()
NSColor.white.setFill(); NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185).fill()
NSGraphicsContext.restoreGraphicsState()

// Zero line
NSColor(white: 0.82, alpha: 1).setFill(); NSBezierPath(rect: NSRect(x: 220, y: 436, width: 584, height: 8)).fill()

// A bass-weighted response.
func db(_ t: Double) -> Double {
    2.6 * exp(-pow((t - 0.2) / 0.17, 2)) - 0.7 * exp(-pow((t - 0.52) / 0.09, 2)) + 0.5 * exp(-pow((t - 0.86) / 0.09, 2))
}
let curve = NSBezierPath()
var top = NSPoint(x: 0, y: 0)
for i in 0...300 {
    let t = Double(i) / 300
    let p = NSPoint(x: 220 + t * 584, y: 440 + db(t) * 100)
    if p.y > top.y { top = p }
    i == 0 ? curve.move(to: p) : curve.line(to: p)
}
ink.setStroke(); curve.lineWidth = 30; curve.lineCapStyle = .round; curve.lineJoinStyle = .round; curve.stroke()
red.setFill(); NSBezierPath(ovalIn: NSRect(x: top.x - 46, y: top.y - 46, width: 92, height: 92)).fill()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
