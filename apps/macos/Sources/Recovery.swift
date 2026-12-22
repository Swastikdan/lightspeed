import CryptoKit
import Foundation

// Only the desktop stores the journal. The partial itself is the durable record of
// completed blocks, including writes whose acknowledgement was lost.
struct Recovery: Codable, Identifiable {
  struct File: Codable {
    let id: UUID
    let url: URL
    let remote: String
    let size: UInt64
    let hash: String
    var folder: String { remote.split(separator: "/").dropLast().joined(separator: "/") }
    var name: String { String(remote.split(separator: "/").last ?? "") }
    var part: String { (folder.isEmpty ? "" : folder + "/") + "Lightspeed-\(id).part" }
    var temp: URL { url.deletingLastPathComponent().appendingPathComponent(".\(id).partial") }
  }
  let id: UUID
  let pin: String
  let upload: Bool
  let title: String
  let files: [File]
  var automatic = true
  var reason = "Waiting for phone"
  static let directory = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("Lightspeed/Transfers/v1")
  var path: URL { Self.directory.appendingPathComponent("\(id).lsresume") }
  func save() throws {
    try fm.createDirectory(
      at: Self.directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try JSONEncoder().encode(self).write(to: path, options: .atomic)
  }
  static func load() -> [Self] {
    let urls = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    return urls.filter { $0.pathExtension == "lsresume" }.compactMap {
      try? JSONDecoder().decode(Self.self, from: Data(contentsOf: $0))
    }
  }

  static func localHash(_ url: URL, _ gate: CopyControl) throws -> String {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw Failure("Cannot read " + url.lastPathComponent) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var statInfo = stat()
    guard fstat(fd, &statInfo) == 0, statInfo.st_mode & S_IFMT == S_IFREG else {
      throw Failure("Source changed.")
    }
    defer { try? file.close() }
    var sha = SHA256()
    while let data = try file.read(upToCount: 4 << 20), !data.isEmpty {
      try gate.checkpoint()
      sha.update(data: data)
    }
    return sha.finalize().map { String(format: "%02x", $0) }.joined()
  }

  static func prepare(
    _ inputs: [(URL, String, UInt64)], upload: Bool, title: String,
    link: Wireless, gate: CopyControl
  ) throws {
    guard link.trusted, link.alive, gate.journal == nil, !inputs.isEmpty,
      try link.supports("blocks1")
    else { return }
    let files = try inputs.enumerated().map { index, input in
      let (url, remote, size) = input
      try gate.checkpoint()
      if index.isMultiple(of: 50) || size >= 16 << 20 {
        gate.preparing?("Checking source · \(index + 1) of \(inputs.count)")
      }
      let hash = try upload ? localHash(url, gate) : link.remoteHash(remote, size)
      return File(id: UUID(), url: url, remote: remote, size: size, hash: hash)
    }
    let job = Self(id: UUID(), pin: link.wire.pin, upload: upload, title: title, files: files)
    try job.save()
    gate.recovery = job
  }

  func resume(_ link: Wireless, _ gate: CopyControl) throws {
    guard link.trusted, link.wire.pin == pin else { throw Failure("Reconnect the original phone.") }
    gate.recovery = self
    gate.preparing?("Checking saved progress…")
    let entries = files.map { file in
      DownloadFile(
        item: Entry(
          name: file.name, directory: false, size: file.size,
          id: link.identifier(file.remote), url: file.url), target: file.url)
    }
    let meter = files.count > 1 ? SelectionProgress(entries, title, gate, workers: 1) : nil
    var listings = [UInt32: [String: Entry]]()
    for (file, entry) in zip(files, entries) {
      try gate.checkpoint()
      let worker = meter?.worker(0) ?? gate
      let parent = file.folder.isEmpty ? UInt32.max : link.identifier(file.folder)
      if listings[parent] == nil {
        listings[parent] = Dictionary(
          try link.list(parent).map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
      }
      let remote = listings[parent]?[file.name]
      let sourceOK =
        upload
        ? (try local(file.url).size == file.size)
        : (remote?.size == file.size && remote?.directory == false)
      guard sourceOK,
        try (upload ? Self.localHash(file.url, gate) : link.remoteHash(file.remote, file.size))
          == file.hash
      else { throw Failure("Source changed: \(file.name). Start a new transfer.") }
      let exists = upload ? remote != nil : fm.fileExists(atPath: file.url.path)
      if exists {
        let matches =
          upload
          ? (remote?.directory == false && remote?.size == file.size)
          : (try local(file.url).size == file.size)
        guard matches,
          try (upload ? link.remoteHash(file.remote, file.size) : Self.localHash(file.url, gate))
            == file.hash
        else { throw Failure("Destination changed: \(file.name). Choose another name.") }
      } else if upload {
        try link.send(
          entry.item, parent, control: worker,
          existing: listings[parent]?["Lightspeed-\(file.id).part"])
      } else {
        try link.receive(
          entry.item, file.temp, control: worker, reopening: fm.fileExists(atPath: file.temp.path))
        try entry.publish(file.temp)
        link.reportSent(entry.item)
      }
      gate.copied += 1
      let usb = exists ? 0 : link.lastUSB
      meter?.finish(0, files: 1, usb: usb, wifi: file.size - usb)
    }
  }
}

extension Wireless {
  func remoteHash(_ path: String, _ size: UInt64) throws -> String {
    String(
      decoding: try wire.call("hash", path, timeout: max(30, Double(size) / 15e6)), as: UTF8.self)
  }
  func reusable(
    _ file: Recovery.File, _ fd: Int32, _ remote: String, _ upload: Bool,
    _ partial: UInt64, _ control: CopyControl?
  ) throws -> [UInt8] {
    let size = file.size
    guard partial <= size else { throw Failure("Partial file is larger than the source.") }
    if partial == 0 { return [] }
    let block = ls_block_size(size)
    // The phone and Mac can read independently. Always join before returning,
    // even on cancellation, so the next request owns the wire exclusively.
    final class Manifest: @unchecked Sendable {
      var result: Result<Data, Error>?
    }
    let manifest = Manifest()
    let group = DispatchGroup()
    DispatchQueue.global(qos: .userInitiated).async(group: group) { [wire] in
      manifest.result = Result {
        try wire.call("blocks1", remote, count: Int(block), timeout: max(30, Double(size) / 15e6))
      }
    }
    defer { group.wait() }
    let length = upload ? size : partial
    var local = Data()
    var offset: UInt64 = 0
    while offset < length {
      try control?.checkpoint()
      let n = Int(min(block, length - offset))
      var bytes = Data(count: n)
      guard bytes.withUnsafeMutableBytes({ pread(fd, $0.baseAddress!, n, Int64(offset)) }) == n
      else { throw Failure("Cannot read saved transfer.") }
      local.append(contentsOf: SHA256.hash(data: bytes))
      offset += UInt64(n)
    }
    group.wait()
    let hashes = try manifest.result!.get()
    return try Self.plan(size, partial, upload ? local : hashes, upload ? hashes : local)
  }
  static func plan(_ size: UInt64, _ partial: UInt64, _ source: Data, _ saved: Data) throws
    -> [UInt8]
  {
    var mask = [UInt8](repeating: 0, count: source.count / 32)
    let count = mask.count
    let status = source.withUnsafeBytes { a in
      saved.withUnsafeBytes { b in
        ls_plan(
          size, partial, a.bindMemory(to: UInt8.self).baseAddress, a.count,
          b.bindMemory(to: UInt8.self).baseAddress, b.count, &mask, count)
      }
    }
    guard status == 0 else { throw Failure("Invalid block manifest. Check both files.") }
    return mask
  }
}
