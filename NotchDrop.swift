import AppKit

// Dynamic-Island-style floating drop zone anchored below the MacBook notch.
// Fixes drag-release timing, implements prepareForDragOperation & draggingUpdated,
// reads both file URLs and NSFilenamesPboardType, and keeps the pill visible briefly on release.
final class NotchDropView: NSView {
  var onDrop: (([URL]) -> Void)?
  var onHoverChanged: ((Bool) -> Void)?
  private var highlighted = false
  private var statusText: String?
  private let glyph = MacAppDelegate.makeGalileoTemplateIcon(size: 18)

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    registerForDraggedTypes([.fileURL, NSPasteboard.PasteboardType("NSFilenamesPboardType")])
  }
  required init?(coder: NSCoder) { fatalError() }

  func flashStatus(_ text: String) {
    statusText = text
    highlighted = false
    needsDisplay = true
  }

  func resetStatus() {
    statusText = nil
    highlighted = false
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    let rect = bounds.insetBy(dx: 2, dy: 2)
    let path = NSBezierPath(roundedRect: rect, xRadius: 19, yRadius: 19)
    NSColor(white: 0.05, alpha: 0.96).setFill()
    path.fill()

    NSColor.white.withAlphaComponent(highlighted ? 0.42 : 0.14).setStroke()
    path.lineWidth = highlighted ? 1.5 : 1.0
    path.stroke()

    let label = statusText ?? (highlighted ? "Release to send" : "Drop to send with Galileo")
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
      .foregroundColor: NSColor.white.withAlphaComponent(highlighted || statusText != nil ? 1.0 : 0.90),
    ]
    let text = NSAttributedString(string: label, attributes: attrs)
    let textSize = text.size()
    let iconSide: CGFloat = 17
    let gap: CGFloat = 8
    let totalW = iconSide + gap + textSize.width
    let startX = (bounds.width - totalW) / 2
    let centerY = bounds.height / 2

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

  private func extractURLs(_ pasteboard: NSPasteboard) -> [URL] {
    if let urls = pasteboard.readObjects(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
      !urls.isEmpty
    {
      return urls
    }
    if let paths = pasteboard.propertyList(
      forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String],
      !paths.isEmpty
    {
      return paths.map { URL(fileURLWithPath: $0) }
    }
    return []
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard !extractURLs(sender.draggingPasteboard).isEmpty else { return [] }
    highlighted = true
    statusText = nil
    onHoverChanged?(true)
    needsDisplay = true
    return .copy
  }

  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    return .copy
  }

  override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    return !extractURLs(sender.draggingPasteboard).isEmpty
  }

  override func draggingExited(_ sender: NSDraggingInfo?) {
    highlighted = false
    onHoverChanged?(false)
    needsDisplay = true
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    let urls = extractURLs(sender.draggingPasteboard)
    highlighted = false
    onHoverChanged?(false)
    guard !urls.isEmpty else {
      needsDisplay = true
      return false
    }
    flashStatus(urls.count == 1 ? "Sending file…" : "Sending \(urls.count) items…")
    onDrop?(urls)
    return true
  }
}

final class NotchDropController {
  weak var model: Browser?
  private var panel: NSPanel?
  private var dropView: NotchDropView?
  private var timer: Timer?
  private var hideWork: DispatchWorkItem?
  private var visible = false
  private var hovering = false
  private var lastChangeCount = -1
  private var dragHasFiles = false
  private var wasPressed = false

  func start() {
    let view = NotchDropView(frame: NSRect(x: 0, y: 0, width: 268, height: 48))
    view.onDrop = { [weak self] urls in
      DispatchQueue.main.async { self?.model?.shareFiles(urls) }
      self?.scheduleHide(after: 0.9)
    }
    view.onHoverChanged = { [weak self] inside in
      self?.hovering = inside
      if inside { self?.hideWork?.cancel() }
    }
    dropView = view

    let p = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 268, height: 48),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    p.level = .statusBar
    p.backgroundColor = .clear
    p.isOpaque = false
    p.hasShadow = true
    p.ignoresMouseEvents = false
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    p.contentView = view
    panel = p

    timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
      self?.tick()
    }
  }

  private func tick() {
    let pressed = (NSEvent.pressedMouseButtons & 1) != 0
    if !pressed {
      if wasPressed && visible {
        // Give AppKit plenty of time to deliver performDragOperation after mouse release.
        scheduleHide(after: 0.45)
      }
      wasPressed = false
      dragHasFiles = false
      return
    }
    wasPressed = true
    let pb = NSPasteboard(name: .drag)
    if pb.changeCount != lastChangeCount {
      lastChangeCount = pb.changeCount
      dragHasFiles =
        pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        || (pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String])?.isEmpty == false
    }
    guard dragHasFiles, let screen = NSScreen.main else { return }
    let mouse = NSEvent.mouseLocation
    let nearTop = mouse.y >= screen.frame.maxY - 210
    let nearCenter = abs(mouse.x - screen.frame.midX) <= 300
    if nearTop && nearCenter {
      hideWork?.cancel()
      show(on: screen)
    } else if visible && !hovering {
      scheduleHide(after: 0.18)
    }
  }

  private func scheduleHide(after delay: Double) {
    hideWork?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.hide() }
    hideWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }

  private func show(on screen: NSScreen) {
    guard let panel, !visible else { return }
    visible = true
    dropView?.resetStatus()
    let w: CGFloat = 268
    let h: CGFloat = 48
    // Drop cleanly below the MacBook notch / menu bar so the entire pill is visible and easy to hit.
    let topOffset = max(screen.safeAreaInsets.top, 28) + 8
    let x = screen.frame.midX - w / 2
    let y = screen.frame.maxY - topOffset - h
    panel.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
    panel.alphaValue = 0
    panel.orderFrontRegardless()
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0.15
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
