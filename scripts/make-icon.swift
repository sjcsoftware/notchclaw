// Renders the NotchClaw app icon into an .iconset folder.
// Usage: swift scripts/make-icon.swift <output.iconset> [preview.png]
//
// Design ("Reach"): a coral lobster claw hanging from the MacBook notch on a short arm,
// over an indigo-to-violet squircle with a soft pink bloom.
import AppKit

let args = CommandLine.arguments.dropFirst()
let output = URL(fileURLWithPath: args.first ?? "AppIcon.iconset")
let preview = args.dropFirst().first.map { URL(fileURLWithPath: $0) }
try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [
        CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, a,
    ])!
}
func gradient(_ colors: [CGColor], _ locations: [CGFloat]? = nil) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)!
}

// Everything is drawn in a 1024-point design space.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let coral = gradient([rgb(0xFF8A66), rgb(0xFF4B5C), rgb(0xD92B4B)], [0, 0.55, 1])

/// Continuous-corner rounded rect approximating Apple's squircle.
func squircle(_ r: CGRect, radius: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let c = radius * 1.28
    p.move(to: CGPoint(x: r.minX + c, y: r.minY))
    p.addLine(to: CGPoint(x: r.maxX - c, y: r.minY))
    p.addCurve(to: CGPoint(x: r.maxX, y: r.minY + c),
               control1: CGPoint(x: r.maxX - c * 0.35, y: r.minY), control2: CGPoint(x: r.maxX, y: r.minY + c * 0.35))
    p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
    p.addCurve(to: CGPoint(x: r.maxX - c, y: r.maxY),
               control1: CGPoint(x: r.maxX, y: r.maxY - c * 0.35), control2: CGPoint(x: r.maxX - c * 0.35, y: r.maxY))
    p.addLine(to: CGPoint(x: r.minX + c, y: r.maxY))
    p.addCurve(to: CGPoint(x: r.minX, y: r.maxY - c),
               control1: CGPoint(x: r.minX + c * 0.35, y: r.maxY), control2: CGPoint(x: r.minX, y: r.maxY - c * 0.35))
    p.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
    p.addCurve(to: CGPoint(x: r.minX + c, y: r.minY),
               control1: CGPoint(x: r.minX, y: r.minY + c * 0.35), control2: CGPoint(x: r.minX + c * 0.35, y: r.minY))
    p.closeSubpath()
    return p
}

/// The notch hanging from the top edge, with concave "ears" (origin bottom-left).
func notchPath(width: CGFloat, height: CGFloat, ear: CGFloat = 26, radius: CGFloat = 44) -> CGPath {
    let top = body.maxY, nx = body.midX - width / 2, ny = top - height
    let p = CGMutablePath()
    p.move(to: CGPoint(x: nx - ear, y: top + 4))
    p.addQuadCurve(to: CGPoint(x: nx, y: top - ear), control: CGPoint(x: nx, y: top))
    p.addLine(to: CGPoint(x: nx, y: ny + radius))
    p.addQuadCurve(to: CGPoint(x: nx + radius, y: ny), control: CGPoint(x: nx, y: ny))
    p.addLine(to: CGPoint(x: nx + width - radius, y: ny))
    p.addQuadCurve(to: CGPoint(x: nx + width, y: ny + radius), control: CGPoint(x: nx + width, y: ny))
    p.addLine(to: CGPoint(x: nx + width, y: top - ear))
    p.addQuadCurve(to: CGPoint(x: nx + width + ear, y: top + 4), control: CGPoint(x: nx + width, y: top))
    p.closeSubpath()
    return p
}

/// A lobster claw pointing up in unit space: one plump mitt whose fingertips curve back toward
/// each other around a lens-shaped bite, on a short wrist (wrist near y = -0.6, tips near y = 1).
func clawPath(open: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let bottom = CGPoint(x: 0, y: -0.30)
    let leftTip = CGPoint(x: -0.03, y: 1.00)
    let rightTip = CGPoint(x: 0.09 + open * 0.30, y: 0.94 - open * 0.06)
    let notch = CGPoint(x: 0.05, y: 0.34)
    // Counterclockwise, like the wrist, so their overlap fills instead of cancelling.
    p.move(to: bottom)
    p.addCurve(to: rightTip, control1: CGPoint(x: 0.56, y: -0.22), control2: CGPoint(x: 0.62 + open * 0.15, y: 0.80))
    p.addCurve(to: notch, control1: CGPoint(x: 0.25 + open * 0.2, y: 0.80), control2: CGPoint(x: 0.24 + open * 0.1, y: 0.44))
    p.addCurve(to: leftTip, control1: CGPoint(x: -0.12, y: 0.46), control2: CGPoint(x: -0.13, y: 0.80))
    p.addCurve(to: bottom, control1: CGPoint(x: -0.60, y: 0.86), control2: CGPoint(x: -0.56, y: -0.22))
    p.closeSubpath()
    p.addRoundedRect(in: CGRect(x: -0.13, y: -0.62, width: 0.26, height: 0.40), cornerWidth: 0.10, cornerHeight: 0.10)
    return p
}

func render(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let unit = size / 1024
    ctx.scaleBy(x: unit, y: unit)
    // Shadow blur and offset ignore the CTM, so scale them by hand.
    func shadow(_ offset: CGSize, blur: CGFloat, _ color: CGColor) {
        ctx.setShadow(offset: CGSize(width: offset.width * unit, height: offset.height * unit), blur: blur * unit, color: color)
    }

    let bodyPath = squircle(body, radius: 150)
    ctx.saveGState()
    shadow(CGSize(width: 0, height: -14), blur: 34, rgb(0x000000, 0.45))
    ctx.addPath(bodyPath); ctx.setFillColor(rgb(0x000000)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bodyPath); ctx.clip()

    // Indigo-to-violet backdrop with a pink bloom behind the claw.
    ctx.drawLinearGradient(gradient([rgb(0x1A1F5C), rgb(0x4B2C9E), rgb(0x8A3FD1)], [0, 0.55, 1]),
                           start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])
    let bloom = CGPoint(x: 512, y: 380)
    ctx.drawRadialGradient(gradient([rgb(0xFF6FA8, 0.45), rgb(0xFF6FA8, 0)]), startCenter: bloom, startRadius: 0,
                           endCenter: bloom, endRadius: 440, options: [])

    // Arm out of the notch, as thick as the claw's wrist.
    let scale: CGFloat = 420, angle: CGFloat = .pi + 0.10, open: CGFloat = 0.28
    let hand = CGPoint(x: 512, y: 735)
    let arm = CGMutablePath()
    arm.move(to: CGPoint(x: 512, y: 860)); arm.addLine(to: hand)
    ctx.saveGState()
    ctx.addPath(arm); ctx.setLineWidth(scale * 0.24); ctx.setLineCap(.round)
    ctx.replacePathWithStrokedPath(); ctx.clip()
    ctx.drawLinearGradient(coral, start: CGPoint(x: 460, y: 900), end: CGPoint(x: 564, y: 700), options: [])
    ctx.restoreGState()

    // The claw, hanging from the arm with its wrist on the hand point.
    let base = CGPoint(x: hand.x - sin(angle) * 0.42 * scale, y: hand.y + cos(angle) * 0.42 * scale)
    var transform = CGAffineTransform(translationX: base.x, y: base.y).rotated(by: angle).scaledBy(x: scale, y: scale)
    let claw = clawPath(open: open).copy(using: &transform)!
    var highlightTransform = transform
    let highlight = CGPath(ellipseIn: CGRect(x: -0.40, y: 0.05, width: 0.13, height: 0.40), transform: &highlightTransform)

    ctx.saveGState()
    shadow(.zero, blur: scale * 0.18, rgb(0xFF5A7A, 0.5))
    ctx.addPath(claw); ctx.setFillColor(rgb(0xFF5A7A, 0.5)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(claw); ctx.clip()
    let box = claw.boundingBox
    ctx.drawLinearGradient(coral, start: CGPoint(x: box.minX, y: box.maxY), end: CGPoint(x: box.maxX, y: box.minY), options: [])
    ctx.addPath(highlight); ctx.setFillColor(rgb(0xFFFFFF, 0.35)); ctx.fillPath()
    ctx.restoreGState()

    // The notch on top, so the arm disappears into it.
    ctx.addPath(notchPath(width: 340, height: 120)); ctx.setFillColor(rgb(0x000000)); ctx.fillPath()

    // Gentle top sheen.
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.08), rgb(0xFFFFFF, 0)]),
                           start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.midY), options: [])
    ctx.restoreGState()

    // Hairline edge.
    ctx.addPath(bodyPath); ctx.setStrokeColor(rgb(0xFFFFFF, 0.10)); ctx.setLineWidth(2); ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let sizes: [(String, CGFloat)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, px) in sizes {
    let data = render(size: px).representation(using: .png, properties: [:])!
    try data.write(to: output.appendingPathComponent("\(name).png"))
}
if let preview {
    try render(size: 1024).representation(using: .png, properties: [:])!.write(to: preview)
}
print("Wrote \(output.path)")
