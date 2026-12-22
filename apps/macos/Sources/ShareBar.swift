import AppKit
import Combine
import SwiftUI

struct TargetDevice: Identifiable, Equatable, Codable {
  let id: String
  var name: String
  var address: String?
  var pin: String?
  var mode: String
  var nickname: String?
  var autoReconnect: Bool?

  var shortID: String { pin.map { String($0.suffix(6)).uppercased() } ?? "USB" }
  var displayName: String {
    if let nickname, !nickname.isEmpty { return nickname }
    return pin == nil ? name : "\(name) · \(shortID)"
  }

  mutating func setNickname(_ value: String) {
    let clean = value.components(separatedBy: .controlCharacters).joined()
      .trimmingCharacters(in: .whitespacesAndNewlines)
    nickname = clean.isEmpty ? nil : String(clean.prefix(40))
  }
}

final class StatusDropTarget: NSView {
  var onDrop: (([URL]) -> Void)?
  var onClick: (() -> Void)?
  private var highlighted = false

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    registerForDraggedTypes([.fileURL, NSPasteboard.PasteboardType("NSFilenamesPboardType")])
  }
  required init?(coder: NSCoder) { fatalError() }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    if highlighted {
      NSColor.controlAccentColor.withAlphaComponent(0.30).setFill()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 2), xRadius: 5, yRadius: 5).fill()
    }
  }

  override func mouseDown(with event: NSEvent) {
    onClick?()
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
    needsDisplay = true
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    highlighted = false
    needsDisplay = true
    let urls = extractURLs(sender.draggingPasteboard)
    guard !urls.isEmpty else { return false }
    onDrop?(urls)
    return true
  }
}

final class MacAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  weak var model: Browser?
  var openMainWindow: (() -> Void)?
  private var statusItem: NSStatusItem?
  private var notch: NotchDropController?
  private var backgroundActivity: NSObjectProtocol?
  private var menu = NSMenu()
  private var pendingURLs = [URL]()
  private var cancellables = Set<AnyCancellable>()

  func attach(_ browser: Browser) {
    let isNewModel = self.model !== browser
    self.model = browser
    browser.nearby.start()
    browser.onOpenWindow = { [weak self] in self?.openApp() }
    notch?.model = browser
    if isNewModel {
      cancellables.removeAll()
      // Live transfer percentage right beside the Lightspeed icon in the menu bar.
      browser.$copying
        .combineLatest(browser.display.$progress, browser.$paused)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] copying, progress, paused in
          self?.updateStatusBadge(copying: copying, progress: progress, paused: paused)
        }
        .store(in: &cancellables)
    }
    if !pendingURLs.isEmpty {
      let queued = pendingURLs
      pendingURLs.removeAll()
      DispatchQueue.main.async { browser.shareFiles(queued) }
    }
  }

  private func updateStatusBadge(copying: Bool, progress: CopyProgress, paused: Bool) {
    guard let item = statusItem, let button = item.button else { return }
    if copying {
      let pct = Int((min(1, max(0, progress.fraction)) * 100).rounded())
      item.length = NSStatusItem.variableLength
      let label = paused ? " Ⅱ" : (progress.verifying ? " ✓" : " \(pct)%")
      let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
        .foregroundColor: NSColor.labelColor,
      ]
      button.attributedTitle = NSAttributedString(string: label, attributes: attrs)
      button.imagePosition = .imageLeft
    } else {
      item.length = NSStatusItem.squareLength
      button.title = ""
      button.attributedTitle = NSAttributedString(string: "")
      button.imagePosition = .imageOnly
    }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.servicesProvider = self
    NSUpdateDynamicServices()
    backgroundActivity = ProcessInfo.processInfo.beginActivity(
      options: .userInitiatedAllowingIdleSystemSleep,
      reason: "Keep notch drop target and background sharing responsive")
    setupStatusItem()
    let controller = NotchDropController()
    controller.model = model
    controller.start()
    notch = controller
  }

  func applicationWillTerminate(_ notification: Notification) {
    if let activity = backgroundActivity {
      ProcessInfo.processInfo.endActivity(activity)
      backgroundActivity = nil
    }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if !flag {
      openApp()
    }
    return true
  }

  func application(_ application: NSApplication, open urls: [URL]) {
    let valid = urls.filter { $0.isFileURL }
    guard !valid.isEmpty else { return }
    if let model {
      DispatchQueue.main.async { model.shareFiles(valid) }
    } else {
      pendingURLs.append(contentsOf: valid)
    }
  }

  @objc func sendWithLightspeed(
    _ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
  ) {
    guard
      let urls = pboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
      !urls.isEmpty
    else {
      error.pointee = "No files selected."
      return
    }
    if let model {
      DispatchQueue.main.async { model.shareFiles(urls) }
    } else {
      pendingURLs.append(contentsOf: urls)
    }
  }

  static func makeLightspeedTemplateIcon(size: CGFloat = 17) -> NSImage {
    let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
      guard let c = NSGraphicsContext.current?.cgContext else { return false }
      let k = size / 48.0
      let r = 12.0 * k
      let cy = size / 2.0
      let path = CGMutablePath()
      path.move(to: CGPoint(x: 12.0 * k, y: cy + r))
      path.addArc(
        center: CGPoint(x: 12.0 * k, y: cy), radius: r,
        startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: false)
      path.closeSubpath()
      path.move(to: CGPoint(x: 24.0 * k, y: cy + r))
      path.addArc(
        center: CGPoint(x: 24.0 * k, y: cy), radius: r,
        startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: false)
      path.closeSubpath()
      path.addEllipse(in: CGRect(x: 24.0 * k, y: cy - r, width: 2 * r, height: 2 * r))
      c.addPath(path)
      c.setFillColor(NSColor.labelColor.cgColor)
      c.fillPath()
      return true
    }
    img.isTemplate = true
    return img
  }

  private func setupStatusItem() {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    guard let button = item.button else { return }
    button.image = Self.makeLightspeedTemplateIcon(size: 17)
    button.imagePosition = .imageOnly
    button.toolTip = "Drop to send to the connected phone. Option-drop to choose a device."

    let drop = StatusDropTarget(frame: button.bounds)
    drop.autoresizingMask = [.width, .height]
    drop.onDrop = { [weak self] urls in
      let choose = NSEvent.modifierFlags.contains(.option)
      self?.model?.shareFiles(urls, dropped: !choose)
    }
    drop.onClick = { [weak self] in
      self?.showMenu()
    }
    button.addSubview(drop)

    menu.delegate = self
    statusItem = item
  }

  private func showMenu() {
    menu.removeAllItems()
    if let model {
      let statusLine =
        model.online
        ? "\(model.title)  ·  \(model.connection)"
        : "No phone connected"
      let header = NSMenuItem(title: statusLine, action: nil, keyEquivalent: "")
      header.isEnabled = false
      menu.addItem(header)
      menu.addItem(.separator())

      if model.copying {
        let p = model.display.progress
        let pct = Int((p.fraction * 100).rounded())
        let detail = model.paused ? "Paused · \(p.name)" : "\(p.name) · \(pct)%"
        let copyItem = NSMenuItem(title: detail, action: #selector(openApp), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)
        menu.addItem(.separator())
      }

      let sendItem = NSMenuItem(
        title: "Send Files to Phone…", action: #selector(pickFiles), keyEquivalent: "")
      sendItem.target = self
      menu.addItem(sendItem)
    }

    let openItem = NSMenuItem(
      title: "Open Lightspeed", action: #selector(openApp), keyEquivalent: "")
    openItem.target = self
    menu.addItem(openItem)

    let updateItem = NSMenuItem(
      title: "Check for Updates…", action: #selector(checkUpdates), keyEquivalent: "")
    updateItem.target = self
    menu.addItem(updateItem)

    menu.addItem(.separator())
    let quitItem = NSMenuItem(
      title: "Quit Lightspeed", action: #selector(quitApp), keyEquivalent: "q")
    quitItem.target = self
    menu.addItem(quitItem)

    if let item = statusItem, let button = item.button {
      item.menu = menu
      button.performClick(nil)
    }
  }

  func menuDidClose(_ menu: NSMenu) {
    statusItem?.menu = nil
  }

  @objc private func pickFiles() {
    NSApp.activate(ignoringOtherApps: true)
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = true
    panel.prompt = "Send"
    if panel.runModal() == .OK, !panel.urls.isEmpty {
      model?.shareFiles(panel.urls)
    }
  }

  @objc func openApp() {
    NSApp.activate(ignoringOtherApps: true)
    if let window = NSApp.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) }) {
      if window.isMiniaturized { window.deminiaturize(nil) }
      if window.isVisible {
        window.makeKeyAndOrderFront(nil)
        return
      }
    }
    if let openMainWindow {
      openMainWindow()
      DispatchQueue.main.async {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) }) {
          if window.isMiniaturized { window.deminiaturize(nil) }
          window.makeKeyAndOrderFront(nil)
        }
      }
      return
    }
    for window in NSApp.windows where window.canBecomeMain && !(window is NSPanel) {
      if window.isMiniaturized { window.deminiaturize(nil) }
      window.makeKeyAndOrderFront(nil)
    }
  }

  @objc private func checkUpdates() {
    openApp()
    model?.checkUpdates()
  }

  @objc private func quitApp() {
    NSApp.terminate(nil)
  }
}

struct DevicePickerSheet: View {
  @ObservedObject var model: Browser
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 12) {
        Image(nsImage: NSApp.applicationIconImage)
          .resizable().interpolation(.high).frame(width: 30, height: 30)
        VStack(alignment: .leading, spacing: 2) {
          Text("Send to device").font(.title3.bold())
          Text(
            "\(model.pendingShareURLs.count) \(model.pendingShareURLs.count == 1 ? "item" : "items") selected"
          )
          .font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
      }
      PanelScroll(limit: 340) {
        NearbyList(nearby: model.nearby) { id in
          model.nearby.command("send", id: id, paths: model.pendingShareURLs)
          model.pendingShareURLs.removeAll()
          model.showDevicePicker = false
        }
        if !model.availableTargets.isEmpty {
          Divider(); Text("Android storage · Save to Downloads").font(.subheadline.bold())
        }
        VStack(spacing: 8) {
          ForEach(model.availableTargets) { device in
            let isCurrent =
              model.online
              && (device.id
                == (model.currentPin ?? "usb"))
            HStack(spacing: 6) {
              Button {
                model.confirmShare(to: device)
              } label: {
                HStack(spacing: 12) {
                  Image(systemName: "iphone")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 30, height: 30)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                  VStack(alignment: .leading, spacing: 2) {
                    Text(device.displayName).fixedSize(horizontal: false, vertical: true).font(
                      .system(size: 13.5, weight: .semibold))
                    Text(
                      [
                        device.nickname == nil ? nil : "\(device.name) · \(device.shortID)",
                        device.mode,
                        isCurrent ? (model.copying ? "Add to queue" : "Connected") : nil,
                      ].compactMap { $0 }.joined(separator: " · ")
                    )
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                  }
                  Spacer()
                  Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 11))
              }
              .buttonStyle(.plain)
              .disabled(isCurrent ? !model.canAcceptCopy : model.busy || model.connecting)
              .focusEffectDisabled()
              .pointerStyle(.link)
              if !isCurrent {
                Button {
                  model.forgetDevice(device)
                } label: {
                  Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Color.primary.opacity(0.05), in: Circle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help("Remove saved device")
              }
            }
          }
        }
      }
      HStack {
        Spacer()
        Button("Cancel") {
          model.pendingShareURLs.removeAll()
          model.showDevicePicker = false
        }.keyboardShortcut(.cancelAction)
      }
    }
    .padding(22)
    .frame(width: 450).buttonStyle(.bordered).tint(.primary)
  }
}
