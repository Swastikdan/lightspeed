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

// Shared by one transfer batch. Only the USB worker waits on this condition.
struct CopyProgress {
  var name = ""
  var fraction = 0.0
  var rate = 0.0
  var copied = 0
  var skipped = 0
  var usbBytes: UInt64 = 0
  var wifiBytes: UInt64 = 0
  var pathSummary: String {
    let usb = ByteCountFormatter.string(
      fromByteCount: Int64(clamping: usbBytes), countStyle: .decimal)
    let wifi = ByteCountFormatter.string(
      fromByteCount: Int64(clamping: wifiBytes), countStyle: .decimal)
    if usbBytes > 0 && wifiBytes > 0 { return "2 links used  ·  USB \(usb)  ·  Wi-Fi \(wifi)" }
    if usbBytes > 0 { return "USB \(usb)" }
    if wifiBytes > 0 { return "Wi-Fi \(wifi)" }
    return ""
  }
}
final class CopyControl {
  // Counters and reporting are confined to the serial USB queue.
  var copied = 0, skipped = 0, folders = 0
  var update: ((CopyProgress) -> Void)?
  private var lastUpdate = 0.0
  func publish(
    _ item: Entry, _ bytes: UInt64, _ seconds: Double, usbBytes: UInt64? = nil,
    wifiBytes: UInt64 = 0
  ) {
    let now = ProcessInfo.processInfo.systemUptime
    guard let update, now - lastUpdate >= 0.12 || bytes == item.size && item.size >= 2_097_152
    else { return }
    lastUpdate = now
    update(
      CopyProgress(
        name: item.name, fraction: min(1, Double(bytes) / Double(max(1, item.size))),
        rate: seconds > 0.2 ? Double(bytes) / seconds / 1e6 : 0, copied: copied, skipped: skipped,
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
