// Draws the app icon (the red Codia wordmark on a black macOS-style rounded square) as vector shapes at 1024 x 1024.
// The Windows app only ships a 64 x 64 icon, which blurs when scaled up.
// Usage: swift scripts/make-icon.swift assets/AppIcon-1024.png
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon-1024.png"
let size = 1024
guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let g = NSGraphicsContext(bitmapImageRep: rep) else { fatalError("no bitmap") }
NSGraphicsContext.current = g
let ctx = g.cgContext
// Work in y-down coordinates, like the layout notes below.
ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: 1, y: -1)

// Background: the standard macOS icon grid (824 pt square, 100 pt margin), near-black with a faint top light and rim.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 24, color: NSColor.black.withAlphaComponent(0.45).cgColor)
ctx.addPath(tilePath); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()
let bg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: [NSColor(white: 0.13, alpha: 1).cgColor, NSColor(white: 0.03, alpha: 1).cgColor] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
ctx.restoreGState()
ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 184, cornerHeight: 184, transform: nil))
ctx.setStrokeColor(NSColor(white: 1, alpha: 0.10).cgColor); ctx.setLineWidth(3); ctx.strokePath()

// Wordmark geometry (y down). Letters are drawn as uniform round-capped strokes.
let red = NSColor(red: 0.89, green: 0.07, blue: 0.11, alpha: 1).cgColor
let w: CGFloat = 26          // stroke width
let r: CGFloat = 62          // x-height circle radius
let dx: CGFloat = 16         // centres the mark horizontally
let cy: CGFloat = 498        // centre line of the round letters
let base = cy + r            // baseline
func pt(_ cx: CGFloat, _ a: CGFloat) -> CGPoint {   // a in degrees, counter-clockwise on screen
    CGPoint(x: cx + r * cos(a * .pi / 180), y: cy - r * sin(a * .pi / 180))
}
let c1 = 232 + dx, c2 = 372 + dx, cd = 520 + dx, xi = 650 + dx, ca = 760 + dx
let mark = CGMutablePath()
// "c" running into "o": the open c, then an S-curve up into the o, like the original's loop
for a in stride(from: 40.0, through: 300.0, by: 2.0) {
    let p = pt(c1, CGFloat(a)); if a == 40 { mark.move(to: p) } else { mark.addLine(to: p) }
}
let p1 = pt(c1, 300), p2 = pt(c2, 150)
mark.addCurve(to: p2, control1: CGPoint(x: p1.x + 0.866 * 36, y: p1.y - 0.5 * 36), control2: CGPoint(x: p2.x - 0.5 * 36, y: p2.y + 0.866 * 36))
mark.addEllipse(in: CGRect(x: c2 - r, y: cy - r, width: 2 * r, height: 2 * r))
// d
mark.addEllipse(in: CGRect(x: cd - r, y: cy - r, width: 2 * r, height: 2 * r))
mark.move(to: CGPoint(x: cd + r, y: base)); mark.addLine(to: CGPoint(x: cd + r, y: cy - r - 86))
// i
mark.move(to: CGPoint(x: xi, y: base)); mark.addLine(to: CGPoint(x: xi, y: cy - r))
// a
mark.addEllipse(in: CGRect(x: ca - r, y: cy - r, width: 2 * r, height: 2 * r))
mark.move(to: CGPoint(x: ca + r, y: base)); mark.addLine(to: CGPoint(x: ca + r, y: cy - r))

let left = c1 - r - w / 2, right = ca + r + w / 2
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 22, color: NSColor(red: 1, green: 0.1, blue: 0.1, alpha: 0.35).cgColor)
ctx.addPath(mark)
ctx.setStrokeColor(red); ctx.setLineWidth(w); ctx.setLineCap(.round); ctx.setLineJoin(.round)
ctx.strokePath()
ctx.setFillColor(red); ctx.fillEllipse(in: CGRect(x: xi - 18, y: cy - r - 58, width: 36, height: 36))   // dot of the i
ctx.restoreGState()

// Rules above and below "acoustic design"
let top = base + 44, bottom = base + 116
ctx.setFillColor(red)
ctx.fill(CGRect(x: left, y: top, width: right - left, height: 9))
ctx.fill(CGRect(x: left, y: bottom, width: right - left, height: 9))

// "acoustic design", spaced out to the width of the rules
let text = "acoustic design"
let font = NSFont.systemFont(ofSize: 38, weight: .semibold)
let plain = NSAttributedString(string: text, attributes: [.font: font])
let kern = (right - left - plain.size().width) / CGFloat(text.count - 1)
let label = NSAttributedString(string: text, attributes: [.font: font, .kern: kern, .foregroundColor: NSColor(cgColor: red)!])
ctx.saveGState()
ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: 1, y: -1)     // back to y-up for text
let ls = label.size()
label.draw(at: CGPoint(x: left, y: CGFloat(size) - (top + bottom + 9) / 2 - ls.height / 2))
ctx.restoreGState()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
