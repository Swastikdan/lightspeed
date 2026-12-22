import AppKit

// Finder supplies the live icons and their localized labels over this artwork.
for scale in [1, 2] {
  let image = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 660 * scale, pixelsHigh: 370 * scale,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
  let c = NSGraphicsContext.current!.cgContext
  c.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
  // Repeated scanlines keep the Retina installer background compressible.
  for row in 0..<370 {
    let t = CGFloat(row) / 369
    c.setFillColor(
      NSColor(srgbRed: 0.82 + 0.18 * t, green: 0.87 + 0.13 * t, blue: 0.94 + 0.06 * t, alpha: 1)
        .cgColor)
    c.fill(CGRect(x: 0, y: CGFloat(row), width: 660, height: 1))
  }

  // Flowing lines echo the wave mark and leave the labels clear.
  for i in 0..<58 {
    let t = CGFloat(i) / 57
    c.setStrokeColor(NSColor.white.withAlphaComponent(0.65 - 0.44 * t).cgColor)
    c.setLineWidth(1.3 - 0.8 * t)
    c.move(to: CGPoint(x: -10, y: 155 + 130 * t))
    c.addCurve(
      to: CGPoint(x: 670, y: 100 + 190 * t), control1: CGPoint(x: 180, y: -200 + 270 * t),
      control2: CGPoint(x: 480, y: 210 - 350 * t))
    c.strokePath()
  }

  let ink = NSColor(white: 0.09, alpha: 1)
  func centered(_ title: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight) {
    let text = NSAttributedString(
      string: title,
      attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: ink])
    text.draw(at: CGPoint(x: 330 - text.size().width / 2, y: y))
  }
  centered("Install Lightspeed", y: 290, size: 28, weight: .bold)
  centered(
    "Drag Lightspeed to Applications, then open it from there.", y: 263, size: 15, weight: .regular)

  c.setStrokeColor(ink.cgColor)
  c.setLineCap(.round)
  c.setLineJoin(.round)
  c.setLineWidth(4)
  c.move(to: CGPoint(x: 263, y: 165))
  c.addQuadCurve(to: CGPoint(x: 397, y: 165), control: CGPoint(x: 330, y: 212))
  c.addLines(between: [CGPoint(x: 386, y: 188), CGPoint(x: 397, y: 165), CGPoint(x: 372, y: 161)])
  c.strokePath()

  let name = scale == 1 ? "background.png" : "background@2x.png"
  try image.representation(using: .png, properties: [:])!.write(
    to: URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name))
}
