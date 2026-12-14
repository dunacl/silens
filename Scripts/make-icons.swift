// Renders the Silens app icon (concept 2 "Quiet wave", color 20 "Night neon") and the menu-bar template image
// into App/Assets.xcassets. Drawn natively at every pixel size with CoreGraphics (no downscaling).
// Usage: swift Scripts/make-icons.swift   (from the repository root)
import AppKit
import CoreGraphics
import Foundation

let assets = URL(fileURLWithPath: "App/Assets.xcassets")

/// The wave, in the design's 100 × 100 units.
func wavePath() -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 14, y: 50))
    p.addCurve(to: CGPoint(x: 32, y: 50), control1: CGPoint(x: 20, y: 24), control2: CGPoint(x: 26, y: 24))
    // S 44 76, 50 50 → reflected control of (26,24) about (32,50) is (38,76)
    p.addCurve(to: CGPoint(x: 50, y: 50), control1: CGPoint(x: 38, y: 76), control2: CGPoint(x: 44, y: 76))
    // S 58 36, 62 50 → reflection of (44,76) about (50,50) is (56,24)
    p.addCurve(to: CGPoint(x: 62, y: 50), control1: CGPoint(x: 56, y: 24), control2: CGPoint(x: 58, y: 36))
    // S 68 57, 72 50 → reflection of (58,36) about (62,50) is (66,64)
    p.addCurve(to: CGPoint(x: 72, y: 50), control1: CGPoint(x: 66, y: 64), control2: CGPoint(x: 68, y: 57))
    p.addLine(to: CGPoint(x: 86, y: 50))
    return p
}

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

func bitmap(_ px: Int) -> CGContext {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Flip to a top-left origin, like the SVG.
    ctx.translateBy(x: 0, y: CGFloat(px)); ctx.scaleBy(x: 1, y: -1)
    return ctx
}

func save(_ ctx: CGContext, to url: URL) {
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

/// macOS icon grid: 1024 canvas, 824 body centered, continuous-looking corners, soft drop shadow.
func appIcon(_ px: Int) -> CGContext {
    let ctx = bitmap(px)
    let s = CGFloat(px) / 1024
    let body = CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let shape = CGPath(roundedRect: body, cornerWidth: 185 * s, cornerHeight: 185 * s, transform: nil)
    // Shadow (y is flipped: positive offset in device space points up, so negate).
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 20 * s, color: color(0x000000, 0.3))
    ctx.addPath(shape); ctx.setFillColor(color(0x0b1020)); ctx.fillPath()
    ctx.restoreGState()
    // Background: CSS linear-gradient(160deg, #1e1b4b, #0b1020).
    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                              colors: [color(0x1e1b4b), color(0x0b1020)] as CFArray, locations: [0, 1])!
    let angle = 160.0 * .pi / 180   // CSS: 0deg points up, clockwise; (sin, -cos) is that direction in y-down
    let dx = CGFloat(sin(angle)), dy = CGFloat(-cos(angle))
    let half = (abs(body.width * dx) + abs(body.height * dy)) / 2
    let c = CGPoint(x: body.midX, y: body.midY)
    // The context is flipped to y-down, like CSS, so the direction applies as is.
    ctx.drawLinearGradient(gradient, start: CGPoint(x: c.x - dx * half, y: c.y - dy * half),
                           end: CGPoint(x: c.x + dx * half, y: c.y + dy * half), options: [])
    // Hairline edge, as in the mockups.
    ctx.addPath(shape); ctx.setStrokeColor(color(0x000000, 0.12)); ctx.setLineWidth(max(1, 2 * s)); ctx.strokePath()
    // Wave: the 100-unit design maps onto the 824 body.
    let u = 8.24 * s
    ctx.translateBy(x: body.minX, y: body.minY); ctx.scaleBy(x: u, y: u)
    ctx.addPath(wavePath())
    // Thicker at tiny sizes so the line survives 16 px.
    ctx.setLineWidth(px <= 32 ? 8 : 6)
    ctx.setLineCap(.round); ctx.setLineJoin(.round); ctx.setStrokeColor(color(0x22d3ee)); ctx.strokePath()
    ctx.restoreGState()
    return ctx
}

/// Menu-bar template: black on transparent, 18 pt square; macOS tints it for light/dark menu bars.
func menuBarIcon(scale: Int) -> CGContext {
    let px = 18 * scale
    let ctx = bitmap(px)
    let pt = CGFloat(scale)
    // Wave spans x 14…86, y ~24…76 in design units → 72 units wide; fit 16 pt wide, centered.
    let u = 16 * pt / 72
    ctx.translateBy(x: (CGFloat(px) - 72 * u) / 2 - 14 * u, y: CGFloat(px) / 2 - 50 * u)
    ctx.scaleBy(x: u, y: u)
    ctx.addPath(wavePath())
    ctx.setLineWidth(1.7 * pt / u)
    ctx.setLineCap(.round); ctx.setLineJoin(.round); ctx.setStrokeColor(color(0x000000)); ctx.strokePath()
    return ctx
}

// App icon set
let iconSet = assets.appendingPathComponent("AppIcon.appiconset")
try? FileManager.default.createDirectory(at: iconSet, withIntermediateDirectories: true)
var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = points * scale
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        save(appIcon(px), to: iconSet.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let iconJSON: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try! JSONSerialization.data(withJSONObject: iconJSON, options: [.prettyPrinted, .sortedKeys])
    .write(to: iconSet.appendingPathComponent("Contents.json"))

// Menu-bar template image set
let menuSet = assets.appendingPathComponent("MenuBarIcon.imageset")
try? FileManager.default.createDirectory(at: menuSet, withIntermediateDirectories: true)
save(menuBarIcon(scale: 1), to: menuSet.appendingPathComponent("menubar.png"))
save(menuBarIcon(scale: 2), to: menuSet.appendingPathComponent("menubar@2x.png"))
let menuJSON: [String: Any] = [
    "images": [["idiom": "universal", "filename": "menubar.png", "scale": "1x"],
               ["idiom": "universal", "filename": "menubar@2x.png", "scale": "2x"]],
    "info": ["author": "xcode", "version": 1],
    "properties": ["template-rendering-intent": "template"],
]
try! JSONSerialization.data(withJSONObject: menuJSON, options: [.prettyPrinted, .sortedKeys])
    .write(to: menuSet.appendingPathComponent("Contents.json"))
print("wrote \(images.count) app icon images and 2 menu-bar images")
