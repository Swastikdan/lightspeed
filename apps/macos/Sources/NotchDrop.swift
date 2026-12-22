import AppKit

// Spacious Dynamic-Island-style drop tray anchored below the MacBook notch.
final class NotchDropView: NSView {
  var onDrop: (([URL]) -> Void)?
  var destination: (() -> String?)?
  var onHoverChanged: ((Bool) -> Void)?
  private var highlighted = false
  private var statusText: String?
  private let glyph = MacAppDelegate.makeLightspeedTemplateIcon(size: 24)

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
    let outer = bounds.insetBy(dx: 2, dy: 2)
    let path = NSBezierPath(roundedRect: outer, xRadius: 24, yRadius: 24)
    NSColor(white: 0.05, alpha: 0.96).setFill()
    path.fill()

    NSColor.white.withAlphaComponent(highlighted ? 0.36 : 0.14).setStroke()
    path.lineWidth = highlighted ? 1.5 : 1.0
    path.stroke()

    // Inner dashed landing zone makes the generous drop target unmistakable.
    let inner = outer.insetBy(dx: 10, dy: 10)
    let zone = NSBezierPath(roundedRect: inner, xRadius: 16, yRadius: 16)
    if highlighted {
      NSColor.white.withAlphaComponent(0.09).setFill()
      zone.fill()
    }
    zone.setLineDash([6, 4], count: 2, phase: 0)
    zone.lineWidth = 1.2
    NSColor.white.withAlphaComponent(highlighted ? 0.55 : 0.18).setStroke()
    zone.stroke()

    let phone = destination?()
    let title =
      statusText ?? (phone.map { "Send to " + String($0.prefix(24)) } ?? "Drop to choose a device")
    let titleAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 14.5, weight: .semibold),
      .foregroundColor: NSColor.white.withAlphaComponent(
        highlighted || statusText != nil ? 1.0 : 0.94),
    ]
    let titleStr = NSAttributedString(string: title, attributes: titleAttrs)
    let titleSize = titleStr.size()

    let sub =
      statusText == nil
      ? (phone == nil ? "Drop files or folders here" : "Downloads · Hold Option to choose a device")
      : ""
    let subAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 11.5, weight: .regular),
      .foregroundColor: NSColor.white.withAlphaComponent(highlighted ? 0.78 : 0.54),
    ]
    let subStr = NSAttributedString(string: sub, attributes: subAttrs)
    let subSize = subStr.size()

    let iconSide: CGFloat = 24
    let centerX = bounds.midX

    let whiteGlyph = NSImage(size: NSSize(width: iconSide, height: iconSide))
    whiteGlyph.lockFocus()
    glyph.draw(in: NSRect(origin: .zero, size: NSSize(width: iconSide, height: iconSide)))
    NSColor.white.setFill()
    NSRect(origin: .zero, size: NSSize(width: iconSide, height: iconSide)).fill(using: .sourceAtop)
    whiteGlyph.unlockFocus()

    if sub.isEmpty {
      let gap: CGFloat = 10
      let totalW = iconSide + gap + titleSize.width
      let startX = centerX - totalW / 2
      whiteGlyph.draw(
        in: NSRect(x: startX, y: bounds.midY - iconSide / 2, width: iconSide, height: iconSide))
      titleStr.draw(at: NSPoint(x: startX + iconSide + gap, y: bounds.midY - titleSize.height / 2))
    } else {
      whiteGlyph.draw(
        in: NSRect(
          x: centerX - iconSide / 2, y: bounds.midY + 12, width: iconSide, height: iconSide))
      titleStr.draw(at: NSPoint(x: centerX - titleSize.width / 2, y: bounds.midY - 12))
      subStr.draw(at: NSPoint(x: centerX - subSize.width / 2, y: bounds.midY - 30))
    }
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
    needsDisplay = true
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
    flashStatus(destination?() == nil ? "Choose a device…" : "Sending to Downloads…")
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

  private let panelWidth: CGFloat = 380
  private let panelHeight: CGFloat = 104

  func start() {
    let view = NotchDropView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight))
    view.destination = { [weak self] in
      guard let model = self?.model, model.canDropDirectly, !NSEvent.modifierFlags.contains(.option)
      else { return nil }
      return model.title
    }
    view.onDrop = { [weak self] urls in
      let choose = NSEvent.modifierFlags.contains(.option)
      let count = self?.model?.queued.count ?? 0
      self?.model?.shareFiles(urls, dropped: !choose)
      if let model = self?.model, model.queued.count > count {
        self?.dropView?.flashStatus("Added to queue")
      }
      self?.scheduleHide(after: 0.9)
    }
    view.onHoverChanged = { [weak self] inside in
      self?.hovering = inside
      if inside { self?.hideWork?.cancel() }
    }
    dropView = view

    let p = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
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

    let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
      self?.tick()
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  private func tick() {
    let pressed = (NSEvent.pressedMouseButtons & 1) != 0
    if !pressed {
      if wasPressed && visible {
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
        || (pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType"))
          as? [String])?.isEmpty == false
    }
    let mouse = NSEvent.mouseLocation
    guard dragHasFiles,
      let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
    else { return }
    let nearTop = mouse.y >= screen.frame.maxY - 240
    let nearCenter = abs(mouse.x - screen.frame.midX) <= 340
    if nearTop && nearCenter {
      hideWork?.cancel()
      show(on: screen)
    } else if visible && !hovering {
      scheduleHide(after: 0.22)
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
    // Drop cleanly below the MacBook notch / menu bar with a generous landing area.
    let topOffset = max(screen.safeAreaInsets.top, 28) + 8
    let x = screen.frame.midX - panelWidth / 2
    let y = screen.frame.maxY - topOffset - panelHeight
    panel.setFrame(NSRect(x: x, y: y, width: panelWidth, height: panelHeight), display: true)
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
