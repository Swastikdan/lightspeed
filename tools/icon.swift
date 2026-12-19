import AppKit

// Renders the exact Galileo dark icon (3 overlapping diagonal translucent petals on #0A0A0A).
let dir = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let side = CGFloat(size * scale)
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side), bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    // Scale 48x48 viewBox onto macOS icon squircle (padded nicely inside 1024x1024)
    let iconSize = side * (840.0 / 1024.0)
    let origin = (side - iconSize) / 2.0
    let k = iconSize / 48.0

    let rect = CGRect(x: origin, y: origin, width: iconSize, height: iconSize)
    let radius = 12.0 * k
    let box = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Subtle ambient drop shadow
    c.saveGState()
    c.setShadow(
      offset: CGSize(width: 0, height: -1.1 * k), blur: 2.0 * k,
      color: CGColor(colorSpace: cs, components: [0, 0, 0, 0.28])!)
    c.addPath(box)
    c.setFillColor(CGColor(colorSpace: cs, components: [0.039, 0.039, 0.039, 1])!)
    c.fillPath()
    c.restoreGState()

    // Base fill (#0A0A0A) + subtle sheen matching the Galileo SVG
    c.saveGState()
    c.addPath(box)
    c.clip()
    let bg = CGGradient(
      colorsSpace: cs,
      colors: [
        CGColor(colorSpace: cs, components: [0.039, 0.039, 0.039, 1])!,
        CGColor(colorSpace: cs, components: [0.135, 0.145, 0.165, 1])!,
      ] as CFArray,
      locations: [0, 1])!
    c.drawLinearGradient(
      bg,
      start: CGPoint(x: origin + 24 * k, y: origin + 48 * k),
      end: CGPoint(x: origin + 26 * k, y: origin),
      options: [])

    // Draw the 3 diagonal overlapping Galileo petals (rotated ellipses matching SVG geometry)
    let petals: [(cx: CGFloat, cy: CGFloat, alpha: CGFloat)] = [
      (19.1575, 48.0 - 19.1577, 0.78),
      (23.9993, 48.0 - 23.9991, 0.54),
      (28.8411, 48.0 - 28.8410, 0.32),
    ]
    let rx: CGFloat = 14.45 * k
    let ry: CGFloat = 5.60 * k
    for p in petals {
      c.saveGState()
      c.translateBy(x: origin + p.cx * k, y: origin + p.cy * k)
      c.rotate(by: .pi / 4.0)
      let oval = CGPath(ellipseIn: CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2), transform: nil)
      c.addPath(oval)
      c.clip()
      let petalGrad = CGGradient(
        colorsSpace: cs,
        colors: [
          CGColor(colorSpace: cs, components: [1, 1, 1, 0.90 * p.alpha])!,
          CGColor(colorSpace: cs, components: [1, 1, 1, 0.56 * p.alpha])!,
        ] as CFArray,
        locations: [0, 1])!
      c.drawLinearGradient(
        petalGrad, start: CGPoint(x: 0, y: rx), end: CGPoint(x: 0, y: -rx), options: [])
      c.restoreGState()
    }

    // Ultra-delicate inner hairline sheen
    c.setLineWidth(max(1.0, 0.7 * k))
    c.addPath(box)
    c.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.14])!)
    c.strokePath()

    c.restoreGState()
    NSGraphicsContext.current = nil
    try rep.representation(using: .png, properties: [:])!.write(
      to: dir.appendingPathComponent("icon_\(size)x\(size)\(scale==2 ? "@2x":"").png"))
  }
}
