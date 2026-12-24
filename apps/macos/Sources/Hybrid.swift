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
  func discardObject(_ id: UInt32) {
    guard let h = handle, id != 0, id != .max else { return }
    _ = LIBMTP_Delete_Object(h, id)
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
  private(set) var chunksDone = 0
  private(set) var chunksTotal = 0
  private(set) var segments = [UInt8](
    repeating: SegmentState.empty.rawValue, count: CopyProgress.segmentCount)
  func status(_ phase: String, _ count: Int) -> String {
    lock.withLock { "\(phase),\(usbBytes),\(wifiBytes),\(count),\(chunksDone),\(chunksTotal)" }
  }
  var retries = [Range<UInt64>]()
  var dead = Set<Int>()
  var laneErrors = [Int: Int]()
  private(set) var allWiFiDead = false
  var failure: Error?
  var started = ProcessInfo.processInfo.systemUptime
  private var tailStart = UInt64.max
  private let tailStep: UInt64 = 1 << 20
  func chunkSize(for size: UInt64) -> UInt64 {
    ls_block_size(size)
  }
  private func mark(_ range: Range<UInt64>, total: UInt64, state: SegmentState) {
    guard total > 0 else { return }
    let count = CopyProgress.segmentCount
    let startIdx = min(count - 1, Int((Double(range.lowerBound) / Double(total)) * Double(count)))
    let endIdx = min(
      count - 1,
      max(startIdx, Int(((Double(range.upperBound - 1) / Double(total)) * Double(count)))))
    for i in startIdx...endIdx {
      // Never downgrade a finished USB/Wi-Fi segment back to active/empty.
      if state == .active && segments[i] >= SegmentState.usb.rawValue { continue }
      segments[i] = state.rawValue
    }
  }
  var reuse = [UInt8]()
  func claim(_ size: UInt64) -> Range<UInt64>? {
    lock.withLock {
      let range: Range<UInt64>
      if let retry = retries.popLast() {
        range = retry
      } else {
        let step = chunkSize(for: size)
        while next < size, !reuse.isEmpty, reuse[Int(next / step)] == 1 {
          next = min(size, next + step)
        }
        guard next < size else { return nil }
        let start = next
        next = min(next + (next >= tailStart ? tailStep : step), size)
        range = start..<next
      }
      mark(range, total: size, state: .active)
      return range
    }
  }
  func run(
    _ item: Entry, lanes: Int, activeLanes: [Int]? = nil, control: CopyControl?,
    body: (Int, Range<UInt64>) throws -> Void
  ) throws {
    let pool = activeLanes ?? Array(0..<lanes)
    let step = max(1, chunkSize(for: item.size))
    chunksTotal = item.size == 0 ? 0 : Int((item.size + step - 1) / step)
    // Smaller final claims limit idle time when one link is slower. A resume
    // bitmap uses fixed block indices, so keep its original boundaries intact.
    if pool.contains(1), pool.count > 1, reuse.isEmpty, step > tailStep {
      let full = item.size / step
      tailStart = (full - min(full, 2)) * step
      chunksTotal = Int(tailStart / step + (item.size - tailStart + tailStep - 1) / tailStep)
    }
    segments = [UInt8](repeating: SegmentState.empty.rawValue, count: CopyProgress.segmentCount)
    for (i, valid) in reuse.enumerated() where valid == 1 {
      let offset = UInt64(i) * step
      let end = min(offset + step, item.size)
      mark(offset..<end, total: item.size, state: .wifi)
      completed += end - offset
      chunksDone += 1
    }
    wifiBytes = completed
    control?.publish(item, completed, 0, wifiBytes: wifiBytes, segments: segments, force: true)
    while completed < item.size {
      try control?.checkpoint()
      let active = pool.filter { !dead.contains($0) }
      guard !active.isEmpty else { throw failure ?? CopyInterruption.disconnected }
      DispatchQueue.concurrentPerform(iterations: active.count) { i in
        let lane = active[i]
        while let range = claim(item.size) {
          do {
            try control?.checkpoint()
            try autoreleasepool { try body(lane, range) }
            lock.withLock {
              laneErrors[lane] = 0
              completed += UInt64(range.count)
              chunksDone += 1
              if lane == 1 {
                usbBytes += UInt64(range.count)
                mark(range, total: item.size, state: .usb)
              } else {
                wifiBytes += UInt64(range.count)
                mark(range, total: item.size, state: .wifi)
              }
              control?.publish(
                item, completed, ProcessInfo.processInfo.systemUptime - started, usbBytes: usbBytes,
                wifiBytes: wifiBytes, segments: segments)
            }
          } catch {
            lock.withLock {
              mark(range, total: item.size, state: .empty)
              retries.append(range)
              let count = (laneErrors[lane] ?? 0) + 1
              laneErrors[lane] = count
              let usbAvailable = pool.contains(1) && !dead.contains(1)
              // Mark USB dead immediately. When USB is healthy, also drop failed Wi-Fi lanes
              // immediately so dead sockets never re-claim retried chunks.
              if lane == 1 || usbAvailable || count >= 2 { dead.insert(lane) }
              if pool.contains(where: { $0 != 1 })
                && pool.allSatisfy({ $0 == 1 || dead.contains($0) })
              {
                allWiFiDead = true
              }
              failure = error
            }
            break
          }
        }
      }
      try control?.checkpoint()
    }
    let snapshot = lock.withLock { segments }
    control?.publish(
      item, completed, ProcessInfo.processInfo.systemUptime - started, usbBytes: usbBytes,
      wifiBytes: wifiBytes, segments: snapshot, force: true)
  }
}

extension Wireless {
  static func extraStreams(size: UInt64, hybrid: Bool, control: CopyControl?) -> Int {
    if !hybrid && control?.isFileWorker == true { return 0 }
    return size >= 256 << 20 ? 3 : size >= 64 << 20 ? 2 : size >= 16 << 20 ? 1 : 0
  }

  func copy(
    _ item: Entry, _ fd: Int32, _ remote: String, _ object: UInt32?, _ upload: Bool,
    _ control: CopyControl?, record: Recovery.File? = nil, partial: UInt64? = nil
  ) throws {
    var source = stat()
    let hasSource = upload && record != nil && fstat(fd, &source) == 0
    let work = Chunks()
    if let record, let partial {
      work.reuse = try reusable(record, fd, remote, upload, partial, control)
    }
    let count = object == nil ? 1 : 2
    let phase = upload ? "send" : "receive"
    // Scale parallel Wi-Fi TLS streams to keep high-bandwidth 5 GHz links saturated.
    let extraCount = Self.extraStreams(size: item.size, hybrid: usb.connected, control: control)
    let extras = (0..<extraCount).map { _ in Wire(wire.ip, wire.pin, wire.token) }
    defer { for extra in extras { extra.close() } }
    // Pre-connect all TLS sockets in parallel so Wi-Fi lanes start immediately.
    if !extras.isEmpty {
      DispatchQueue.concurrentPerform(iterations: extras.count + 1) { i in
        _ = try? (i == 0 ? wire : extras[i - 1]).start()
      }
    }
    var activeLanes = [0]
    if object != nil { activeLanes.append(1) }
    for i in 0..<extras.count { activeLanes.append(2 + i) }
    var editing = upload && object != nil
    var endEditOK = true
    defer { if editing, let id = object, let h = usb.handle { _ = LIBMTP_EndEditObject(h, id) } }
    // pread leaves the independent USB and Wi-Fi offsets untouched. For a
    // deferred upload, overlap the full source digest with copying. The phone
    // still reads the finished destination and we recheck the source version.
    func localDigest() throws -> String {
      var current = stat()
      if hasSource, let record, record.pending == nil, fstat(fd, &current) == 0,
        current.st_size == source.st_size,
        current.st_ctimespec.tv_sec == source.st_ctimespec.tv_sec,
        current.st_ctimespec.tv_nsec == source.st_ctimespec.tv_nsec
      {
        return record.hash
      }
      return try self.fileHash(item.size, control) { offset, n in
        var data = Data(count: n)
        guard data.withUnsafeMutableBytes({ pread(fd, $0.baseAddress!, n, Int64(offset)) }) == n
        else { throw Failure("Cannot verify local file.") }
        return data
      }
    }
    final class HashBox: @unchecked Sendable {
      var localResult: Result<String, Error>?
      var remoteResult: Result<String, Error>?
    }
    let box = HashBox()
    let group = DispatchGroup()
    func startLocalHash() {
      DispatchQueue.global(qos: .userInitiated).async(group: group) {
        box.localResult = Result { try localDigest() }
      }
    }
    let early = upload && record?.pending != nil
    if early { startLocalHash() }
    // On interruption, do not let the caller close or reuse fd during pread.
    defer { group.wait() }
    let wifiTimeout: Double = object != nil ? 12 : 30
    try work.run(item, lanes: activeLanes.count, activeLanes: activeLanes, control: control) {
      lane, range in
      let stream = lane >= 2 ? extras[lane - 2] : wire
      let offset = range.lowerBound
      let n = range.count
      if upload {
        var data = Data(count: n)
        guard data.withUnsafeMutableBytes({ pread(fd, $0.baseAddress!, n, Int64(offset)) }) == n
        else { throw Failure("Source file changed.") }
        if lane == 1, let id = object {
          try usb.writePart(id, offset, &data)
        } else {
          try stream.call(
            "write", remote, to: work.status(phase, count), offset: offset, data: data,
            timeout: wifiTimeout)
        }
      } else {
        let data: Data
        if lane == 1, let id = object {
          data = try usb.part(id, offset, n)
        } else {
          data = try stream.call(
            "read", remote, to: work.status(phase, count), offset: offset, count: n,
            timeout: wifiTimeout)
        }
        guard data.count == n,
          data.withUnsafeBytes({ pwrite(fd, $0.baseAddress!, n, Int64(offset)) }) == n
        else { throw Failure("Incomplete download. Check available space.") }
      }
    }
    if editing, let id = object, let h = usb.handle {
      endEditOK = LIBMTP_EndEditObject(h, id) == 0
      editing = false
    }
    try control?.checkpoint()
    let verifyMap = work.lock.withLock { work.segments }
    control?.update?(
      CopyProgress(
        name: item.name, fraction: 1, transferred: item.size, totalBytes: item.size,
        copied: control?.copied ?? 0, skipped: control?.skipped ?? 0,
        usbBytes: work.usbBytes, wifiBytes: work.wifiBytes,
        segments: verifyMap, verifying: true))

    let local: String
    let other: String
    if let id = object, usb.connected, work.allWiFiDead {
      // Wi-Fi already dropped on every lane; hash immediately over USB without waiting on TLS.
      alive = false
      guard endEditOK else { throw Failure("USB staging file could not be finalized.") }
      if !early { startLocalHash() }
      group.wait()
      local = try box.localResult!.get()
      other = try fileHash(item.size, control) { offset, n in try self.usb.part(id, offset, n) }
    } else {
      if !early { startLocalHash() }
      let verifyTimeout = max(30, Double(item.size) / 15e6)
      let verifyStatus = work.status("verify", count)
      group.enter()
      DispatchQueue.global(qos: .userInitiated).async {
        box.remoteResult = Result {
          String(
            decoding: try self.wire.call("hash", remote, to: verifyStatus, timeout: verifyTimeout),
            as: UTF8.self)
        }
        group.leave()
      }
      group.wait()

      local = try box.localResult!.get()
      do {
        other = try box.remoteResult!.get()
      } catch let error as WireError {
        guard let id = object, usb.connected else { throw error }
        alive = false
        guard endEditOK else { throw Failure("USB staging file could not be finalized.") }
        other = try fileHash(item.size, control) { offset, n in try self.usb.part(id, offset, n) }
      }
    }
    try control?.checkpoint()
    if upload { try record?.checkVersion(fd) }
    let deferred = upload && record?.pending != nil && record?.hash == ""
    guard other == local, deferred || record == nil || record?.hash == local else {
      throw Failure("Checksum mismatch. The new file was not published.")
    }
    lastUSB = work.usbBytes
    lastWiFi = work.wifiBytes
    if alive && item.size >= 2_097_152 {
      _ = try? wire.call("hello", to: work.status("done", count), timeout: 6)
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
