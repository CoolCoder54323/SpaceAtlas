import AppKit
import CoreText
import Foundation

let size = 1024
let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
)!
let context = NSGraphicsContext(bitmapImageRep: bitmap)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context

let bounds = NSRect(x: 76, y: 76, width: 872, height: 872)
let panel = NSBezierPath(roundedRect: bounds, xRadius: 195, yRadius: 195)
panel.addClip()
let navy = NSColor(srgbRed: 0.024, green: 0.055, blue: 0.14, alpha: 1)
let cobalt = NSColor(srgbRed: 0.10, green: 0.24, blue: 0.45, alpha: 1)
let gold = NSColor(srgbRed: 1, green: 0.78, blue: 0.42, alpha: 1)
let sunlight = NSColor(srgbRed: 1, green: 0.96, blue: 0.79, alpha: 1)
NSGradient(starting: navy, ending: cobalt)!.draw(in: bounds, angle: 70)
let chart = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../Sources/SpaceAtlas/Resources/Scenes/StarChart.jpg")
NSImage(contentsOf: chart)?.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 0.55)
gold.withAlphaComponent(0.45).setStroke()
panel.lineWidth = 12
panel.stroke()

let cg = context.cgContext
let font = CTFontCreateWithName("TimesNewRomanPS-BoldMT" as CFString, 510, nil)
var letters = Array("SA".utf16)
var glyphs = [CGGlyph](repeating: 0, count: 2)
CTFontGetGlyphsForCharacters(font, &letters, &glyphs, 2)
let monogram = CGMutablePath()
for (index, glyph) in glyphs.enumerated() {
    let letter = CTFontCreatePathForGlyph(font, glyph, nil)!
    let left = index == 0 ? 0 : monogram.boundingBoxOfPath.maxX + 14
    monogram.addPath(letter, transform: .init(translationX: left - letter.boundingBoxOfPath.minX, y: 0))
}
let box = monogram.boundingBoxOfPath
let scale = 690 / box.width
cg.saveGState()
cg.translateBy(x: 512 - box.midX * scale, y: 508 - box.midY * scale)
cg.scaleBy(x: scale, y: scale)
cg.addPath(monogram)
cg.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: navy.cgColor)
cg.setFillColor(gold.cgColor)
cg.fillPath()
cg.addPath(monogram)
cg.clip()
NSGradient(starting: gold, ending: sunlight)!.draw(in: box, angle: 90)
cg.restoreGState()

func star(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
    let path = NSBezierPath()
    for i in 0..<8 {
        let angle = CGFloat(i) * .pi / 4
        let r = i.isMultiple(of: 2) ? radius : radius * 0.24
        let p = CGPoint(x: x + cos(angle) * r, y: y + sin(angle) * r * 1.18)
        if i == 0 { path.move(to: p) } else { path.line(to: p) }
    }
    path.close()
    sunlight.setFill()
    path.fill()
}
star(513, 786, 68)
star(620, 807, 15)
let trail = NSBezierPath()
trail.move(to: CGPoint(x: 228, y: 260))
trail.curve(to: CGPoint(x: 784, y: 275), controlPoint1: CGPoint(x: 400, y: 188), controlPoint2: CGPoint(x: 656, y: 210))
trail.curve(to: CGPoint(x: 228, y: 260), controlPoint1: CGPoint(x: 591, y: 170), controlPoint2: CGPoint(x: 366, y: 188))
gold.setFill()
trail.fill()
star(784, 275, 27)
NSGraphicsContext.restoreGraphicsState()

try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
