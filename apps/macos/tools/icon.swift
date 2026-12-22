import AppKit

// Renders the exact Lightspeed app icon (3-wave mark inside #0A0A0A or #22262F squircle).
let args = CommandLine.arguments
let dir = URL(fileURLWithPath: args[1])
let isDark = args.contains("--dark")

for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let side = CGFloat(size * scale)
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side), bitsPerSample: 8,
      samplesPerPixel: isDark ? 4 : 2, hasAlpha: true, isPlanar: false,
      colorSpaceName: isDark ? .deviceRGB : .deviceWhite,
      bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    // Scale 48x48 viewBox onto standard macOS icon squircle grid (840/1024).
    let iconSize = side * (840.0 / 1024.0)
    let origin = (side - iconSize) / 2.0
    let k = iconSize / 48.0

    let rect = CGRect(x: origin, y: origin, width: iconSize, height: iconSize)
    let radius = 12.0 * k
    let box = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Base fill (#0A0A0A light tile / #22262F dark tile) + subtle ambient drop shadow.
    let base: (CGFloat, CGFloat, CGFloat) = isDark ? (0.133, 0.149, 0.184) : (0.039, 0.039, 0.039)
    let topSheen: (CGFloat, CGFloat, CGFloat) =
      isDark ? (0.235, 0.251, 0.282) : (0.155, 0.155, 0.155)

    c.saveGState()
    c.setShadow(
      offset: CGSize(width: 0, height: -1.1 * k), blur: 2.0 * k,
      color: CGColor(colorSpace: cs, components: [0, 0, 0, 0.28])!)
    c.addPath(box)
    c.setFillColor(CGColor(colorSpace: cs, components: [base.0, base.1, base.2, 1])!)
    c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(box)
    c.clip()

    // Subtle vertical linear sheen (white 0% -> 12% matching SVG).
    let bg = CGGradient(
      colorsSpace: cs,
      colors: [
        CGColor(colorSpace: cs, components: [base.0, base.1, base.2, 1])!,
        CGColor(colorSpace: cs, components: [topSheen.0, topSheen.1, topSheen.2, 1])!,
      ] as CFArray,
      locations: [0, 1])!
    c.drawLinearGradient(
      bg,
      start: CGPoint(x: origin + 24 * k, y: origin + 48 * k),
      end: CGPoint(x: origin + 26 * k, y: origin),
      options: [])

    // Exact Lightspeed 3-wave path scaled inside x:[6,42], y:[15,33], radius=9.
    // Build each shape explicitly with move(to:) so CoreGraphics never connects subpaths.
    let mark = CGMutablePath()
    let cy = origin + 24 * k
    let r = 9 * k
    // Left half-disc centered at (15, 24)
    mark.move(to: CGPoint(x: origin + 15 * k, y: cy + r))
    mark.addArc(
      center: CGPoint(x: origin + 15 * k, y: cy), radius: r,
      startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: false)
    mark.closeSubpath()
    // Middle half-disc centered at (24, 24)
    mark.move(to: CGPoint(x: origin + 24 * k, y: cy + r))
    mark.addArc(
      center: CGPoint(x: origin + 24 * k, y: cy), radius: r,
      startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: false)
    mark.closeSubpath()
    // Full disc centered at (33, 24)
    mark.addEllipse(in: CGRect(x: origin + 24 * k, y: cy - r, width: 2 * r, height: 2 * r))

    c.saveGState()
    c.addPath(mark)
    c.clip()
    let fg = CGGradient(
      colorsSpace: cs,
      colors: [
        CGColor(colorSpace: cs, components: [1, 1, 1, 0.90])!,
        CGColor(colorSpace: cs, components: [1, 1, 1, 0.56])!,
      ] as CFArray,
      locations: [0, 1])!
    c.drawLinearGradient(
      fg,
      start: CGPoint(x: origin + 24 * k, y: origin + 33 * k),
      end: CGPoint(x: origin + 24 * k, y: origin + 15 * k),
      options: [])
    c.restoreGState()

    // Subtle rim border matching SVG stroke gradient.
    c.setLineWidth(max(1.0, 0.85 * k))
    c.addPath(box)
    c.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.14])!)
    c.strokePath()

    c.restoreGState()
    NSGraphicsContext.current = nil
    try rep.representation(using: .png, properties: [:])!.write(
      to: dir.appendingPathComponent("icon_\(size)x\(size)\(scale==2 ? "@2x":"").png"))
  }
}
