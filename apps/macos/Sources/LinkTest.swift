import Foundation

extension Wireless {
  func testLinks(_ control: CopyControl?, detectCable: Bool = true, megabytes: Int = 48) throws
    -> String
  {
    if detectCable { checkCable() }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let name = "Lightspeed-check-\(UUID()).bin"
    let file = root.appendingPathComponent(name)
    let copy = root.appendingPathComponent("readback")
    let length = megabytes * 1024 * 1024 + 173
    guard fm.createFile(atPath: file.path, contents: nil) else {
      throw Failure("Could not create test file.")
    }
    let out = try FileHandle(forWritingTo: file)
    for i in 0...megabytes {
      try out.write(
        contentsOf: Data(
          repeating: UInt8(truncatingIfNeeded: i), count: i == megabytes ? 173 : 1024 * 1024))
    }
    try out.close()
    let folder = try list(.max).first { $0.name == "Download" && $0.directory }?.id ?? UInt32.max
    let source = try local(file)
    let start = ProcessInfo.processInfo.systemUptime
    try send(source, folder, control: control)
    let up = Double(length) / 1e6 / (ProcessInfo.processInfo.systemUptime - start)
    let upload = CopyProgress(usbBytes: lastUSB, wifiBytes: lastWiFi)
    guard
      let saved = try list(folder).first(where: {
        $0.name == name && !$0.directory && $0.size == length
      })
    else { throw Failure("Cannot locate test copy. Check Downloads.") }
    defer { try? remove(saved.id) }
    let restart = ProcessInfo.processInfo.systemUptime
    try receive(saved, copy, control: control)
    let down = Double(length) / 1e6 / (ProcessInfo.processInfo.systemUptime - restart)
    let download = CopyProgress(usbBytes: lastUSB, wifiBytes: lastWiFi)
    guard fm.contentsEqual(atPath: file.path, andPath: copy.path) else {
      throw Failure("Round-trip bytes differ.")
    }
    return "Verified \(megabytes) MiB each way.\n\nTo phone   " + String(format: "%.1f MB/s · ", up)
      + upload.pathSummary + "\nTo Mac       "
      + String(format: "%.1f MB/s · ", down) + download.pathSummary
  }
}
