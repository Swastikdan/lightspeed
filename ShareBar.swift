import AppKit
import SwiftUI

struct TargetDevice: Identifiable, Equatable, Codable {
  let id: String
  var name: String
  var address: String?
  var pin: String?
  var mode: String
}

final class StatusDropTarget: NSView {
  var onDrop: (([URL]) -> Void)?
  var onClick: (() -> Void)?
  private var highlighted = false

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    registerForDraggedTypes([.fileURL])
  }
  required init?(coder: NSCoder) { fatalError() }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    if highlighted {
      NSColor.controlAccentColor.withAlphaComponent(0.28).setFill()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 2), xRadius: 5, yRadius: 5).fill()
    }
  }

  override func mouseDown(with event: NSEvent) {
    onClick?()
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard hasFileURLs(sender.draggingPasteboard) else { return [] }
    highlighted = true
    needsDisplay = true
    return .copy
  }

  override func draggingExited(_ sender: NSDraggingInfo?) {
    highlighted = false
    needsDisplay = true
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    highlighted = false
    needsDisplay = true
    guard
      let urls = sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
      !urls.isEmpty
    else { return false }
    onDrop?(urls)
    return true
  }

  private func hasFileURLs(_ pasteboard: NSPasteboard) -> Bool {
    pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
  }
}

final class MacAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  weak var model: Browser?
  private var statusItem: NSStatusItem?
  private var menu = NSMenu()
  private var pendingURLs = [URL]()

  func attach(_ browser: Browser) {
    self.model = browser
    if !pendingURLs.isEmpty {
      let queued = pendingURLs
      pendingURLs.removeAll()
      DispatchQueue.main.async { browser.shareFiles(queued) }
    }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.servicesProvider = self
    NSUpdateDynamicServices()
    setupStatusItem()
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

  @objc func sendWithTwinport(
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

  private func setupStatusItem() {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    guard let button = item.button else { return }
    let icon = makeTemplateIcon()
    button.image = icon
    button.imagePosition = .imageOnly
    button.toolTip = "Drop files here to send with Twinport"

    let drop = StatusDropTarget(frame: button.bounds)
    drop.autoresizingMask = [.width, .height]
    drop.onDrop = { [weak self] urls in
      DispatchQueue.main.async { self?.model?.shareFiles(urls) }
    }
    drop.onClick = { [weak self] in
      self?.showMenu()
    }
    button.addSubview(drop)

    menu.delegate = self
    statusItem = item
  }

  private func makeTemplateIcon() -> NSImage {
    let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
      let path = NSBezierPath()
      path.lineWidth = 1.9
      path.lineCapStyle = .round
      path.lineJoinStyle = .round
      // Top arrow (left -> right)
      path.move(to: NSPoint(x: 2.5, y: 11.8))
      path.line(to: NSPoint(x: 15.0, y: 11.8))
      path.move(to: NSPoint(x: 11.8, y: 14.8))
      path.line(to: NSPoint(x: 15.2, y: 11.8))
      path.line(to: NSPoint(x: 11.8, y: 8.8))
      // Bottom arrow (right -> left)
      path.move(to: NSPoint(x: 15.5, y: 6.2))
      path.line(to: NSPoint(x: 3.0, y: 6.2))
      path.move(to: NSPoint(x: 6.2, y: 9.2))
      path.line(to: NSPoint(x: 2.8, y: 6.2))
      path.line(to: NSPoint(x: 6.2, y: 3.2))
      NSColor.labelColor.setStroke()
      path.stroke()
      return true
    }
    img.isTemplate = true
    return img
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
        let detail =
          model.paused ? "Paused · \(p.name)" : "\(p.name) · \(pct)%"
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

    let openItem = NSMenuItem(title: "Open Twinport", action: #selector(openApp), keyEquivalent: "")
    openItem.target = self
    menu.addItem(openItem)

    let updateItem = NSMenuItem(
      title: "Check for Updates…", action: #selector(checkUpdates), keyEquivalent: "")
    updateItem.target = self
    menu.addItem(updateItem)

    menu.addItem(.separator())
    let quitItem = NSMenuItem(title: "Quit Twinport", action: #selector(quitApp), keyEquivalent: "q")
    quitItem.target = self
    menu.addItem(quitItem)

    if let button = statusItem?.button {
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }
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

  @objc private func openApp() {
    NSApp.activate(ignoringOtherApps: true)
    for window in NSApp.windows where window.canBecomeMain {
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
      HStack {
        Image(systemName: "paperplane.circle.fill")
          .font(.system(size: 26))
          .foregroundStyle(Color(red: 0.043, green: 0.357, blue: 0.941))
        VStack(alignment: .leading, spacing: 2) {
          Text("Send to device").font(.title3.bold())
          Text(
            "\(model.pendingShareURLs.count) \(model.pendingShareURLs.count == 1 ? "item" : "items") ready to copy to Downloads"
          )
          .font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
      }
      VStack(spacing: 8) {
        ForEach(model.availableTargets) { device in
          Button {
            model.confirmShare(to: device)
          } label: {
            HStack(spacing: 12) {
              Image(systemName: "iphone")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Color(red: 0.043, green: 0.357, blue: 0.941))
                .frame(width: 30, height: 30)
                .background(
                  Color(red: 0.043, green: 0.357, blue: 0.941).opacity(0.11),
                  in: RoundedRectangle(cornerRadius: 8))
              VStack(alignment: .leading, spacing: 2) {
                Text(device.name).font(.system(size: 13.5, weight: .semibold))
                Text(device.mode).font(.system(size: 11)).foregroundStyle(.secondary)
              }
              Spacer()
              Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 11))
          }
          .buttonStyle(.plain)
          .pointerStyle(.link)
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
    .frame(width: 360)
  }
}
