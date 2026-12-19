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

// Shared by one transfer batch. Only the USB worker waits on this condition.
struct CopyProgress {
  static let segmentCount = 48
  var name = ""
  var fraction = 0.0
  var rate = 0.0
  var eta: Double? = nil
  var transferred: UInt64 = 0
  var totalBytes: UInt64 = 0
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
  // Counters and reporting are confined to the serial USB queue (or guarded by Chunks.lock).
  var copied = 0, skipped = 0, folders = 0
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
  func stop(_ cause: CopyInterruption = .stopped) {
    lock.lock()
    defer { lock.unlock() }
    if reason == nil { reason = cause }
    lock.broadcast()
  }
  var interruption: CopyInterruption? {
    lock.lock()
    defer { lock.unlock() }
    return reason
  }
  @discardableResult func checkpoint() throws -> Double {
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
