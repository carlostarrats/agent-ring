// Draws the app icon: a black macOS-style tile with a ring of soft gray-white particles.
// Usage: swift scripts/make-icon.swift <output.png>
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"
let S: CGFloat = 1024

var seed: UInt64 = 42
func rnd() -> CGFloat {   // deterministic, so the icon is the same every build
    seed = seed &* 6364136223846793005 &+ 1442695040888963407
    return CGFloat((seed >> 33) % 1_000_000) / 1_000_000
}
func gauss() -> CGFloat { (rnd() + rnd() + rnd() - 1.5) / 1.5 }

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// Tile: Apple's icon grid puts an 824pt rounded square inside the 1024 canvas.
let inset: CGFloat = 100
let tile = CGRect(x: inset, y: inset, width: S - inset * 2, height: S - inset * 2)
let path = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: NSColor.black.withAlphaComponent(0.45).cgColor)
ctx.addPath(path); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(path); ctx.clip()
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                      colors: [NSColor(white: 0.085, alpha: 1).cgColor, NSColor(white: 0.0, alpha: 1).cgColor] as CFArray,
                      locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: S / 2, y: tile.maxY), end: CGPoint(x: S / 2, y: tile.minY), options: [])

// Particle ring: bold enough to read at Dock and Finder sizes (16-64px), still made of particles.
let c = CGPoint(x: S / 2, y: S / 2)
let R: CGFloat = 285
// a faint solid base so the ring holds its shape when scaled down
ctx.setStrokeColor(NSColor(calibratedRed: 0.86, green: 0.86, blue: 0.84, alpha: 0.10).cgColor)
ctx.setLineWidth(44)
ctx.strokeEllipse(in: CGRect(x: c.x - R, y: c.y - R, width: R * 2, height: R * 2))
for _ in 0..<1700 {
    let a = rnd() * .pi * 2
    let r = R * (1 + gauss() * 0.085)
    var d = abs(a - 2.3); d = min(d, .pi * 2 - d)
    let wave = exp(-(d * d) / 0.9) * 0.35          // soft brighter arc, like the sweep in the app
    let alpha = min(1, 0.22 + pow(rnd(), 1.6) * 0.7 + wave)
    let size: CGFloat = rnd() < 0.15 ? 9.5 : 6.5
    ctx.setFillColor(NSColor(calibratedRed: 0.90, green: 0.90, blue: 0.88, alpha: alpha).cgColor)
    ctx.fillEllipse(in: CGRect(x: c.x + cos(a) * r - size / 2, y: c.y + sin(a) * r - size / 2, width: size, height: size))
}
ctx.restoreGState()

// hairline edge so the black tile reads on a black Dock
ctx.addPath(path); ctx.setStrokeColor(NSColor(white: 1, alpha: 0.09).cgColor); ctx.setLineWidth(2); ctx.strokePath()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
