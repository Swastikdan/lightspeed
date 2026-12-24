import Foundation

let fm = FileManager.default
struct Failure: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}
struct Entry: Hashable {
  var name: String
  var directory: Bool
  var size: UInt64 = 0
  var id: UInt32 = 0
  var url: URL? = nil
}
func validate(_ name: String) throws {
  guard !["", ".", ".."].contains(name), !name.contains("/"), !name.contains("\0") else {
    throw Failure("Unsafe filename from device.")
  }
}
func local(_ url: URL) throws -> Entry { try readLocal(url, fresh: true) }
private func readLocal(_ url: URL, fresh: Bool) throws -> Entry {
  var url = url
  if fresh { url.removeAllCachedResourceValues() }
  let v = try url.resourceValues(forKeys: [
    .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .isRegularFileKey,
  ])
  guard v.isSymbolicLink != true, v.isRegularFile == true || v.isDirectory == true else {
    throw Failure("Cannot copy link or special file “\(url.lastPathComponent)”.")
  }
  return Entry(
    name: url.lastPathComponent, directory: v.isDirectory == true, size: UInt64(v.fileSize ?? 0),
    url: url)
}
func contents(_ folder: URL, hidden: Bool = false) throws -> [Entry] {
  let files = try fm.contentsOfDirectory(
    at: folder,
    includingPropertiesForKeys: [
      .isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey,
    ], options: hidden ? [] : [.skipsHiddenFiles])
  if hidden { return try files.map { try readLocal($0, fresh: false) } }
  return files.compactMap { try? readLocal($0, fresh: false) }
}
protocol Storage {
  func list(_ parent: UInt32) throws -> [Entry]
  func mkdir(_ name: String, _ parent: UInt32) throws -> UInt32
  func send(_ item: Entry, _ parent: UInt32) throws
  func receive(_ item: Entry, _ url: URL) throws
}
// Existing folders are never merged implicitly. A new folder has no entries to enumerate.
func upload(
  _ items: [Entry], to parent: UInt32, on device: Storage,
  batch: CopyControl? = nil
) throws {
  try batch?.checkpoint()
  var files = [UploadFile]()
  var folders = [(name: String, parent: Int)]()
  func collect(_ entries: [Entry], _ index: Int, existing: Set<String> = []) throws {
    var names = existing
    for source in entries {
      try batch?.checkpoint()
      try validate(source.name)
      guard names.insert(source.name.lowercased()).inserted else {
        if let batch {
          batch.skipped += 1
          continue
        }
        throw Failure("“\(source.name)” already exists. Rename it before copying.")
      }
      if source.directory {
        guard let url = source.url, try local(url).directory else {
          throw Failure("Folder changed. Try again.")
        }
        folders.append((source.name, index))
        try autoreleasepool { try collect(contents(url, hidden: true), folders.count) }
      } else {
        files.append(UploadFile(item: source, folder: index))
      }
    }
  }
  let existing = Set(try device.list(parent).map { $0.name.lowercased() })
  try collect(items, 0, existing: existing)
  let title = items.count == 1 ? items[0].name : "\(items.count) items"
  if let link = (device as? Phone)?.wifi, link.alive,
    let batch, files.count > 1
  {
    try link.sendFiles(files, folders, parent, title, batch)
  } else {
    var ids = [parent]
    for folder in folders {
      try batch?.checkpoint()
      ids.append(try device.mkdir(folder.name, ids[folder.parent]))
      batch?.folders += 1
    }
    if let link = (device as? Phone)?.wifi, let batch, let file = files.first,
      let url = file.item.url
    {
      try Recovery.prepare(
        [(url, try link.child(ids[file.folder], file.item.name), file.item.size)],
        upload: true, title: title, link: link, gate: batch)
    }
    let progress =
      files.count > 1 ? batch.map { SelectionProgress(files, title, $0, workers: 1) } : nil
    let phone = device as? Phone
    let original = phone?.control
    if let progress { phone?.control = progress.worker(0) }
    defer { phone?.control = original }
    func finished(_ file: UploadFile) {
      batch?.copied += 1
      progress?.finish(0, files: 1, usb: file.item.size, wifi: 0)
    }
    if let phone, phone.wifi == nil, let batch, files.count > 1 {
      try withUSBInputs(files, batch) { file, handle in
        try phone.sendUSB(file.item, ids[file.folder], handle)
        finished(file)
      }
    } else {
      for file in files {
        try batch?.checkpoint()
        try autoreleasepool { try device.send(file.item, ids[file.folder]) }
        finished(file)
      }
    }
  }
}

protocol PlannedFile { var item: Entry { get } }

struct UploadFile: PlannedFile {
  let item: Entry
  let folder: Int
}

// MTP requires one outstanding transaction. Prepare a bounded window of local files
// on a separate queue while the device worker sends the current window.
private final class USBInputs: @unchecked Sendable {
  private let ready = DispatchGroup()
  private var inputs = [Result<FileHandle, Error>]()
  init(_ files: ArraySlice<UploadFile>, queue: DispatchQueue) {
    ready.enter()
    queue.async { [self] in
      defer { ready.leave() }
      inputs = files.map { file in
        Result {
          let handle = try openUSBInput(file.item)
          if file.item.size > 0 {
            var advice = radvisory(ra_offset: 0, ra_count: Int32(min(file.item.size, 256 * 1024)))
            _ = fcntl(handle.fileDescriptor, F_RDADVISE, &advice)
          }
          return handle
        }
      }
    }
  }
  func input(_ index: Int) throws -> FileHandle {
    ready.wait()
    return try inputs[index].get()
  }
}

private func openUSBInput(_ item: Entry) throws -> FileHandle {
  guard let url = item.url else { throw Failure("Missing source file.") }
  let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
  guard fd >= 0 else { throw Failure("Cannot open “\(item.name)”.") }
  let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  try validateUSBInput(handle, item)
  return handle
}

private func validateUSBInput(_ handle: FileHandle, _ item: Entry) throws {
  var info = stat()
  guard fstat(handle.fileDescriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
    info.st_size >= 0, UInt64(info.st_size) == item.size
  else {
    throw Failure("Source size changed. Try again.")
  }
}

func withUSBInputs(
  _ files: [UploadFile], _ batch: CopyControl,
  send: (UploadFile, FileHandle) throws -> Void
) throws {
  let queue = DispatchQueue(label: "lightspeed.usb.prepare", qos: .userInitiated)
  var base = 0
  var pending: USBInputs?
  while base < files.count {
    try batch.checkpoint()
    let end = min(base + (base == 0 ? 1 : 8), files.count)
    let current = pending
    if end < files.count {
      pending = USBInputs(files[end..<min(end + 8, files.count)], queue: queue)
    }
    for i in base..<end {
      try batch.checkpoint()
      let file = files[i]
      try autoreleasepool {
        let input = try current?.input(i - base) ?? openUSBInput(file.item)
        defer { try? input.close() }
        if current != nil { try validateUSBInput(input, file.item) }
        try send(file, input)
      }
    }
    base = end
  }
}

struct DownloadFile: PlannedFile {
  let item: Entry
  let target: URL

  func stage(_ journal: Recovery? = nil, _ receive: (URL) throws -> Void) throws -> URL {
    let temp =
      journal?.files.first { $0.url == target }?.temp
      ?? target.deletingLastPathComponent().appendingPathComponent(".\(UUID()).partial")
    do {
      try receive(temp)
      return temp
    } catch {
      if journal == nil { try? fm.removeItem(at: temp) }
      throw error
    }
  }

  func publish(_ temp: URL) throws {
    do {
      guard try local(temp).size == item.size else {
        throw Failure("Incomplete download of \(item.name).")
      }
      try fm.moveItem(at: temp, to: target)
    } catch {
      try? fm.removeItem(at: temp)
      throw error
    }
  }
}

func downloadSelection(
  _ items: [Entry], to destination: URL, exactURL: Bool, on device: Storage, batch: CopyControl
) throws {
  var selected = [DownloadFile]()
  var names = Set<URL>()
  for item in items {
    try batch.checkpoint()
    try validate(item.name)
    let target = exactURL ? destination : destination.appendingPathComponent(item.name)
    if !exactURL && (!names.insert(target).inserted || fm.fileExists(atPath: target.path)) {
      batch.skipped += 1
      continue
    }
    selected.append(DownloadFile(item: item, target: target))
  }
  try downloadFiles(selected, on: device, batch: batch)
}

func download(_ item: Entry, to url: URL, on device: Storage, batch: CopyControl? = nil) throws {
  try downloadFiles([DownloadFile(item: item, target: url)], on: device, batch: batch)
}

// Only the MTP worker talks to the phone. The previous file can be checked and
// published on the Mac while MTP reads the next one.
private final class PendingDownload: @unchecked Sendable {
  private let ready = DispatchGroup()
  private var result: Result<Void, Error>?
  init(_ file: DownloadFile, _ temp: URL) {
    ready.enter()
    DispatchQueue.global(qos: .userInitiated).async { [self] in
      result = Result { try file.publish(temp) }
      ready.leave()
    }
  }
  func wait() throws {
    ready.wait()
    try result!.get()
  }
}

func downloadFiles(_ selected: [DownloadFile], on device: Storage, batch: CopyControl?) throws {
  var files = [DownloadFile]()
  func collect(_ file: DownloadFile, _ ancestors: Set<UInt32>) throws {
    try batch?.checkpoint()
    let item = file.item
    try validate(item.name)
    guard !fm.fileExists(atPath: file.target.path) else {
      throw Failure(
        "“\(file.target.lastPathComponent)” already exists. Choose another destination.")
    }
    guard item.directory else { files.append(file); return }
    guard !ancestors.contains(item.id) else { throw Failure("Invalid folder loop on device.") }
    try fm.createDirectory(at: file.target, withIntermediateDirectories: false)
    batch?.folders += 1
    let parents = ancestors.union([item.id])
    try autoreleasepool {
      for child in try device.list(item.id) {
        try collect(
          DownloadFile(
            item: child,
            target: file.target.appendingPathComponent(child.name, isDirectory: child.directory)),
          parents)
      }
    }
  }
  for file in selected { try collect(file, []) }
  guard !files.isEmpty else { return }
  let title = selected.count == 1 ? selected[0].item.name : "\(selected.count) items"
  let phone = device as? Phone
  if let batch, let link = phone?.wifi, link.alive {
    try Recovery.prepare(
      try files.map { ($0.target, try link.path($0.item.id), $0.item.size) },
      upload: false, title: title, link: link, gate: batch)
  }
  if let batch, files.count > 1, let link = phone?.wifi, link.alive {
    try link.receiveFiles(files, title, batch)
    return
  }
  if let batch, files.count > 1 {
    let progress = SelectionProgress(files, title, batch, workers: 2)
    let gates = [progress.worker(0), progress.worker(1)]
    let original = phone?.control
    defer { phone?.control = original }
    var pending: (job: PendingDownload, index: Int, size: UInt64)?
    func finishPrevious() throws {
      guard let previous = pending else { return }
      pending = nil
      try previous.job.wait()
      batch.copied += 1
      progress.finish(previous.index, files: 1, usb: previous.size, wifi: 0)
    }
    defer { try? finishPrevious() }
    for (i, file) in files.enumerated() {
      try batch.checkpoint()
      let index = i % 2
      phone?.control = gates[index]
      try autoreleasepool {
        let temp = try file.stage(batch.journal) { try device.receive(file.item, $0) }
        do { try finishPrevious() } catch {
          try? fm.removeItem(at: temp)
          throw error
        }
        pending = (PendingDownload(file, temp), index, file.item.size)
      }
    }
    try finishPrevious()
    return
  }
  for file in files {
    try batch?.checkpoint()
    try autoreleasepool {
      let temp = try file.stage(batch?.journal) { try device.receive(file.item, $0) }
      try file.publish(temp)
      phone?.wifi?.reportSent(file.item)
      batch?.copied += 1
    }
  }
}

final class Meter {
  var control: CopyControl?
  var started = ProcessInfo.processInfo.systemUptime
  var last = 0.0
  var update: (UInt64, Double) -> Void = { _, _ in }
}
let tick: LIBMTP_progressfunc_t = { bytes, total, context in
  let meter = Unmanaged<Meter>.fromOpaque(context!).takeUnretainedValue()
  if let control = meter.control {
    guard let delay = try? control.checkpoint() else { return 1 }
    meter.started += delay
  }
  let now = ProcessInfo.processInfo.systemUptime
  if now - meter.last > 0.15 || bytes == total {
    meter.last = now
    meter.update(bytes, now - meter.started)
  }
  return 0
}
struct Volume: Identifiable {
  let id: UInt32
  let name: String
}
final class Phone: Storage {
  var wifi: Wireless?
  func openWireless(_ link: Wireless, name: String, keepUSB: Bool = false) {
    if keepUSB, let h = handle {
      link.usb.handle = h
      handle = nil
      link.usb.raw = raw
      link.usb.volume = volume
      link.usb.volumes = volumes
      link.usb.model = model
    }
    close()
    wifi = link
    volume = 1
    volumes = [Volume(id: 1, name: "Shared storage")]
    model = name
  }
  var handle: UnsafeMutablePointer<LIBMTP_mtpdevice_t>?
  var control: CopyControl?
  var presenceCheck: () -> Bool {
    if wifi != nil { return { true } }
    let device = raw
    return { present(device) != 0 }
  }
  private var raw = LIBMTP_raw_device_t()
  var session = UUID()
  var volume: UInt32 = 0
  var model = "Android"
  var volumes = [Volume]()
  var report: ((String) -> Void)?
  private static let libraries: Void = {
    libusb_init(nil)
    LIBMTP_Init()
  }()
  init() { _ = Self.libraries }
  var connected: Bool {
    if let wifi { return wifi.alive || wifi.usb.connected }
    return handle != nil && present(raw) != 0
  }
  func close() {
    wifi?.close()
    wifi = nil
    if let h = handle { LIBMTP_Release_Device(h) }
    handle = nil
    volumes = []
    session = UUID()
  }
  func connect() throws {
    if connected { return }
    close()
    var devices: UnsafeMutablePointer<LIBMTP_raw_device_t>?
    var count: Int32 = 0
    let result = LIBMTP_Detect_Raw_Devices(&devices, &count)
    defer { free(devices) }
    guard result == LIBMTP_ERROR_NONE, count > 0, let devices else {
      throw Failure("Waiting for Android")
    }
    raw = devices.pointee
    guard let h = LIBMTP_Open_Raw_Device_Uncached(devices) else {
      throw Failure("Unlock your phone and close other MTP apps.")
    }
    handle = h
    if let s = LIBMTP_Get_Modelname(h) {
      model = String(cString: s)
      free(s)
    } else {
      model = "Android"
    }
    let storageStatus = LIBMTP_Get_Storage(h, 0)
    var storage = h.pointee.storage
    while let s = storage {
      volumes.append(
        Volume(
          id: s.pointee.id,
          name: s.pointee.StorageDescription.map { String(cString: $0) } ?? "Storage"))
      storage = s.pointee.next
    }
    guard storageStatus == 0 || !volumes.isEmpty, let first = volumes.first else {
      close()
      throw Failure("Unlock your phone and allow file access.")
    }
    volume = first.id
  }
  func list(_ parent: UInt32) throws -> [Entry] {
    try control?.checkpoint()
    if let wifi { return try wifi.list(parent) }
    guard let h = handle else { throw Failure("Phone disconnected.") }
    LIBMTP_Clear_Errorstack(h)
    var next = LIBMTP_Get_Files_And_Folders(h, volume, parent)
    var files = [Entry]()
    while let ptr = next {
      let f = ptr.pointee
      next = f.next
      if let name = f.filename {
        files.append(
          Entry(
            name: String(cString: name), directory: f.filetype == LIBMTP_FILETYPE_FOLDER,
            size: f.filesize, id: f.item_id))
      }
      ptr.pointee.next = nil
      LIBMTP_destroy_file_t(ptr)
    }
    if LIBMTP_Get_Errorstack(h) != nil {
      throw Failure("Cannot read folder. Unlock your phone and refresh.")
    }
    return files
  }
  func mkdir(_ name: String, _ parent: UInt32) throws -> UInt32 {
    try control?.checkpoint()
    if let wifi { return try wifi.mkdir(name, parent) }
    let n = strdup(name)
    defer { free(n) }
    let id = LIBMTP_Create_Folder(handle, n, parent, volume)
    guard id != 0 else { throw Failure("Cannot create \(name).") }
    return id
  }
  private func stream(_ file: Entry, _ body: (UnsafeRawPointer) -> Int32) throws {
    LIBMTP_Clear_Errorstack(handle)
    try control?.checkpoint()
    let m = Meter()
    m.control = control
    control?.publish(file, 0, 0)
    report?(file.name)
    m.update = { [report, control] bytes, time in
      control?.publish(file, bytes, time)
      guard let report else { return }
      let rate = time > 0.2 ? String(format: "  ·  %.1f MB/s", Double(bytes) / time / 1e6) : ""
      report("\(file.name)  ·  \(min(100,Int(100*Double(bytes)/Double(max(file.size,1)))))%" + rate)
    }
    let result = withExtendedLifetime(m) { body(Unmanaged.passUnretained(m).toOpaque()) }
    guard result == 0 else {
      if let reason = control?.interruption { throw reason }
      if !connected { throw CopyInterruption.disconnected }
      var err = LIBMTP_Get_Errorstack(handle)
      var messages = [String]()
      while let e = err {
        if let text = e.pointee.error_text { messages.append(String(cString: text)) }
        err = e.pointee.next
      }
      let detail =
        messages.isEmpty
        ? "Unlock the phone and reconnect the USB cable." : messages.joined(separator: "\n")
      throw Failure("Couldn’t copy “\(file.name)”.\n\n\(detail)")
    }
  }
  func send(_ item: Entry, _ parent: UInt32) throws {
    try control?.checkpoint()
    if let wifi { return try wifi.send(item, parent, control: control) }
    let input = try openUSBInput(item)
    defer { try? input.close() }
    try sendUSB(item, parent, input)
  }

  fileprivate func sendUSB(_ item: Entry, _ parent: UInt32, _ input: FileHandle) throws {
    guard let f = LIBMTP_new_file_t() else { throw Failure("Cannot allocate file metadata.") }
    defer { LIBMTP_destroy_file_t(f) }
    f.pointee.filename = strdup(item.name)
    f.pointee.filesize = item.size
    f.pointee.storage_id = volume
    f.pointee.parent_id = parent
    f.pointee.filetype = LIBMTP_FILETYPE_UNKNOWN
    // A cancelled upload can only remove the object allocated for this operation.
    var finished = false
    defer {
      if !finished, control?.interruption == .stopped, connected,
        f.pointee.item_id != 0, f.pointee.item_id != .max,
        let metadata = LIBMTP_Get_Filemetadata(handle, f.pointee.item_id)
      {
        defer { LIBMTP_destroy_file_t(metadata) }
        if let name = metadata.pointee.filename, String(cString: name) == item.name,
          metadata.pointee.storage_id == volume, metadata.pointee.filesize < item.size
        {
          _ = LIBMTP_Delete_Object(handle, f.pointee.item_id)
        }
      }
    }
    if item.size > 8 * 1024 * 1024,
      LIBMTP_Check_Capability(handle, LIBMTP_DEVICECAP_SendPartialObject) != 0,
      LIBMTP_Check_Capability(handle, LIBMTP_DEVICECAP_EditObjects) != 0
    {
      let block = 8 * 1024 * 1024
      f.pointee.filesize = UInt64(block)
      try stream(item) { context in
        guard
          LIBMTP_Send_File_From_File_Descriptor(handle, input.fileDescriptor, f, tick, context) == 0
        else { return -1 }
        let id = f.pointee.item_id
        guard id != 0, LIBMTP_BeginEditObject(handle, id) == 0 else { return -1 }
        var offset = UInt64(block)
        var buffer = [UInt8](repeating: 0, count: block)
        while offset < item.size {
          let count = min(block, Int(item.size - offset))
          let n = Darwin.read(input.fileDescriptor, &buffer, count)
          guard n > 0, LIBMTP_SendPartialObject(handle, id, offset, &buffer, UInt32(n)) == 0 else {
            break
          }
          offset += UInt64(n)
          if tick(offset, item.size, context) != 0 { break }
        }
        let status = LIBMTP_EndEditObject(handle, id)
        return offset == item.size && control?.interruption == nil ? status : -1
      }
      let saved = LIBMTP_Get_Filemetadata(handle, f.pointee.item_id)
      defer { if let saved { LIBMTP_destroy_file_t(saved) } }
      guard saved?.pointee.filesize == item.size else {
        throw Failure(
          "The phone did not confirm the full size of “\(item.name)”. Check the destination before retrying."
        )
      }
    } else {
      try stream(item) {
        LIBMTP_Send_File_From_File_Descriptor(handle, input.fileDescriptor, f, tick, $0)
      }
    }
    finished = true
  }
  func receive(_ item: Entry, _ url: URL) throws {
    try control?.checkpoint()
    if let wifi { return try wifi.receive(item, url, control: control) }
    if item.size > 8 * 1024 * 1024,
      LIBMTP_Check_Capability(handle, LIBMTP_DEVICECAP_GetPartialObject) != 0
    {
      guard fm.createFile(atPath: url.path, contents: nil) else {
        throw Failure("Cannot create download file.")
      }
      let output = try FileHandle(forWritingTo: url)
      defer { try? output.close() }
      var diskError: Error?
      try stream(item) { context in
        var offset: UInt64 = 0
        while offset < item.size {
          var bytes: UnsafeMutablePointer<UInt8>?
          var count: UInt32 = 0
          let wanted = UInt32(min(8 * 1024 * 1024, item.size - offset))
          defer { free(bytes) }
          guard LIBMTP_GetPartialObject(handle, item.id, offset, wanted, &bytes, &count) == 0,
            let bytes, count > 0, count <= wanted
          else { return -1 }
          do {
            try output.write(contentsOf: UnsafeRawBufferPointer(start: bytes, count: Int(count)))
          } catch {
            diskError = error
            return 0
          }
          offset += UInt64(count)
          if tick(offset, item.size, context) != 0 { return -1 }
        }
        return 0
      }
      if let diskError { throw diskError }
      try output.close()
      return
    }
    try stream(item) { LIBMTP_Get_File_To_File(handle, item.id, url.path, tick, $0) }
  }
  var supportsPartialRead: Bool {
    guard let handle else { return false }
    return LIBMTP_Check_Capability(handle, LIBMTP_DEVICECAP_GetPartialObject) != 0
  }
  func readRange(_ id: UInt32, offset: UInt64, count: Int) throws -> Data {
    guard let handle else { throw Failure("Phone disconnected.") }
    guard count > 0 else { return Data() }
    var bytes: UnsafeMutablePointer<UInt8>?
    var got: UInt32 = 0
    let wanted = UInt32(min(count, Int(UInt32.max)))
    defer { free(bytes) }
    guard LIBMTP_GetPartialObject(handle, id, offset, wanted, &bytes, &got) == 0,
      let bytes, got > 0, got <= wanted
    else { throw Failure("Could not read from device.") }
    return Data(bytes: bytes, count: Int(got))
  }
}

extension Phone {
  func rename(_ item: Entry, to name: String, parent: UInt32) throws {
    try validate(name)
    let items = try list(parent)
    guard items.contains(item),
      !items.contains(where: {
        $0.id != item.id && $0.name.caseInsensitiveCompare(name) == .orderedSame
      })
    else { throw Failure("The item changed or that name is already taken. Refresh and try again.") }
    try setName(item.id, name)
  }
  private func setName(_ id: UInt32, _ name: String) throws {
    if let wifi { return try wifi.rename(id, name) }
    let text = strdup(name)
    defer { free(text) }
    guard LIBMTP_Set_Object_Filename(handle, id, text) == 0 else {
      throw Failure("The phone could not rename the item to “\(name)”.")
    }
  }
  func remove(_ items: [Entry], parent: UInt32) throws {
    let current = Set(try list(parent))
    guard items.allSatisfy({ current.contains($0) }) else {
      throw Failure("The phone contents changed. Refresh and try again.")
    }
    for item in items {
      try control?.checkpoint()
      if let wifi {
        try wifi.remove(item.id)
        continue
      }
      guard item.id != 0, item.id != .max, LIBMTP_Delete_Object(handle, item.id) == 0 else {
        throw Failure("The phone could not delete “\(item.name)”.")
      }
    }
  }
  func replace(_ edit: EditSession) throws {
    let item = edit.item
    let parent = edit.parent
    guard try list(parent).contains(item) else {
      throw Failure("The original file changed or moved. Your Mac copy is still available.")
    }
    let folder = edit.url.deletingLastPathComponent()
    let check = folder.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: check) }
    try download(item, to: check, on: self)
    guard fm.contentsEqual(atPath: check.path, andPath: edit.original.path) else {
      throw Failure("The phone file changed since you opened it. Your edits are still on the Mac.")
    }
    try fm.removeItem(at: check)
    let temp =
      "Lightspeed-\(UUID())." + (edit.url.pathExtension.isEmpty ? "tmp" : edit.url.pathExtension)
    var replacement = try local(edit.url)
    replacement.name = temp
    try send(replacement, parent)
    guard let saved = try list(parent).first(where: { $0.name == temp }) else {
      throw Failure("Cannot verify the new copy. Your original is unchanged.")
    }
    try download(saved, to: check, on: self)
    guard fm.contentsEqual(atPath: check.path, andPath: edit.url.path) else {
      throw Failure("Verification failed. Your original is unchanged.")
    }
    guard let current = try list(parent).first(where: { $0.id == item.id }), current == item else {
      throw Failure("Original changed while saving. Both copies are on the phone.")
    }
    let backup =
      "Lightspeed-original-\(UUID())."
      + (edit.url.pathExtension.isEmpty ? "bak" : edit.url.pathExtension)
    try control?.checkpoint()
    // Complete the rename sequence without pausing between operations.
    try setName(item.id, backup)
    do { try setName(saved.id, item.name) } catch {
      do { try setName(item.id, item.name) } catch {
        throw Failure("Original saved on phone as \(backup).")
      }
      throw error
    }
    if let wifi { return try wifi.remove(item.id) }
    guard LIBMTP_Delete_Object(handle, item.id) == 0 else {
      throw Failure("Changes saved. The phone kept the original as \(backup).")
    }
  }
}
