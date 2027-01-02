import Foundation

enum CopyInterruption: LocalizedError, Equatable {
  case stopped, disconnected
  var errorDescription: String? {
    switch self {
    case .stopped: return "Transfer stopped"
    case .disconnected:
      return
        "Phone disconnected. Copy stopped. Reconnect and unlock the phone, then select File transfer. Check for an incomplete copy on the phone before retrying."
    }
  }
}

func formatETA(_ seconds: Double) -> String {
  guard seconds.isFinite && seconds >= 1 else { return "" }
  let total = Int(seconds.rounded())
  if total < 60 { return "\(total)s left" }
  let h = total / 3600
  let m = (total % 3600) / 60
  let s = total % 60
  if h > 0 { return "\(h)h \(m)m left" }
  if m >= 10 || s == 0 { return "\(m)m left" }
  return "\(m)m \(s)s left"
}

func formatBytes(_ value: UInt64) -> String {
  ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .decimal)
}

enum SegmentState: UInt8 {
  case empty = 0
  case active = 1
  case usb = 2
  case wifi = 3
}

// A snapshot for the transfer bar.
struct CopyProgress {
  static let segmentCount = 48
  var name = ""
  var fraction = 0.0
  var rate = 0.0
  var eta: Double? = nil
  var transferred: UInt64 = 0
  var totalBytes: UInt64 = 0
  var fileCount = 0
  var copied = 0
  var skipped = 0
  var usbBytes: UInt64 = 0
  var wifiBytes: UInt64 = 0
  var segments = [UInt8](repeating: SegmentState.empty.rawValue, count: segmentCount)
  var verifying = false
  var sizeSummary: String {
    guard totalBytes > 0 else { return "" }
    return "\(formatBytes(min(transferred, totalBytes))) / \(formatBytes(totalBytes))"
  }
  var etaText: String {
    if verifying { return "Verifying…" }
    guard let eta else { return "" }
    return formatETA(eta)
  }
  var pathSummary: String {
    let usb = formatBytes(usbBytes)
    let wifi = formatBytes(wifiBytes)
    if usbBytes > 0 && wifiBytes > 0 { return "2 links · USB \(usb) · Wi-Fi \(wifi)" }
    if usbBytes > 0 { return "USB \(usb)" }
    if wifiBytes > 0 { return "Wi-Fi \(wifi)" }
    return ""
  }
}

final class CopyControl {
  // File workers keep independent rate samples but share pause and stop with the selection.
  private let parent: CopyControl?
  var recovery: Recovery?
  var journal: Recovery? { recovery ?? parent?.journal }
  private let indexLock = NSLock()
  private var index = (id: UUID?.none, count: 0, sources: [URL: Int](), partials: [String: Int]())

  // Workers look up every file they copy. Index the journal once instead of scanning it each time.
  private func position(_ find: (_ sources: [URL: Int], _ partials: [String: Int]) -> Int?)
    -> Recovery.File?
  {
    guard let recovery else { return parent?.position(find) }
    return indexLock.withLock {
      if index.id != recovery.id || index.count != recovery.files.count {
        index = (recovery.id, recovery.files.count, [:], [:])
        for (i, file) in recovery.files.enumerated() {
          if index.sources[file.url] == nil { index.sources[file.url] = i }
          index.partials[file.id.uuidString] = i
        }
      }
      return find(index.sources, index.partials).map { recovery.files[$0] }
    }
  }
  func record(at url: URL?) -> Recovery.File? {
    guard let url else { return nil }
    return position { sources, _ in sources[url] }
  }
  // Partial downloads are named “.<journal file ID>.partial”.
  func record(partial url: URL) -> Recovery.File? {
    let id = String(url.lastPathComponent.dropFirst().dropLast(".partial".count))
    guard let file = position({ _, partials in partials[id] }), file.temp == url else { return nil }
    return file
  }
  var isFileWorker: Bool { parent != nil }
  init(parent: CopyControl? = nil) { self.parent = parent }
  var copied = 0, skipped = 0, folders = 0
  var preparing: ((String) -> Void)?
  var update: ((CopyProgress) -> Void)?
  private var lastUpdate = 0.0
  private var samples = [(Double, UInt64)]()
  private var trackedName = ""
  func publish(
    _ item: Entry, _ bytes: UInt64, _ seconds: Double, usbBytes: UInt64? = nil,
    wifiBytes: UInt64 = 0, segments: [UInt8]? = nil, force: Bool = false
  ) {
    let now = ProcessInfo.processInfo.systemUptime
    if trackedName != item.name || bytes == 0 {
      trackedName = item.name
      samples.removeAll(keepingCapacity: true)
    }
    if bytes > 0 {
      samples.append((now, bytes))
      while let first = samples.first, now - first.0 > 4.0, samples.count > 2 {
        samples.removeFirst()
      }
    }
    guard let update,
      force || now - lastUpdate >= 0.12 || bytes == item.size && item.size >= 2_097_152
    else { return }
    lastUpdate = now
    var rate = seconds > 0.2 ? Double(bytes) / seconds / 1e6 : 0
    if let first = samples.first, let last = samples.last, last.0 - first.0 >= 0.4,
      last.1 >= first.1
    {
      let recent = Double(last.1 - first.1) / (last.0 - first.0) / 1e6
      if recent > 0 { rate = recent }
    }
    let remaining = item.size > bytes ? Double(item.size - bytes) : 0
    let eta: Double? = (rate > 0.1 && remaining > 0) ? (remaining / (rate * 1e6)) : nil
    let u = usbBytes ?? min(bytes, item.size)
    let fallbackSegments: [UInt8]
    if let segments {
      fallbackSegments = segments
    } else {
      var map = [UInt8](repeating: 0, count: CopyProgress.segmentCount)
      let filled =
        item.size > 0
        ? Int((Double(bytes) / Double(item.size) * Double(CopyProgress.segmentCount)).rounded(.up))
        : 0
      for i in 0..<min(CopyProgress.segmentCount, filled) {
        map[i] = SegmentState.usb.rawValue
      }
      fallbackSegments = map
    }
    update(
      CopyProgress(
        name: item.name, fraction: min(1, Double(bytes) / Double(max(1, item.size))),
        rate: rate, eta: eta, transferred: min(bytes, item.size), totalBytes: item.size,
        copied: copied, skipped: skipped, usbBytes: u, wifiBytes: wifiBytes,
        segments: fallbackSegments))
  }
  var summary: String {
    var parts = [String]()
    if copied > 0 { parts.append("\(copied) file" + (copied == 1 ? "" : "s")) }
    if folders > 0 { parts.append("\(folders) folder" + (folders == 1 ? "" : "s")) }
    let done = parts.isEmpty ? "" : parts.joined(separator: ", ") + " copied"
    return [done, skipped == 0 ? "" : "\(skipped) skipped (already exist)"].filter { !$0.isEmpty }
      .joined(separator: " · ")
  }
  private let lock = NSCondition()
  private var paused = false
  var isPaused: Bool { lock.withLock { paused } }
  private var reason: CopyInterruption?
  func pause(_ value: Bool) {
    lock.lock()
    defer { lock.unlock() }
    paused = value
    lock.broadcast()
  }
  // Checkpoints only run between requests. Closing the sockets of the request in flight
  // lets Stop take effect at once instead of after a slow chunk or checksum.
  private var interrupts = [UUID: () -> Void]()
  func interrupting<T>(_ cancel: @escaping () -> Void, _ body: () throws -> T) throws -> T {
    if let parent { return try parent.interrupting(cancel, body) }
    let id = UUID()
    lock.withLock { interrupts[id] = cancel }
    defer { lock.withLock { interrupts[id] = nil } }
    do {
      if let interruption { throw interruption }
      return try body()
    } catch {
      if let interruption { throw interruption }
      throw error
    }
  }
  func stop(_ cause: CopyInterruption = .stopped) {
    let pending = lock.withLock { () -> [() -> Void] in
      if reason == nil { reason = cause }
      lock.broadcast()
      return Array(interrupts.values)
    }
    for cancel in pending { cancel() }
  }
  var interruption: CopyInterruption? {
    if let parent { return parent.interruption }
    lock.lock()
    defer { lock.unlock() }
    return reason
  }
  @discardableResult func checkpoint() throws -> Double {
    if let parent { return try parent.checkpoint() }
    lock.lock()
    defer { lock.unlock() }
    let start = ProcessInfo.processInfo.systemUptime
    while paused && reason == nil { lock.wait() }
    if let reason { throw reason }
    return ProcessInfo.processInfo.systemUptime - start
  }
}

struct EditSession {
  let item: Entry
  let parent: UInt32
  let volume: UInt32
  let session: UUID
  let url: URL
  let original: URL
}

// One meter per selection. A worker reports provisional bytes while copying and commits
// the final link split only after the file (or packed request) has been published.
final class SelectionProgress {
  private let lock = NSLock()
  private let title: String
  private let count: Int
  private let total: UInt64
  private let control: CopyControl
  private let start = ProcessInfo.processInfo.systemUptime
  private var last = 0.0
  private var active: [(usb: UInt64, wifi: UInt64)]
  private(set) var done = 0
  private(set) var usb: UInt64 = 0
  private(set) var wifi: UInt64 = 0

  init<File: PlannedFile>(_ files: [File], _ title: String, _ control: CopyControl, workers: Int) {
    self.title = title
    self.control = control
    count = files.count
    total = files.reduce(0) { $0 + $1.item.size }
    active = Array(repeating: (0, 0), count: workers)
    report()
  }

  func worker(_ index: Int) -> CopyControl {
    let gate = CopyControl(parent: control)
    gate.update = { [self] progress in
      lock.withLock {
        active[index] = (progress.usbBytes, progress.wifiBytes)
        report()
      }
    }
    return gate
  }

  func discardInFlight() {
    lock.withLock { for index in active.indices { active[index] = (0, 0) } }
  }

  func finish(_ index: Int, files: Int, usb: UInt64, wifi: UInt64) {
    lock.withLock {
      active[index] = (0, 0)
      self.usb += usb
      self.wifi += wifi
      done += files
      report()
    }
  }

  private func report() {
    let now = ProcessInfo.processInfo.systemUptime
    guard last == 0 || now - last >= 0.12 || done == count else { return }
    last = now
    let wired = active.reduce(usb) { $0 + $1.usb }
    let wireless = active.reduce(wifi) { $0 + $1.wifi }
    let bytes = min(total, wired + wireless)
    let fraction = total == 0 ? Double(done) / Double(count) : Double(bytes) / Double(total)
    let shown = done == count ? 1 : min(0.99, fraction)
    let share = Double(wired) / Double(max(1, bytes))
    let segments = (0..<CopyProgress.segmentCount).map {
      ls_segment(UInt32($0), UInt32(CopyProgress.segmentCount), shown, share)
    }
    let elapsed = now - start
    let rate = elapsed > 0.3 ? Double(bytes) / elapsed / 1e6 : 0
    control.update?(
      CopyProgress(
        name: title, fraction: shown,
        rate: rate, eta: rate > 0 ? Double(total - bytes) / (rate * 1e6) : nil,
        transferred: bytes, totalBytes: total, fileCount: count, copied: done,
        skipped: control.skipped, usbBytes: wired, wifiBytes: wireless, segments: segments))
  }
}
