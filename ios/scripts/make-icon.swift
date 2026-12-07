// Renders the app icon in the dashboard's look: a dark diagonal gradient (#313338 to #14161b)
// and a bold block H in an amber gradient (#fff4d6, #ffb445, #e07a2e). iOS rounds the corners.
// It writes the three Home Screen appearances into the app icon set folder:
//   icon-1024.png         the default, the H on the dark tile
//   icon-1024-dark.png    Dark: the same amber H on a transparent background (iOS draws the tile)
//   icon-1024-tinted.png  Tinted: the H in grayscale on a transparent background (iOS tints it)
// Run: swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset
import AppKit

enum Look { case light, dark, tinted }

let size = 1024.0
let folder = CommandLine.arguments[1]

func render(_ look: Look, to out: String) {
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
let space = CGColorSpaceCreateDeviceRGB()

func rgb(_ hex: UInt32) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

// Background: top left #313338 to bottom right #14161b (y up in CG). Dark and Tinted leave it
// transparent, as Apple asks, so the system's own tile shows through.
if look == .light {
    let bg = CGGradient(colorsSpace: space, colors: [rgb(0x313338), rgb(0x14161B)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: size), end: CGPoint(x: size, y: 0), options: [])
}

// The H: two posts and a bar, slightly rounded, filled with the amber gradient top to bottom.
let post = 168.0, height = 560.0, gap = 216.0, bar = 136.0, radius = 28.0
let left = (size - (post * 2 + gap)) / 2, bottom = (size - height) / 2
let shape = CGMutablePath()
shape.addRoundedRect(in: CGRect(x: left, y: bottom, width: post, height: height), cornerWidth: radius, cornerHeight: radius)
shape.addRoundedRect(in: CGRect(x: left + post + gap, y: bottom, width: post, height: height), cornerWidth: radius, cornerHeight: radius)
shape.addRect(CGRect(x: left + post - 2, y: bottom + (height - bar) / 2, width: gap + 4, height: bar))

// A soft glow under the letter (not in Tinted, where only the glyph's lightness counts).
if look != .tinted {
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 60, color: CGColor(red: 0.88, green: 0.48, blue: 0.18, alpha: 0.35))
ctx.addPath(shape); ctx.setFillColor(rgb(0xFFB445)); ctx.fillPath()
ctx.restoreGState()
}

ctx.saveGState()
ctx.addPath(shape); ctx.clip()
// Tinted keeps the gradient's shape in grays: white at the top to a light gray at the foot, so
// the tinted glyph stays bright on the system's dark glass.
let stops = look == .tinted ? [rgb(0xFFFFFF), rgb(0xE6E6E6), rgb(0xBDBDBD)] : [rgb(0xFFF4D6), rgb(0xFFB445), rgb(0xE07A2E)]
let amber = CGGradient(colorsSpace: space, colors: stops as CFArray, locations: [0, 0.45, 1])!
ctx.drawLinearGradient(amber, start: CGPoint(x: 0, y: bottom + height), end: CGPoint(x: 0, y: bottom), options: [])
ctx.restoreGState()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
}

render(.light, to: folder + "/icon-1024.png")
render(.dark, to: folder + "/icon-1024-dark.png")
render(.tinted, to: folder + "/icon-1024-tinted.png")
