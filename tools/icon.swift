import AppKit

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
    c.scaleBy(x: side / 1024, y: side / 1024)

    // macOS-proportioned squircle with subtle ambient drop shadow
    let outer = NSRect(x: 92, y: 92, width: 840, height: 840)
    let box = NSBezierPath(roundedRect: outer, xRadius: 196, yRadius: 196)
    c.saveGState()
    c.setShadow(
      offset: CGSize(width: 0, height: -18), blur: 32,
      color: CGColor(colorSpace: cs, components: [0.02, 0.07, 0.22, 0.34])!)
    c.setFillColor(CGColor(colorSpace: cs, components: [0.04, 0.11, 0.28, 1])!)
    box.fill()
    c.restoreGState()

    let bg = CGGradient(
      colorsSpace: cs,
      colors: [
        CGColor(colorSpace: cs, components: [0.047, 0.098, 0.278, 1])!,
        CGColor(colorSpace: cs, components: [0.047, 0.329, 0.902, 1])!,
        CGColor(colorSpace: cs, components: [0.102, 0.776, 0.988, 1])!,
      ] as CFArray,
      locations: [0, 0.54, 1])!
    let topGlow = CGGradient(
      colorsSpace: cs,
      colors: [
        CGColor(colorSpace: cs, components: [0.64, 0.95, 1.0, 0.55])!,
        CGColor(colorSpace: cs, components: [0.22, 0.64, 1.0, 0.12])!,
        CGColor(colorSpace: cs, components: [0.05, 0.12, 0.30, 0.0])!,
      ] as CFArray,
      locations: [0, 0.45, 1])!
    let deepCorner = CGGradient(
      colorsSpace: cs,
      colors: [
        CGColor(colorSpace: cs, components: [0.02, 0.06, 0.20, 0.48])!,
        CGColor(colorSpace: cs, components: [0.02, 0.06, 0.20, 0.0])!,
      ] as CFArray,
      locations: [0, 1])!
    let rimGrad = CGGradient(
      colorsSpace: cs,
      colors: [
        CGColor(colorSpace: cs, components: [1, 1, 1, 0.58])!,
        CGColor(colorSpace: cs, components: [1, 1, 1, 0.08])!,
        CGColor(colorSpace: cs, components: [0.0, 0.06, 0.20, 0.30])!,
      ] as CFArray,
      locations: [0, 0.36, 1])!

    c.saveGState()
    box.addClip()
    c.drawLinearGradient(
      bg, start: CGPoint(x: 160, y: 940), end: CGPoint(x: 860, y: 80), options: [])
    c.drawRadialGradient(
      topGlow, startCenter: CGPoint(x: 785, y: 830), startRadius: 0,
      endCenter: CGPoint(x: 785, y: 830), endRadius: 620, options: [])
    c.drawRadialGradient(
      deepCorner, startCenter: CGPoint(x: 190, y: 150), startRadius: 0,
      endCenter: CGPoint(x: 190, y: 150), endRadius: 560, options: [])

    // Subtle frosted glass portal pill framing the twin lanes
    let portalRect = CGRect(x: 204, y: 274, width: 616, height: 476)
    let portal = CGPath(roundedRect: portalRect, cornerWidth: 148, cornerHeight: 148, transform: nil)
    c.saveGState()
    c.addPath(portal)
    c.setFillColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.075])!)
    c.fillPath()
    c.addPath(portal)
    c.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.20])!)
    c.setLineWidth(6)
    c.strokePath()
    c.restoreGState()

    // Inner glass rim stroke on the squircle
    c.saveGState()
    c.setLineWidth(10)
    c.addPath(
      CGPath(
        roundedRect: CGRect(x: 97, y: 97, width: 830, height: 830), cornerWidth: 191,
        cornerHeight: 191, transform: nil))
    c.replacePathWithStrokedPath()
    c.clip()
    c.drawLinearGradient(
      rimGrad, start: CGPoint(x: 512, y: 932), end: CGPoint(x: 512, y: 92), options: [])
    c.restoreGState()

    // Helper: draw one sleek gradient-stroked transfer lane
    func drawLane(top: Bool) {
      c.saveGState()
      if !top {
        c.translateBy(x: 1024, y: 1024)
        c.rotate(by: .pi)
      }
      let lane = CGMutablePath()
      lane.move(to: CGPoint(x: 312, y: 626))
      lane.addLine(to: CGPoint(x: 696, y: 626))
      lane.move(to: CGPoint(x: 598, y: 722))
      lane.addLine(to: CGPoint(x: 706, y: 626))
      lane.addLine(to: CGPoint(x: 598, y: 530))

      // Grounded drop shadow
      c.saveGState()
      c.setShadow(
        offset: CGSize(width: 0, height: -14), blur: 22,
        color: CGColor(colorSpace: cs, components: [0.02, 0.08, 0.26, 0.34])!)
      c.setLineCap(.round)
      c.setLineJoin(.round)
      c.setLineWidth(66)
      c.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.92])!)
      c.addPath(lane)
      c.strokePath()
      c.restoreGState()

      // Smooth gradient fill clipped to the stroked lane path
      c.setLineCap(.round)
      c.setLineJoin(.round)
      c.setLineWidth(66)
      c.addPath(lane)
      c.replacePathWithStrokedPath()
      c.clip()
      let laneGrad = top
        ? CGGradient(
          colorsSpace: cs,
          colors: [
            CGColor(colorSpace: cs, components: [0.76, 0.92, 1.0, 0.85])!,
            CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 1.0])!,
          ] as CFArray, locations: [0, 1])!
        : CGGradient(
          colorsSpace: cs,
          colors: [
            CGColor(colorSpace: cs, components: [0.42, 0.88, 1.0, 0.82])!,
            CGColor(colorSpace: cs, components: [0.88, 0.98, 1.0, 1.0])!,
          ] as CFArray, locations: [0, 1])!
      c.drawLinearGradient(
        laneGrad, start: CGPoint(x: 270, y: 626), end: CGPoint(x: 740, y: 626), options: [])
      c.restoreGState()
    }
    drawLane(top: true)
    drawLane(top: false)

    c.restoreGState()
    NSGraphicsContext.current = nil
    try rep.representation(using: .png, properties: [:])!.write(
      to: dir.appendingPathComponent("icon_\(size)x\(size)\(scale==2 ? "@2x":"").png"))
  }
}
