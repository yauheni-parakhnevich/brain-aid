// Draws the app icon: `swift scripts/make-icon.swift <out.png> [size]`.
// A dark rounded square with teleprompter lines fading in and out, an amber
// reading band across the middle, and a sparkle for the suggestions.
import AppKit

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: make-icon.swift <out.png> [size]"); exit(2) }
let size = args.count > 2 ? Int(args[2])! : 1024
let s = CGFloat(size) / 1024    // everything below is in 1024-point units

guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let ctx = NSGraphicsContext(bitmapImageRep: rep) else { exit(1) }
NSGraphicsContext.current = ctx
let cg = ctx.cgContext
cg.scaleBy(x: s, y: s)
let space = CGColorSpaceCreateDeviceRGB()
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r / 255, g / 255, b / 255, a])!
}

// macOS icon grid: an 824-point rounded square centred on the 1024 canvas.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

// Drop shadow under the tile.
cg.saveGState()
cg.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0, 0, 0.35))
cg.addPath(tilePath); cg.setFillColor(rgb(20, 22, 48)); cg.fillPath()
cg.restoreGState()

// Background: indigo at the top to near-black navy at the bottom.
cg.saveGState()
cg.addPath(tilePath); cg.clip()
let bg = CGGradient(colorsSpace: space, colors: [rgb(58, 52, 140), rgb(16, 18, 44)] as CFArray, locations: [0, 1])!
cg.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

// Reading band: a soft amber glow across the middle.
let bandY: CGFloat = 470, bandH: CGFloat = 104
let band = CGGradient(colorsSpace: space,
                      colors: [rgb(255, 184, 76, 0), rgb(255, 184, 76, 0.22), rgb(255, 184, 76, 0)] as CFArray,
                      locations: [0, 0.5, 1])!
cg.drawLinearGradient(band, start: CGPoint(x: 512, y: bandY - 40), end: CGPoint(x: 512, y: bandY + bandH + 40),
                      options: [])
cg.setFillColor(rgb(255, 184, 76, 0.9))
cg.fill(CGRect(x: 100, y: bandY - 3, width: 824, height: 5))
cg.fill(CGRect(x: 100, y: bandY + bandH - 2, width: 824, height: 5))

// Script lines: (centre y, width). Brightest in the band, fading away from it.
let lines: [(CGFloat, CGFloat)] = [
    (790, 380), (710, 430), (630, 520),           // clear of the sparkle
    (522, 600),                                   // the line being read
    (414, 500), (334, 560), (254, 400),
]
let left: CGFloat = 212, thick: CGFloat = 34
for (y, w) in lines {
    let reading = y == 522
    let alpha = reading ? 1 : max(0.18, 0.78 - abs(y - 522) / 420)
    cg.setFillColor(reading ? rgb(255, 236, 200) : rgb(214, 218, 255, alpha))
    let h = reading ? thick + 6 : thick
    let r = CGRect(x: left, y: y - h / 2, width: w, height: h)
    cg.addPath(CGPath(roundedRect: r, cornerWidth: h / 2, cornerHeight: h / 2, transform: nil))
    cg.fillPath()
}
cg.restoreGState()

// Sparkle (four-pointed star) at the top right: the suggestions.
func sparkle(cx: CGFloat, cy: CGFloat, r: CGFloat, color: CGColor) {
    let p = CGMutablePath()
    let k = r * 0.22   // waist: how pinched the star is
    p.move(to: CGPoint(x: cx, y: cy + r))
    p.addQuadCurve(to: CGPoint(x: cx + r, y: cy), control: CGPoint(x: cx + k, y: cy + k))
    p.addQuadCurve(to: CGPoint(x: cx, y: cy - r), control: CGPoint(x: cx + k, y: cy - k))
    p.addQuadCurve(to: CGPoint(x: cx - r, y: cy), control: CGPoint(x: cx - k, y: cy - k))
    p.addQuadCurve(to: CGPoint(x: cx, y: cy + r), control: CGPoint(x: cx - k, y: cy + k))
    cg.saveGState()
    cg.setShadow(offset: .zero, blur: r * 0.6, color: rgb(255, 184, 76, 0.8))
    cg.addPath(p); cg.setFillColor(color); cg.fillPath()
    cg.restoreGState()
}
sparkle(cx: 770, cy: 770, r: 92, color: rgb(255, 205, 110))
sparkle(cx: 846, cy: 660, r: 38, color: rgb(255, 226, 170))

// Subtle top highlight on the tile edge.
cg.saveGState()
cg.addPath(tilePath); cg.setStrokeColor(rgb(255, 255, 255, 0.10)); cg.setLineWidth(3); cg.strokePath()
cg.restoreGState()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
