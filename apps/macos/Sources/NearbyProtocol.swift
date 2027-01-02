import CryptoKit
import Foundation
import Network

private struct NearbyHello: Codable {
  let Name: String
  let Count: Int
  let Bytes: Int64
  let Pair: Bool
}

private struct NearbyReply: Codable {
  let State: String
  var Offset: Int64 = 0
  var Hash = ""
}

extension NearbyChannel {
  fileprivate func response() throws -> NearbyReply {
    let reply = try receive(NearbyReply.self)
    switch reply.State {
    case "readonly": throw NearbyFailure("Receiver is in read-only mode")
    case "deny": throw NearbyFailure("Declined. Retry when both devices are ready.")
    case "error":
      throw NearbyFailure("Receiver could not save files. Check permissions and free space.")
    default: return reply
    }
  }
}

extension NearbyService {
  func transmit(_ job: NearbyJob, peer: NearbyDevice, channel: NearbyChannel) throws {
    let (id, code) = try channel.handshake()
    guard id == job.Target.ID, peer.ID == id, job.Sources.count == job.Offer.Files.count else {
      throw NearbyFailure("Device identity or selection changed")
    }
    let total = try job.Offer.validate()
    let known = state.sync { devices[id]?.Known == true }
    try channel.send(NearbyHello(Name: name, Count: job.Sources.count, Bytes: total, Pair: !known))
    let mode = try channel.response().State
    guard mode == "known" || mode == "pair" else {
      throw NearbyFailure("Unexpected pairing response")
    }
    if !known || mode == "pair" {
      guard
        approve("Send to \(peer.displayName)? Compare \(code) on both devices before accepting.")
      else { throw NearbyFailure("Pairing cancelled") }
    }
    guard try channel.response().State == "ready" else {
      throw NearbyFailure("Receiver unavailable")
    }
    try channel.send(job.Offer)
    var remembered = known
    let meter = NearbyMeter(total)
    for (index, file) in job.Offer.Files.enumerated() where !file.Directory {
      let reply = try channel.response()
      if reply.State == "complete" { remember(peer); return }
      guard reply.State == "offset", (0...file.Size).contains(reply.Offset) else {
        throw NearbyFailure("Invalid resume offset")
      }
      if !remembered { remember(peer); remembered = true }
      try sendFile(file, path: job.Sources[index], reply: reply, channel: channel, meter: meter)
    }
    if total >= 2 << 20 { status("Waiting for confirmation from " + peer.displayName) }
    guard try channel.response().State == "complete" else {
      throw NearbyFailure("Delivery not confirmed")
    }
    if !remembered { remember(peer) }
  }

  private func sendFile(
    _ file: NearbyEntry, path: String, reply: NearbyReply, channel: NearbyChannel,
    meter: NearbyMeter
  ) throws {
    let input = try NearbyDisk.source(path)
    defer { try? input.close() }
    let changed = NearbyFailure("Source changed: " + file.Path)
    var offset = reply.Offset
    var hash = SHA256()
    if file.Size <= NearbyChannel.small && offset == 0 {
      // Check and send the same bytes, with the header and contents in one write.
      let size = Int(file.Size)
      let data = try input.read(upToCount: size + 1) ?? Data()
      hash.update(data: data)
      guard data.count == size, hexString(hash.finalize()) == file.Hash else { throw changed }
      try channel.write(channel.frame(NearbyReply(State: "data")) + data)
      meter.add(file.Size)
      report(meter, file, sending: true)
      return
    }
    if offset > 0 {
      try input.hashBytes(offset, into: &hash)
      if hexString(hash.finalize()) != reply.Hash { offset = 0 }
    }
    try input.hashBytes(file.Size - reply.Offset, into: &hash)
    guard hexString(hash.finalize()) == file.Hash, try input.seekToEnd() == UInt64(file.Size)
    else { throw changed }
    try input.seek(toOffset: UInt64(offset))
    try channel.send(NearbyReply(State: "data", Offset: offset))
    try copy(file, offset: offset, meter: meter, sending: true) { count in
      guard let data = try input.read(upToCount: count), data.count == count else {
        throw NearbyFailure("File changed during transfer")
      }
      try channel.write(data)
    }
  }

  private func copy(
    _ file: NearbyEntry, offset: Int64, meter: NearbyMeter, sending: Bool,
    part: (Int) throws -> Void
  ) throws {
    var position = offset
    meter.add(offset)
    while position < file.Size {
      let count = min(256 << 10, Int(file.Size - position))
      try autoreleasepool { try part(count) }
      position += Int64(count)
      meter.add(Int64(count))
      report(meter, file, sending: sending)
    }
  }

  private func report(_ meter: NearbyMeter, _ file: NearbyEntry, sending: Bool) {
    guard let fraction = meter.due() else { return }
    emit(.status((sending ? "Sending · " : "Receiving · ") + file.Path, fraction))
  }

  func receive(_ channel: NearbyChannel, ip: String) throws {
    let (id, code) = try channel.handshake()
    let hello = try channel.receive(NearbyHello.self, limit: 2048)
    guard (1...50000).contains(hello.Count), hello.Bytes >= 0 else {
      throw NearbyFailure("Invalid selection")
    }
    if ProcessInfo.processInfo.environment["LIGHTSPEED_READ_ONLY"] == "1" {
      try channel.send(NearbyReply(State: "readonly")); return
    }
    let saved = state.sync { devices[id] }
    let known = saved?.Known == true
    let peer = NearbyDevice(
      ID: id, Name: known ? saved?.Name ?? "" : Self.label(hello.Name), IP: ip, Online: true,
      Known: true)
    let pair = !known || hello.Pair
    try channel.send(NearbyReply(State: pair ? "pair" : "known"))
    if pair && !approve("Pair with \(peer.displayName)? Compare \(code) on both devices.") {
      try channel.send(NearbyReply(State: "deny")); return
    }
    try channel.send(NearbyReply(State: "ready"))
    let offer = try channel.receive(NearbyOffer.self, limit: 16 << 20)
    let total = try offer.validate()
    guard total == hello.Bytes, hello.Count == offer.Files.count else {
      throw NearbyFailure("Selection changed")
    }
    let key = try offer.receipt(id)
    let receipt = key + ".receipt"
    let existing = try? load(String.self, receipt)
    // Forget removes pending approvals along with the device’s other grants.
    let approval = key + ".grant"
    let folder: String
    if let rule = offer.Sync {
      // Both identifiers have been validated before crossing the fixed-size ABI.
      let prefix = ls_sync_key(Array(id.utf8), Array(rule.utf8))
      folder = String(format: "Lightspeed-Sync-%016llx", prefix)
    } else {
      folder = "Lightspeed-" + key.prefix(16)
    }
    if existing == "complete" { try channel.send(NearbyReply(State: "complete")); return }
    // Only the identity authenticated by this TLS channel may use a local grant.
    // Do not turn an automatic decision into a lasting manual receipt on retry.
    let automatic =
      !pair
      && state.sync {
        !hidden && devices[id]?.Known == true && automaticReceivers.contains(id)
      }
    if offer.Sync != nil {
      let grant = folder + ".grant"
      if !known || (try? load(String.self, grant)) != id {
        guard
          approve(
            "Allow ongoing one-way sync from \(peer.displayName) into Downloads/\(folder)? Future changes arrive automatically. Forget this device to revoke."
          )
        else {
          try channel.send(NearbyReply(State: "deny")); return
        }
        try store(id, grant)
      }
    } else if !automatic && (!known || (try? load(String.self, approval)) != id) {
      guard
        approve(
          "Receive \(hello.Count) \(hello.Count == 1 ? "item" : "items") (\(formatBytes(UInt64(total)))) from \(peer.displayName) in Downloads? First item: \(Self.label(offer.Files[0].Path))"
        )
      else {
        try channel.send(NearbyReply(State: "deny")); return
      }
      try store(id, approval)
    }
    remember(peer)
    do {
      let root = try NearbyDisk.downloads(downloads)
      let stage = ".lightspeed-" + key + ".partial"
      if offer.Sync == nil, try root.exists(folder) {
        try root.directory(folder, create: false).verify(offer)
      } else {
        let scratch = try root.directory(stage)
        try receiveFiles(offer.Files, into: scratch, channel: channel, total: total)
        if total >= 2 << 20 { status("Verifying received files…") }
        try root.publish(offer, stage: stage, folder: folder)
      }
      try store("complete", receipt)
      if offer.Sync == nil { try? fm.removeItem(at: path(approval)) }
    } catch {
      if !(error is Failure) { try? channel.send(NearbyReply(State: "error")) }
      throw error
    }
    try channel.send(NearbyReply(State: "complete"))
    status("Received from \(peer.displayName) in Downloads/\(folder)")
  }

  // The sender answers one resume offset at a time and ignores any that arrive early.
  // Announcing a run of small files together removes a network round trip per file and
  // stays compatible with every earlier sender.
  private func receiveFiles(
    _ entries: [NearbyEntry], into root: NearbyDisk, channel: NearbyChannel, total: Int64
  ) throws {
    let meter = NearbyMeter(total)
    let cursor = NearbyDisk.Cursor(root, create: true)
    var files = [NearbyEntry]()
    for entry in entries {
      if entry.Directory { _ = try root.directory(entry.Path) } else { files.append(entry) }
    }
    let flush = NearbyFlush()
    defer { flush.group.wait() }
    var announced = ArraySlice<(file: NearbyEntry, offset: Int64)>()
    var next = 0
    while !announced.isEmpty || next < files.count {
      if announced.isEmpty {
        var frames = Data()
        repeat {
          let (dir, name) = try cursor.parent(files[next].Path)
          let output = try dir.file(name, write: true)
          defer { try? output.close() }
          let length = try output.seekToEnd()
          let offset = length > UInt64(files[next].Size) ? 0 : Int64(length)
          try output.seek(toOffset: 0)
          frames += try channel.frame(
            NearbyReply(State: "offset", Offset: offset, Hash: try output.checksum(offset)))
          announced.append((files[next], offset))
          next += 1
        } while next < files.count && announced.count < 64
          && files[next - 1].Size <= NearbyChannel.small && files[next].Size <= NearbyChannel.small
        try channel.write(frames)
      }
      let (file, offset) = announced.removeFirst()
      var left: Int64?
      do {
        let (dir, name) = try cursor.parent(file.Path)
        let output = try dir.file(name, write: true)
        let reply = try channel.receive(NearbyReply.self, limit: 2048)
        guard reply.State == "data", reply.Offset == 0 || reply.Offset == offset else {
          throw Failure("Invalid resume request")
        }
        left = file.Size - reply.Offset
        try output.truncate(atOffset: UInt64(reply.Offset))
        try output.seek(toOffset: UInt64(reply.Offset))
        try copy(file, offset: reply.Offset, meter: meter, sending: false) { count in
          let data = try channel.read(count)
          left = left.map { $0 - Int64(count) }
          try output.write(contentsOf: data)
        }
        try flush.close(output)
      } catch {
        // The sender only reads our error after it has sent what we already announced.
        if !(error is Failure), file.Size <= NearbyChannel.small {
          try? drain(file, left, announced, channel)
        }
        throw error
      }
    }
    flush.group.wait()
    if let failure = flush.failure { throw failure }
  }

  private func drain(
    _ file: NearbyEntry, _ left: Int64?, _ rest: ArraySlice<(file: NearbyEntry, offset: Int64)>,
    _ channel: NearbyChannel
  ) throws {
    func skip(_ size: Int64) throws { if size > 0 { _ = try channel.read(Int(size)) } }
    func answer(_ entry: NearbyEntry) throws {
      let reply = try channel.receive(NearbyReply.self, limit: 2048)
      guard reply.State == "data", (0...entry.Size).contains(reply.Offset) else {
        throw Failure("Invalid resume request")
      }
      try skip(entry.Size - reply.Offset)
    }
    if let left { try skip(left) } else { try answer(file) }
    for (entry, _) in rest { try answer(entry) }
  }
}

// Progress for one selection. Small files share the same update limit as large ones.
final class NearbyMeter {
  private let total: Int64
  private var done: Int64 = 0
  private var last = 0.0
  init(_ total: Int64) { self.total = total }
  func add(_ count: Int64) { done += count }
  func due() -> Double? {
    let now = ProcessInfo.processInfo.systemUptime
    guard now - last >= 0.15 || done == total else { return nil }
    last = now
    return Double(done) / Double(max(1, total))
  }
}

// Commits received files to disk off the network thread. The receiver waits for all of
// them before verifying, so nothing is published or acknowledged early.
private final class NearbyFlush: @unchecked Sendable {
  let group = DispatchGroup()
  private let queue = DispatchQueue(
    label: "Lightspeed.Nearby.flush", qos: .userInitiated, attributes: .concurrent)
  private let slots = DispatchSemaphore(value: 8)
  private let lock = NSLock()
  private var error: Error?
  var failure: Error? { lock.withLock { error } }
  func close(_ file: FileHandle) throws {
    if let failure { throw failure }
    slots.wait()
    queue.async(group: group) { [self] in
      defer { slots.signal() }
      do {
        try file.synchronize()
        try file.close()
      } catch { lock.withLock { self.error = error } }
    }
  }
}
