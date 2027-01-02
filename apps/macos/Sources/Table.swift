import SwiftUI
import UniformTypeIdentifiers

final class Promise: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
  let item: Entry
  let write: (URL, @escaping (Error?) -> Void) -> Void
  init(_ entry: Entry, _ model: Browser) {
    item = entry
    write = model.promise([entry], exactURL: true)
    super.init()
    delegate = self
    fileType =
      (entry.directory
      ? UTType.folder : UTType(filenameExtension: (entry.name as NSString).pathExtension) ?? .data)
      .identifier
  }
  func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String)
    -> String
  { item.name }
  func filePromiseProvider(
    _ provider: NSFilePromiseProvider, writePromiseTo url: URL,
    completionHandler handler: @escaping (Error?) -> Void
  ) {
    DispatchQueue.main.async { self.write(url, handler) }
  }
}
final class FileTable: NSTableView {
  private var tracking: NSTrackingArea?
  private var hoverRow = -1
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(
      rect: .zero,
      options: [
        .inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate,
      ], owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }
  private func hover(_ row: Int) {
    guard hoverRow != row else { return }
    for index in [hoverRow, row] where index >= 0 && index < numberOfRows {
      guard let v = rowView(atRow: index, makeIfNecessary: false) else { continue }
      let color = NSColor.controlAccentColor.withAlphaComponent(index == row ? 0.09 : 0)
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.12
        v.animator().backgroundColor = color
      }
    }
    hoverRow = row
  }
  override func mouseMoved(with event: NSEvent) {
    super.mouseMoved(with: event)
    let index = row(at: convert(event.locationInWindow, from: nil))
    hover(index)
    (index < 0 ? NSCursor.arrow : NSCursor.pointingHand).set()
  }
  override func cursorUpdate(with event: NSEvent) {
    let index = row(at: convert(event.locationInWindow, from: nil))
    (index < 0 ? NSCursor.arrow : NSCursor.pointingHand).set()
  }
  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    hover(-1)
    NSCursor.arrow.set()
  }
  override func reloadData() {
    hover(-1)
    super.reloadData()
  }
  enum PhoneAction { case delete, rename, edit, preview }
  static func shortcut(_ key: UInt16, _ flags: NSEvent.ModifierFlags) -> PhoneAction? {
    let modifiers = flags.intersection([.command, .shift, .option, .control])
    if key == 49 && modifiers.isEmpty { return .preview }
    if (key == 51 || key == 117) && (modifiers.isEmpty || modifiers == .command) { return .delete }
    if (key == 36 || key == 76) && modifiers.isEmpty { return .rename }
    if key == 14 && modifiers == .command { return .edit }
    return nil
  }
  private func handleShortcut(_ event: NSEvent) -> Bool {
    guard window?.firstResponder === self, let d = delegate as? Files.Delegate,
      (!d.owner.remote || d.owner.model.online), !selectedRowIndexes.isEmpty,
      let action = Self.shortcut(event.keyCode, event.modifierFlags)
    else { return false }
    if !d.owner.remote && action != .delete && action != .preview { return false }
    if d.owner.model.busy && (d.owner.remote || action == .delete) { return true }
    if event.isARepeat { return true }
    d.session = d.owner.model.session
    d.selected = selectedRowIndexes.map { d.owner.rows[$0] }
    switch action {
    case .preview:
      if let item = d.selected.first, !item.directory { d.owner.model.preview(item) }
    case .delete: d.deleteFiles()
    case .rename: if d.selected.count == 1 { d.renameFile() } else { NSSound.beep() }
    case .edit:
      if d.selected.count == 1 && !d.selected[0].directory && d.owner.model.editing == nil {
        d.editFile()
      } else {
        NSSound.beep()
      }
    }
    return true
  }
  override func keyDown(with event: NSEvent) {
    if !handleShortcut(event) { super.keyDown(with: event) }
  }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.contains(.command), handleShortcut(event) { return true }
    return super.performKeyEquivalent(with: event)
  }
  override func menu(for event: NSEvent) -> NSMenu? {
    guard let d = delegate as? Files.Delegate else {
      return nil
    }
    let index = row(at: convert(event.locationInWindow, from: nil))
    guard index >= 0 else { return nil }
    if !selectedRowIndexes.contains(index) {
      selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
    }
    d.session = d.owner.model.session
    d.selected = selectedRowIndexes.map { d.owner.rows[$0] }
    let menu = NSMenu()
    if d.owner.model.canAcceptCopy {
      let verb = d.owner.model.copying ? "Queue copy to " : "Copy to "
      menu.addItem(
        withTitle: verb + (d.owner.remote ? "Mac" : "phone"),
        action: #selector(Files.Delegate.copySelection), keyEquivalent: ""
      ).target = d
    }
    if d.owner.model.busy && d.owner.remote { return menu.items.isEmpty ? nil : menu }
    if d.selected.count == 1 && !d.selected[0].directory {
      menu.addItem(
        withTitle: "Preview", action: #selector(Files.Delegate.streamFile),
        keyEquivalent: " "
      ).target = d
    }
    if d.owner.model.busy { return menu.items.isEmpty ? nil : menu }
    if !d.owner.remote {
      menu.addItem(
        withTitle: "Move to Trash", action: #selector(Files.Delegate.deleteFiles),
        keyEquivalent: ""
      ).target = d
      return menu
    }
    if d.selected.count == 1 {
      if !d.selected[0].directory, d.owner.model.editing == nil {
        menu.addItem(
          withTitle: "Edit on Mac…", action: #selector(Files.Delegate.editFile), keyEquivalent: "e"
        ).target = d
      }
      menu.addItem(
        withTitle: "Rename…", action: #selector(Files.Delegate.renameFile), keyEquivalent: ""
      ).target = d
      menu.addItem(.separator())
    }
    menu.addItem(
      withTitle: "Delete from Phone…", action: #selector(Files.Delegate.deleteFiles),
      keyEquivalent: ""
    ).target = d
    return menu
  }
  var activatePane: (() -> Void)?
  override func mouseDown(with event: NSEvent) {
    activatePane?()
    super.mouseDown(with: event)
  }
  override func becomeFirstResponder() -> Bool {
    let focused = super.becomeFirstResponder()
    if focused { activatePane?() }
    return focused
  }
}
struct Files: NSViewRepresentable {
  let model: Browser
  let remote: Bool
  let rows: [Entry]
  var location: [String] {
    remote ? [String(model.volume)] + model.path.map(\.name) : model.folder.pathComponents
  }
  func makeCoordinator() -> Delegate { Delegate(self) }
  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    let table = FileTable()
    table.activatePane = { [weak model, remote] in
      if model?.activeRemote != remote { model?.activeRemote = remote }
    }
    let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
    col.resizingMask = .autoresizingMask
    table.addTableColumn(col)
    table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    table.headerView = nil
    table.rowHeight = 36
    table.style = .inset
    table.backgroundColor = .clear
    scroll.drawsBackground = false
    table.allowsMultipleSelection = true
    table.delegate = context.coordinator
    table.dataSource = context.coordinator
    table.target = context.coordinator
    table.doubleAction = #selector(Delegate.activate(_:))
    table.registerForDraggedTypes(
      remote
        ? [.fileURL]
        : NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    table.setDraggingSourceOperationMask(.copy, forLocal: true)
    table.setDraggingSourceOperationMask(.copy, forLocal: false)
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    table.autoresizingMask = [.width]
    table.sizeLastColumnToFit()
    return scroll
  }
  func updateNSView(_ view: NSScrollView, context: Context) {
    let d = context.coordinator
    let previous = d.location
    let next = location
    if d.owner.rows != rows || previous != next {
      d.location = next
      d.owner = self
      let table = view.documentView as! NSTableView
      table.deselectAll(nil)
      table.reloadData()
      if previous != next && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        let transition = CATransition()
        transition.type = .fade
        transition.duration = 0.18
        table.wantsLayer = true
        table.layer?.add(transition, forKey: "folder")
      }
      if previous.count > next.count, previous.starts(with: next),
        let index = rows.firstIndex(where: { $0.directory && $0.name == previous[next.count] })
      {
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
      } else if !rows.isEmpty {
        table.scrollRowToVisible(0)
      }
    }
  }
  final class Delegate: NSObject, NSTableViewDelegate, NSTableViewDataSource {
    var session: UUID?
    var selected = [Entry]()
    @objc func copySelection() {
      let model = owner.model
      guard model.canAcceptCopy, model.session == session else { return }
      if owner.remote {
        model.promise(selected)(model.folder) { _ in }
      } else {
        model.push(selected.compactMap(\.url))
      }
    }
    @objc func streamFile() {
      if !owner.remote || session == owner.model.session, let item = selected.first {
        owner.model.preview(item)
      }
    }
    @objc func editFile() {
      if session == owner.model.session, let item = selected.first { owner.model.edit(item) }
    }
    @objc func renameFile() {
      guard let item = selected.first else { return }
      let alert = NSAlert()
      alert.messageText = "Rename on phone"
      let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
      field.stringValue = item.name
      alert.accessoryView = field
      alert.window.initialFirstResponder = field
      alert.addButton(withTitle: "Rename")
      alert.addButton(withTitle: "Cancel")
      guard alert.runModal() == .alertFirstButtonReturn else { return }
      let name = field.stringValue
      guard name != item.name else { return }
      owner.model.changePhone(session: session) { phone, parent in
        try phone.rename(item, to: name, parent: parent)
      }
    }
    @objc func deleteFiles() {
      guard !owner.model.busy, !selected.isEmpty else { return }
      let items = selected
      if !owner.remote {
        do {
          for item in items {
            guard let url = item.url else { continue }
            try fm.trashItem(at: url, resultingItemURL: nil)
          }
        } catch { owner.model.error = error.localizedDescription }
        owner.model.browse(owner.model.folder)
        return
      }
      let alert = NSAlert()
      let name = items[0].name
      let short = name.count > 36 ? String(name.prefix(22)) + "…" + String(name.suffix(11)) : name
      alert.messageText = items.count == 1 ? "Delete “\(short)”?" : "Delete \(items.count) items?"
      alert.informativeText =
        items.contains(where: { $0.directory })
        ? "Folders and everything in them will be permanently deleted from the phone."
        : items.count == 1
          ? "This file will be permanently deleted from the phone."
          : "These files will be permanently deleted from the phone."
      alert.addButton(withTitle: "Cancel")
      alert.addButton(withTitle: "Delete").hasDestructiveAction = true
      guard alert.runModal() == .alertSecondButtonReturn else { return }
      owner.model.changePhone(session: session) { p, parent in try p.remove(items, parent: parent) }
    }
    var owner: Files
    var location: [String]
    init(_ owner: Files) {
      self.owner = owner
      location = owner.location
    }
    func numberOfRows(in tableView: NSTableView) -> Int { owner.rows.count }
    @objc func activate(_ table: NSTableView) {
      guard table.clickedRow >= 0 else { return }
      let file = owner.rows[table.clickedRow]
      let m = owner.model
      if owner.remote {
        if file.directory {
          m.open(m.path + [file])
        } else if !m.busy {
          m.preview(file)
        }
      } else if file.directory {
        m.browse(file.url!)
      } else {
        m.preview(file)
      }
    }
    private static let sizes: ByteCountFormatter = {
      let formatter = ByteCountFormatter()
      formatter.countStyle = .file
      return formatter
    }()
    // Looking a font up by name for every cell makes scrolling slower.
    private static let nameFont = NSFont.app(13)
    private static let sizeFont = NSFont.app(11)
    private static var icons = [String: NSImage]()
    private static func icon(_ entry: Entry) -> NSImage {
      let key = entry.directory ? "/" : (entry.name as NSString).pathExtension.lowercased()
      if let image = icons[key] { return image }
      let type = entry.directory ? .folder : UTType(filenameExtension: key) ?? .data
      let image = NSWorkspace.shared.icon(for: type)
      // Names come from the phone, so do not let odd extensions grow this forever.
      if icons.count >= 512 { icons.removeAll() }
      icons[key] = image
      return image
    }
    func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      let e = owner.rows[row]
      let reuse = NSUserInterfaceItemIdentifier("entry")
      let recycled = table.makeView(withIdentifier: reuse, owner: nil) as? NSStackView
      let image = Self.icon(e)
      let formatted =
        e.directory ? "" : Self.sizes.string(fromByteCount: Int64(clamping: e.size))
      if let recycled, let icon = recycled.arrangedSubviews.first as? NSImageView,
        let label = recycled.arrangedSubviews[1] as? NSTextField,
        let size = recycled.arrangedSubviews.last as? NSTextField
      {
        icon.image = image
        label.stringValue = e.name
        size.stringValue = formatted
        return recycled
      }
      let icon = NSImageView(image: image)
      icon.imageScaling = .scaleProportionallyUpOrDown
      let label = NSTextField(labelWithString: e.name)
      label.font = Self.nameFont
      label.lineBreakMode = .byTruncatingMiddle
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      let size = NSTextField(labelWithString: formatted)
      size.font = Self.sizeFont
      size.textColor = .secondaryLabelColor
      let spacer = NSView()
      spacer.setContentHuggingPriority(.init(1), for: .horizontal)
      let stack = NSStackView(views: [icon, label, spacer, size])
      stack.identifier = reuse
      stack.spacing = 10
      stack.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 8)
      icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
      icon.heightAnchor.constraint(equalToConstant: 24).isActive = true
      label.setContentHuggingPriority(.defaultLow, for: .horizontal)
      return stack
    }
    func tableView(_ table: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
      let e = owner.rows[row]
      if owner.remote {
        guard (try? validate(e.name)) != nil else { return nil }
        return Promise(e, owner.model)
      }
      return e.url! as NSURL
    }
    func tableView(
      _ table: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
      proposedDropOperation op: NSTableView.DropOperation
    ) -> NSDragOperation {
      guard owner.model.canAcceptCopy, (info.draggingSource as? NSTableView) !== table
      else { return [] }
      if !owner.remote && !(info.draggingSource is NSTableView) { return [] }
      table.setDropRow(-1, dropOperation: .on)
      return .copy
    }
    func tableView(
      _ table: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
      dropOperation op: NSTableView.DropOperation
    ) -> Bool {
      let m = owner.model
      guard m.canAcceptCopy else { return false }
      if owner.remote {
        guard
          let urls = info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
          !urls.isEmpty
        else { return false }
        m.push(urls)
      } else {
        guard let source = info.draggingSource as? NSTableView,
          let d = source.delegate as? Delegate, d.owner.remote
        else { return false }
        m.promise(source.selectedRowIndexes.map { d.owner.rows[$0] })(m.folder) { _ in }
      }
      return true
    }
  }
}

import AVKit
import Quartz

final class FilePreview: NSPanel {
  var onClose: (() -> Void)?
  private var temporaryFolder: URL?
  private var observation: NSKeyValueObservation?
  override var canBecomeKey: Bool { true }
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown
      && (event.keyCode == 53 || FileTable.shortcut(event.keyCode, event.modifierFlags) == .preview)
    {
      if !event.isARepeat { close() }
      return
    }
    super.sendEvent(event)
  }
  override func close() {
    let hadContent = contentView != nil
    observation = nil
    (contentView as? AVPlayerView)?.player?.pause()
    (contentView as? QLPreviewView)?.close()
    contentView = nil
    super.close()
    if let temporaryFolder { try? fm.removeItem(at: temporaryFolder) }
    temporaryFolder = nil
    if hadContent { onClose?() }
  }
  func show(_ url: URL, name: String, media: Bool, temporary: URL? = nil) {
    if isVisible { close() }
    temporaryFolder = temporary
    title = name
    let bounds = NSRect(x: 0, y: 0, width: 840, height: 540)
    if media {
      let view = AVPlayerView(frame: bounds)
      let item = AVPlayerItem(url: url)
      // The loopback URL looks fast to AVPlayer, but its bytes still come from the phone.
      if !url.isFileURL { item.preferredForwardBufferDuration = 3 }
      view.player = AVPlayer(playerItem: item)
      contentView = view
      observation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
        guard item.status == .failed else { return }
        DispatchQueue.main.async {
          guard let self, (self.contentView as? AVPlayerView)?.player?.currentItem === item else {
            return
          }
          let label = NSTextField(
            wrappingLabelWithString: item.error?.localizedDescription ?? "Can’t play this file.")
          label.alignment = .center
          self.contentView = label
        }
      }
      view.player?.play()
    } else {
      let view = QLPreviewView(frame: bounds, style: .normal)
      view?.previewItem = url as NSURL
      contentView = view
    }
    setContentSize(bounds.size)
    center()
    makeKeyAndOrderFront(nil)
  }
}
