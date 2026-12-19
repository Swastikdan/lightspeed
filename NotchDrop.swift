import AppKit

// Dynamic-Island-style floating drop zone anchored at the MacBook notch / top center edge.
// Only appears while dragging file URLs near the top of the screen; zero Accessibility permission needed.
final class NotchDropView: NSView {
  var onDrop: (([URL]) -> Void)?
  var onHoverChanged: ((Bool) -> Void)?
  private var highlighted = false
  private let glyph = MacAppDelegate.makeGalileoTemplateIcon(size: 20)

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    registerForDraggedTypes([.fileURL])
  }
  required init?(coder: NSCoder) { fatalError() }

  override func draw(_ dirtyRect: NSRect) {
    let rect = bounds.insetBy(dx: 2, dy: 2)
    let path = NSBezierPath(roundedRect: rect, xRadius: 20, yRadius: 20)
    NSColor(white: 0.04, alpha: 0.96).setFill()
    path.fill()

    if highlighted {
      NSColor.white.withAlphaComponent(0.32).setStroke()
      path.lineWidth = 1.5
      path.stroke()
    } else {
      NSColor.white.withAlphaComponent(0.12).setStroke()
      path.lineWidth = 1
      path.stroke()
    }

    // Icon + prompt label centered in the lower pill area (clears the physical notch cutout).
    let label = highlighted ? "Release to send" : "Drop to send with Galileo"
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
      .foregroundColor: NSColor.white.withAlphaComponent(highlighted ? 1.0 : 0.88),
    ]
    let text = NSAttributedString(string: label, attributes: attrs)
    let textSize = text.size()
    let iconSide: CGFloat = 18
    let gap: CGFloat = 8
    let totalW = iconSide + gap + textSize.width
    let startX = (bounds.width - totalW) / 2
    let centerY: CGFloat = 24

    // Tint template icon white using sourceAtop so it pops crisply on the black notch pill.
    let whiteGlyph = NSImage(size: NSSize(width: iconSide, height: iconSide))
    whiteGlyph.lockFocus()
    glyph.draw(in: NSRect(origin: .zero, size: NSSize(width: iconSide, height: iconSide)))
    NSColor.white.setFill()
    NSRect(origin: .zero, size: NSSize(width: iconSide, height: iconSide)).fill(using: .sourceAtop)
    whiteGlyph.unlockFocus()
    whiteGlyph.draw(
      in: NSRect(x: startX, y: centerY - iconSide / 2, width: iconSide, height: iconSide))

    text.draw(at: NSPoint(x: startX + iconSide + gap, y: centerY - textSize.height / 2))
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard
      sender.draggingPasteboard.canReadObject(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    else { return [] }
    highlighted = true
    onHoverChanged?(true)
    needsDisplay = true
    return .copy
  }

  override func draggingExited(_ sender: NSDraggingInfo?) {
    highlighted = false
    onHoverChanged?(false)
    needsDisplay = true
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    highlighted = false
    onHoverChanged?(false)
    needsDisplay = true
    guard
      let urls = sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
      !urls.isEmpty
    else { return false }
    onDrop?(urls)
    return true
  }
}

final class NotchDropController {
  weak var model: Browser?
  private var panel: NSPanel?
  private var timer: Timer?
  private var visible = false
  private var hovering = false
  private var lastChangeCount = -1
  private var dragHasFiles = false

  func start() {
    let view = NotchDropView(frame: NSRect(x: 0, y: 0, width: 280, height: 82))
    view.onDrop = { [weak self] urls in
      self?.hide()
      DispatchQueue.main.async { self?.model?.shareFiles(urls) }
    }
    view.onHoverChanged = { [weak self] inside in
      self?.hovering = inside
    }

    let p = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 280, height: 82),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    p.level = .screenSaver
    p.backgroundColor = .clear
    p.isOpaque = false
    p.hasShadow = true
    p.ignoresMouseEvents = false
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    p.contentView = view
    panel = p

    timer = Timer.scheduledTimer(withTimeInterval: 0.14, repeats: true) { [weak self] _ in
      self?.tick()
    }
  }

  private func tick() {
    let pressed = (NSEvent.pressedMouseButtons & 1) != 0
    guard pressed else {
      if visible && !hovering { hide() }
      dragHasFiles = false
      return
    }
    let pb = NSPasteboard(name: .drag)
    if pb.changeCount != lastChangeCount {
      lastChangeCount = pb.changeCount
      dragHasFiles = pb.canReadObject(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }
    guard dragHasFiles, let screen = NSScreen.main else {
      if visible && !hovering { hide() }
      return
    }
    let mouse = NSEvent.mouseLocation
    let nearTop = mouse.y >= screen.frame.maxY - 190
    let nearCenter = abs(mouse.x - screen.frame.midX) <= 280
    if nearTop && nearCenter {
      show(on: screen)
    } else if visible && !hovering {
      hide()
    }
  }

  private func show(on screen: NSScreen) {
    guard let panel, !visible else { return }
    visible = true
    let w: CGFloat = 280
    let h: CGFloat = 82
    let x = screen.frame.midX - w / 2
    let y = screen.frame.maxY - h + 6
    panel.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
    panel.alphaValue = 0
    panel.orderFrontRegardless()
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0.16
      panel.animator().alphaValue = 1
    }
  }

  private func hide() {
    guard let panel, visible else { return }
    visible = false
    hovering = false
    NSAnimationContext.runAnimationGroup({ ctx in
      ctx.duration = 0.14
      panel.animator().alphaValue = 0
    }) {
      if !self.visible { panel.orderOut(nil) }
    }
  }
}
