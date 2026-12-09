// Renders the app icon: swift Sources/icon.swift <output.png>
import AppKit
import CoreGraphics

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8,
                    bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [r / 255, g / 255, b / 255, a])!
}
func gradient(_ colors: [CGColor], _ locs: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locs)!
}

// --- Tile (macOS icon grid: 824pt body, centered) ---
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)

// Drop shadow under the tile
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(20, 0, 40, 0.28))
ctx.addPath(tilePath); ctx.setFillColor(rgb(60, 30, 120)); ctx.fillPath()
ctx.restoreGState()

// Background gradient: indigo → magenta → coral
ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()
ctx.drawLinearGradient(
    gradient([rgb(52, 36, 160), rgb(140, 40, 190), rgb(232, 72, 140), rgb(255, 140, 100)], [0, 0.4, 0.75, 1]),
    start: CGPoint(x: 160, y: 960), end: CGPoint(x: 880, y: 90), options: [])

// Soft glow blobs
ctx.drawRadialGradient(gradient([rgb(255, 255, 255, 0.28), rgb(255, 255, 255, 0)], [0, 1]),
                       startCenter: CGPoint(x: 300, y: 820), startRadius: 0,
                       endCenter: CGPoint(x: 300, y: 820), endRadius: 420, options: [])
ctx.drawRadialGradient(gradient([rgb(255, 200, 120, 0.35), rgb(255, 200, 120, 0)], [0, 1]),
                       startCenter: CGPoint(x: 760, y: 220), startRadius: 0,
                       endCenter: CGPoint(x: 760, y: 220), endRadius: 380, options: [])

// --- Waveform band behind everything ---
ctx.saveGState()
let barW: CGFloat = 22, gap: CGFloat = 14
var x: CGFloat = 130
var i = 0
while x < 900 {
    let t = CGFloat(i)
    let h = 60 + abs(sin(t * 0.55) * 120 + sin(t * 1.3) * 50)
    let bar = CGRect(x: x, y: 470 - h / 2, width: barW, height: h)
    ctx.addPath(CGPath(roundedRect: bar, cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil))
    x += barW + gap; i += 1
}
ctx.setFillColor(rgb(255, 255, 255, 0.13)); ctx.fillPath()
ctx.restoreGState()

// --- Film strip (tilted, upper left) ---
ctx.saveGState()
ctx.translateBy(x: 275, y: 715); ctx.rotate(by: 0.32)
let film = CGRect(x: -150, y: -70, width: 300, height: 140)
ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: rgb(30, 0, 60, 0.35))
ctx.addPath(CGPath(roundedRect: film, cornerWidth: 18, cornerHeight: 18, transform: nil))
ctx.setFillColor(rgb(255, 255, 255, 0.9)); ctx.fillPath()
ctx.setShadow(offset: .zero, blur: 0, color: nil)
// frames
for k in 0..<3 {
    let f = CGRect(x: -128 + CGFloat(k) * 88, y: -40, width: 80, height: 80)
    ctx.addPath(CGPath(roundedRect: f, cornerWidth: 10, cornerHeight: 10, transform: nil))
}
ctx.setFillColor(rgb(110, 60, 200, 0.85)); ctx.fillPath()
// sprocket holes
for k in 0..<9 {
    let hx = -138 + CGFloat(k) * 33
    ctx.addPath(CGPath(roundedRect: CGRect(x: hx, y: 50, width: 16, height: 11), cornerWidth: 3, cornerHeight: 3, transform: nil))
    ctx.addPath(CGPath(roundedRect: CGRect(x: hx, y: -61, width: 16, height: 11), cornerWidth: 3, cornerHeight: 3, transform: nil))
}
ctx.setFillColor(rgb(110, 60, 200, 0.6)); ctx.fillPath()
ctx.restoreGState()

// --- Music note (upper right) ---
ctx.saveGState()
ctx.translateBy(x: 740, y: 660); ctx.rotate(by: -0.18)
ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: rgb(30, 0, 60, 0.35))
// Draw into a transparency layer so the pieces merge and share one shadow.
ctx.setAlpha(0.93)
ctx.beginTransparencyLayer(auxiliaryInfo: nil)
ctx.setFillColor(rgb(255, 255, 255))
ctx.fillEllipse(in: CGRect(x: -95, y: -95, width: 78, height: 60))
ctx.fillEllipse(in: CGRect(x: 25, y: -65, width: 78, height: 60))
ctx.fill(CGRect(x: -32, y: -70, width: 16, height: 196))
ctx.fill(CGRect(x: 88, y: -40, width: 16, height: 190))
let beam = CGMutablePath()
beam.move(to: CGPoint(x: -32, y: 92)); beam.addLine(to: CGPoint(x: 104, y: 122))
beam.addLine(to: CGPoint(x: 104, y: 156)); beam.addLine(to: CGPoint(x: -32, y: 126)); beam.closeSubpath()
ctx.addPath(beam); ctx.fillPath()
ctx.endTransparencyLayer()
ctx.restoreGState()

// --- Tray ---
ctx.saveGState()
let tray = CGMutablePath()
tray.move(to: CGPoint(x: 270, y: 330))
tray.addLine(to: CGPoint(x: 270, y: 250))
tray.addQuadCurve(to: CGPoint(x: 320, y: 200), control: CGPoint(x: 270, y: 200))
tray.addLine(to: CGPoint(x: 704, y: 200))
tray.addQuadCurve(to: CGPoint(x: 754, y: 250), control: CGPoint(x: 754, y: 200))
tray.addLine(to: CGPoint(x: 754, y: 330))
ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: rgb(30, 0, 60, 0.4))
ctx.addPath(tray)
ctx.setLineWidth(44); ctx.setLineCap(.round); ctx.setLineJoin(.round)
ctx.setStrokeColor(rgb(255, 255, 255, 0.95)); ctx.strokePath()
ctx.restoreGState()

// Glow where the arrow lands
ctx.drawRadialGradient(gradient([rgb(255, 255, 255, 0.45), rgb(255, 255, 255, 0)], [0, 1]),
                       startCenter: CGPoint(x: 512, y: 270), startRadius: 0,
                       endCenter: CGPoint(x: 512, y: 270), endRadius: 170, options: [])

// --- Big download arrow ---
let arrow = CGMutablePath()
arrow.move(to: CGPoint(x: 512, y: 250))           // tip
arrow.addLine(to: CGPoint(x: 340, y: 430))
arrow.addLine(to: CGPoint(x: 450, y: 430))
arrow.addLine(to: CGPoint(x: 450, y: 760))
arrow.addLine(to: CGPoint(x: 574, y: 760))
arrow.addLine(to: CGPoint(x: 574, y: 430))
arrow.addLine(to: CGPoint(x: 684, y: 430))
arrow.closeSubpath()
let rounded = arrow.copy(strokingWithWidth: 40, lineCap: .round, lineJoin: .round, miterLimit: 10)
let arrowShape = CGMutablePath(); arrowShape.addPath(arrow); arrowShape.addPath(rounded)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 34, color: rgb(40, 0, 70, 0.5))
ctx.addPath(arrowShape); ctx.setFillColor(rgb(255, 255, 255)); ctx.fillPath()
ctx.restoreGState()

// Glossy shading on the arrow
ctx.saveGState()
ctx.addPath(arrowShape); ctx.clip()
ctx.drawLinearGradient(gradient([rgb(255, 255, 255), rgb(240, 232, 255), rgb(255, 214, 230)], [0, 0.55, 1]),
                       start: CGPoint(x: 400, y: 800), end: CGPoint(x: 620, y: 220), options: [])
ctx.restoreGState()

ctx.restoreGState() // tile clip

// Thin inner rim highlight
ctx.saveGState()
ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 2, dy: 2), cornerWidth: 184, cornerHeight: 184, transform: nil))
ctx.setStrokeColor(rgb(255, 255, 255, 0.25)); ctx.setLineWidth(4); ctx.strokePath()
ctx.restoreGState()

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
