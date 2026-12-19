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

func formatDuration(_ seconds: Double) -> String {
  guard seconds.isFinite && seconds >= 0 else { return "" }
  let total = Int(seconds.rounded())
  let h = total / 3600
  let m = (total % 3600) / 60
  let s = total % 60
  if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
  return String(format: "%d:%02d", m, s)
}

// Shared by one transfer batch. Only the USB worker waits on this condition.
struct CopyProgress {
  var name = ""
  var fraction = 0.0
  var rate = 0.0
  var elapsed = 0.0
  var eta: Double? = nil
  var chunksDone = 0
  var chunksTotal = 0
  var copied = 0
  var skipped = 0
  var usbBytes: UInt64 = 0
  var wifiBytes: UInt64 = 0
  var verifying = false
  var pathSummary: String {
    let usb = ByteCountFormatter.string(
      fromByteCount: Int64(clamping: usbBytes), countStyle: .decimal)
    let wifi = ByteCountFormatter.string(
      fromByteCount: Int64(clamping: wifiBytes), countStyle: .decimal)
    if usbBytes > 0 && wifiBytes > 0 { return "2 links · USB \(usb) · Wi-Fi \(wifi)" }
    if usbBytes > 0 { return "USB \(usb)" }
    if wifiBytes > 0 { return "Wi-Fi \(wifi)" }
    return ""
  }
  var timingSummary: String {
    if verifying { return elapsed > 0 ? "\(formatDuration(elapsed)) elapsed · Verifying…" : "Verifying…" }
    var parts = [String]()
    if chunksTotal > 1 { parts.append("\(chunksDone)/\(chunksTotal) chunks") }
    if elapsed >= 0.5 { parts.append("\(formatDuration(elapsed)) elapsed") }
    if let eta, eta >= 1 { parts.append("~\(formatDuration(eta)) left") }
    return parts.joined(separator: " · ")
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
    wifiBytes: UInt64 = 0, chunksDone: Int = 0, chunksTotal: Int = 0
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
    guard let update, now - lastUpdate >= 0.12 || bytes == item.size && item.size >= 2_097_152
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
    let computedTotal =
      chunksTotal > 0 ? chunksTotal : (item.size > 8 * 1024 * 1024 ? Int((item.size + 8 * 1024 * 1024 - 1) / (8 * 1024 * 1024)) : (item.size > 0 ? 1 : 0))
    let computedDone =
      chunksTotal > 0 ? chunksDone : (item.size > 0 ? min(computedTotal, Int(bytes / (8 * 1024 * 1024)) + (bytes == item.size ? 1 : 0)) : 0)
    update(
      CopyProgress(
        name: item.name, fraction: min(1, Double(bytes) / Double(max(1, item.size))),
        rate: rate, elapsed: max(0, seconds), eta: eta,
        chunksDone: min(computedDone, computedTotal), chunksTotal: computedTotal,
        copied: copied, skipped: skipped,
        usbBytes: usbBytes ?? min(bytes, item.size), wifiBytes: wifiBytes))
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
