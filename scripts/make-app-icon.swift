// Draws the app icon: a ring of category colors around a "6" on indigo.
// Usage: swift scripts/make-app-icon.swift ios/SixMoney/Assets.xcassets/AppIcon.appiconset/icon-1024.png
import AppKit
import CoreGraphics
import Foundation

let size = 1024
let output = CommandLine.arguments.dropFirst().first ?? "icon-1024.png"

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
)!

func color(_ hex: UInt32) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: 1
    )
}

// Background: a vertical indigo gradient. iOS applies the rounded mask itself.
let gradient = CGGradient(colorsSpace: space, colors: [color(0x4A54C4), color(0x262C78)] as CFArray, locations: [0, 1])!
context.drawLinearGradient(
    gradient, start: CGPoint(x: 0, y: CGFloat(size)), end: CGPoint(x: 0, y: 0), options: []
)

// A ring split into segments, like the Categories screen.
let center = CGPoint(x: CGFloat(size) / 2, y: CGFloat(size) / 2)
let radius: CGFloat = 330
let segments: [(share: CGFloat, hex: UInt32)] = [
    (0.34, 0xEDB23C), (0.22, 0x5DB4EE), (0.18, 0x5FD0B5), (0.14, 0xE0668E), (0.12, 0xE0782F),
]
let gap: CGFloat = 0.05
var angle = CGFloat.pi / 2
context.setLineWidth(84)
context.setLineCap(.butt)
for segment in segments {
    let sweep = segment.share * 2 * .pi
    context.setStrokeColor(color(segment.hex))
    context.addArc(center: center, radius: radius, startAngle: angle - gap / 2, endAngle: angle - sweep + gap / 2, clockwise: true)
    context.strokePath()
    angle -= sweep
}

// The numeral.
let graphics = NSGraphicsContext(cgContext: context, flipped: false)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = graphics
let font = NSFont.systemFont(ofSize: 400, weight: .semibold)
let text = NSAttributedString(string: "6", attributes: [.font: font, .foregroundColor: NSColor.white])
let line = CTLineCreateWithAttributedString(text)
let glyphs = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
context.textPosition = CGPoint(x: center.x - glyphs.midX, y: center.y - glyphs.midY)
CTLineDraw(line, context)
NSGraphicsContext.restoreGraphicsState()

let image = context.makeImage()!
let bitmap = NSBitmapImageRep(cgImage: image)
let data = bitmap.representation(using: .png, properties: [:])!
try data.write(to: URL(fileURLWithPath: output))
print("Wrote \(output)")
