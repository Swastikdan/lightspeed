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
    var done: Int64 = 0
    for (index, file) in job.Offer.Files.enumerated() where !file.Directory {
      let reply = try channel.response()
      if reply.State == "complete" { remember(peer); return }
      guard reply.State == "offset", (0...file.Size).contains(reply.Offset) else {
        throw NearbyFailure("Invalid resume offset")
      }
      if !remembered { remember(peer); remembered = true }
      try sendFile(
        file, path: job.Sources[index], reply: reply, channel: channel, done: done, total: total)
      done += file.Size
    }
    if total >= 2 << 20 { status("Waiting for confirmation from " + peer.displayName) }
    guard try channel.response().State == "complete" else {
      throw NearbyFailure("Delivery not confirmed")
    }
    if !remembered { remember(peer) }
  }

  private func sendFile(
    _ file: NearbyEntry, path: String, reply: NearbyReply, channel: NearbyChannel, done: Int64,
    total: Int64
  ) throws {
    let input = try NearbyDisk.source(path)
    defer { try? input.close() }
    var offset = reply.Offset
    var hash = SHA256()
    if offset > 0 {
      try input.hashBytes(offset, into: &hash)
      if hash.finalize().map({ String(format: "%02x", $0) }).joined() != reply.Hash { offset = 0 }
    }
    try input.hashBytes(file.Size - reply.Offset, into: &hash)
    guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == file.Hash,
      try input.seekToEnd() == UInt64(file.Size)
    else { throw NearbyFailure("Source changed: " + file.Path) }
    try input.seek(toOffset: UInt64(offset))
    try channel.send(NearbyReply(State: "data", Offset: offset))
    try copy(file, offset: offset, done: done, total: total, sending: true) { count in
      guard let data = try input.read(upToCount: count), data.count == count else {
        throw NearbyFailure("File changed during transfer")
      }
      try channel.write(data)
    }
  }

  private func copy(
    _ file: NearbyEntry, offset: Int64, done: Int64, total: Int64, sending: Bool,
    part: (Int) throws -> Void
  ) throws {
    var position = offset
    var last = 0.0
    while position < file.Size {
      let count = min(256 << 10, Int(file.Size - position))
      try autoreleasepool { try part(count) }
      position += Int64(count)
      let now = ProcessInfo.processInfo.systemUptime
      if now - last >= 0.15 || done + position == total {
        emit(
          .status(
            (sending ? "Sending · " : "Receiving · ") + file.Path,
            Double(done + position) / Double(max(1, total))))
        last = now
      }
    }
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
    let automatic = !pair && state.sync {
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
          "Receive \(hello.Count) items (\(formatBytes(UInt64(total)))) from \(peer.displayName) in Downloads? First item: \(Self.label(offer.Files[0].Path))"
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
        var done: Int64 = 0
        for file in offer.Files {
          if file.Directory { _ = try scratch.directory(file.Path); continue }
          try receiveFile(file, root: scratch, channel: channel, done: done, total: total)
          done += file.Size
        }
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

  private func receiveFile(
    _ file: NearbyEntry, root: NearbyDisk, channel: NearbyChannel, done: Int64, total: Int64
  ) throws {
    let (dir, name) = try root.parent(file.Path)
    let output = try dir.file(name, write: true)
    defer { try? output.close() }
    let length = try output.seekToEnd()
    let offset: Int64 = length > UInt64(file.Size) ? 0 : Int64(length)
    try output.seek(toOffset: 0)
    try channel.send(
      NearbyReply(State: "offset", Offset: offset, Hash: try output.checksum(offset)))
    let reply = try channel.receive(NearbyReply.self, limit: 2048)
    guard reply.State == "data", reply.Offset == 0 || reply.Offset == offset else {
      throw NearbyFailure("Invalid resume request")
    }
    try output.truncate(atOffset: UInt64(reply.Offset))
    try output.seek(toOffset: UInt64(reply.Offset))
    try copy(file, offset: reply.Offset, done: done, total: total, sending: false) { count in
      try output.write(contentsOf: channel.read(count))
    }
    try output.synchronize()
  }
}
