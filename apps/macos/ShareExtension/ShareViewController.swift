import AppKit
import UniformTypeIdentifiers

// Minimal macOS Share Menu extension that forwards shared file URLs straight to Lightspeed.app.
@objc(ShareViewController)
final class ShareViewController: NSViewController {
  override func loadView() {
    self.view = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    guard let ctx = extensionContext else { return }
    let group = DispatchGroup()
    var urls = [URL]()
    let lock = NSLock()

    for case let item as NSExtensionItem in ctx.inputItems {
      for provider in item.attachments ?? [] {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
          group.enter()
          provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { obj, _ in
            defer { group.leave() }
            if let url = obj as? URL {
              lock.withLock { urls.append(url) }
            } else if let data = obj as? Data,
              let url = URL(dataRepresentation: data, relativeTo: nil)
            {
              lock.withLock { urls.append(url) }
            }
          }
        }
      }
    }

    group.notify(queue: .main) {
      let hostURL = Bundle.main.bundleURL
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
      let files = urls.filter { $0.isFileURL && ($0.host ?? "").isEmpty }
      if !files.isEmpty {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open(files, withApplicationAt: hostURL, configuration: config) { _, _ in
          ctx.completeRequest(returningItems: nil, completionHandler: nil)
        }
      } else {
        ctx.completeRequest(returningItems: nil, completionHandler: nil)
      }
    }
  }
}
