import CryptoKit
import Foundation

extension Phone {
  func folderID(_ path: String) throws -> UInt32 {
    var id = UInt32.max
    for part in path.split(separator: "/") {
      guard let entry = try list(id).first(where: { $0.directory && $0.name == part }) else {
        throw Failure("Folder unavailable over USB.")
      }
      id = entry.id
    }
    return id
  }
  func stage(_ name: String, _ parent: UInt32, _ fd: Int32, size: UInt64) throws -> UInt32 {
    guard let h = handle, LIBMTP_Check_Capability(h, LIBMTP_DEVICECAP_EditObjects) != 0,
      let f = LIBMTP_new_file_t()
    else { throw Failure("USB editing unavailable.") }
    defer { LIBMTP_destroy_file_t(f) }
    f.pointee.filename = strdup(name)
    f.pointee.storage_id = volume
    f.pointee.parent_id = parent
    f.pointee.filesize = 4096
    f.pointee.filetype = LIBMTP_FILETYPE_UNKNOWN
    guard LIBMTP_Send_File_From_File_Descriptor(h, fd, f, nil, nil) == 0 else {
      throw Failure("Cannot create USB staging file.")
    }
    let id = f.pointee.item_id
    guard LIBMTP_BeginEditObject(h, id) == 0 else {
      _ = LIBMTP_Delete_Object(h, id)
      throw Failure("Cannot edit USB file.")
    }
    // Android MTP rejects offsets beyond the edit session's tracked length.
    // Wi-Fi writes alone do not advance that length.
    guard LIBMTP_TruncateObject(h, id, size) == 0 else {
      _ = LIBMTP_EndEditObject(h, id)
      _ = LIBMTP_Delete_Object(h, id)
      throw Failure("Cannot size the USB staging file.")
    }
    return id
  }
  func publish(_ id: UInt32, at path: String, name: String) throws {
    let folder = try folderID(path)
    guard let staged = try list(folder).first(where: { $0.id == id }) else {
      throw Failure("Staging file unavailable.")
    }
    try rename(staged, to: name, parent: folder)
  }
  func part(_ id: UInt32, _ offset: UInt64, _ count: Int) throws -> Data {
    var result = Data()
    while result.count < count {
      var bytes: UnsafeMutablePointer<UInt8>?
      var n: UInt32 = 0
      defer { free(bytes) }
      guard let h = handle,
        LIBMTP_GetPartialObject(
          h, id, offset + UInt64(result.count), UInt32(count - result.count), &bytes, &n) == 0,
        let bytes, n > 0, n <= count - result.count
      else { throw Failure("USB read interrupted.") }
      result.append(bytes, count: Int(n))
    }
    return result
  }
  func writePart(_ id: UInt32, _ offset: UInt64, _ bytes: inout Data) throws {
    let count = UInt32(bytes.count)
    guard let h = handle,
      bytes.withUnsafeMutableBytes({
        LIBMTP_SendPartialObject(h, id, offset, $0.bindMemory(to: UInt8.self).baseAddress, count)
      }) == 0
    else { throw Failure("USB write interrupted.") }
  }
}

final class Chunks {
  let lock = NSLock()
  var next: UInt64 = 0, completed: UInt64 = 0
  private(set) var usbBytes: UInt64 = 0, wifiBytes: UInt64 = 0
  func status(_ phase: String, _ count: Int) -> String {
    lock.withLock { "\(phase),\(usbBytes),\(wifiBytes),\(count)" }
  }
  var retries = [Range<UInt64>]()
  var dead = Set<Int>()
  var failure: Error?
  var started = ProcessInfo.processInfo.systemUptime
  func claim(_ size: UInt64) -> Range<UInt64>? {
    lock.withLock {
      if let range = retries.popLast() { return range }
      guard next < size else { return nil }
      let start = next
      next = min(next + min(8 * 1024 * 1024, max(1024 * 1024, size / 4)), size)
      return start..<next
    }
  }
  func run(
    _ item: Entry, lanes: Int, control: CopyControl?, body: (Int, Range<UInt64>) throws -> Void
  ) throws {
    control?.publish(item, 0, 0)
    while completed < item.size {
      try control?.checkpoint()
      let active = (0..<lanes).filter { !dead.contains($0) }
      guard !active.isEmpty else { throw failure ?? CopyInterruption.disconnected }
      DispatchQueue.concurrentPerform(iterations: active.count) { i in
        let lane = active[i]
        while let range = claim(item.size) {
          do {
            try control?.checkpoint()
            try autoreleasepool { try body(lane, range) }
            lock.withLock {
              completed += UInt64(range.count)
              if lane == 1 {
                usbBytes += UInt64(range.count)
              } else {
                wifiBytes += UInt64(range.count)
              }
              control?.publish(
                item, completed, ProcessInfo.processInfo.systemUptime - started, usbBytes: usbBytes,
                wifiBytes: wifiBytes)
            }
          } catch {
            lock.withLock {
              retries.append(range)
              dead.insert(lane)
              failure = error
            }
            break
          }
        }
      }
      try control?.checkpoint()
    }
  }
}
extension Wireless {
  func copy(
    _ item: Entry, _ fd: Int32, _ remote: String, _ object: UInt32?, _ upload: Bool,
    _ control: CopyControl?
  ) throws {
    let work = Chunks()
    let count = object == nil ? 1 : 2
    let phase = upload ? "send" : "receive"
    let extra = item.size >= 128 * 1024 * 1024 && object != nil
      ? Wire(wire.ip, wire.pin, wire.token) : nil
    defer { extra?.close() }
    var editing = upload && object != nil
    defer { if editing, let id = object, let h = usb.handle { _ = LIBMTP_EndEditObject(h, id) } }
    try work.run(item, lanes: extra == nil ? count : 3, control: control) { lane, range in
      let stream = lane == 2 ? extra! : wire
      let offset = range.lowerBound
      let n = range.count
      if upload {
        var data = Data(count: n)
        guard data.withUnsafeMutableBytes({ pread(fd, $0.baseAddress!, n, Int64(offset)) }) == n
        else { throw Failure("Source file changed.") }
        if lane == 1, let id = object {
          try usb.writePart(id, offset, &data)
        } else {
          try stream.call("write", remote, to: work.status(phase, count), offset: offset, data: data)
        }
      } else {
        let data: Data
        if lane == 1, let id = object {
          data = try usb.part(id, offset, n)
        } else {
          data = try stream.call(
            "read", remote, to: work.status(phase, count), offset: offset, count: n)
        }
        guard data.count == n,
          data.withUnsafeBytes({ pwrite(fd, $0.baseAddress!, n, Int64(offset)) }) == n
        else { throw Failure("Incomplete download. Check available space.") }
      }
    }
    if editing, let id = object, let h = usb.handle {
      _ = LIBMTP_EndEditObject(h, id)
      editing = false
    }
    try control?.checkpoint()
    control?.update?(
      CopyProgress(
        name: "Verifying " + item.name, fraction: 1, copied: control?.copied ?? 0,
        skipped: control?.skipped ?? 0, usbBytes: work.usbBytes, wifiBytes: work.wifiBytes))
    let local = try fileHash(item.size, control) { offset, n in
      var data = Data(count: n)
      guard data.withUnsafeMutableBytes({ pread(fd, $0.baseAddress!, n, Int64(offset)) }) == n
      else { throw Failure("Cannot verify local file.") }
      return data
    }
    let other: String
    do {
      other = String(
        decoding: try wire.call(
          "hash", remote, to: work.status("verify", count),
          timeout: max(30, Double(item.size) / 15e6)),
        as: UTF8.self)
    } catch {
      guard let id = object, usb.connected else { throw error }
      alive = false
      other = try fileHash(item.size, control) { offset, n in try self.usb.part(id, offset, n) }
    }
    try control?.checkpoint()
    guard other == local else {
      throw Failure("Checksum mismatch. The new file was not published.")
    }
    lastUSB = work.usbBytes
    lastWiFi = work.wifiBytes
    if alive && item.size >= 2_097_152 {
      _ = try? wire.call("hello", to: work.status("done", count), timeout: 2)
    }
  }
  private func fileHash(_ size: UInt64, _ control: CopyControl?, read: (UInt64, Int) throws -> Data)
    throws -> String
  {
    var hash = SHA256()
    var offset: UInt64 = 0
    while offset < size {
      try control?.checkpoint()
      let length = Int(min(size - offset, 4 * 1024 * 1024))
      hash.update(data: try read(offset, length))
      offset += UInt64(length)
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }
}
