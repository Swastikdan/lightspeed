import Foundation

// Each reader owns its context. No file contents are retained across the bridge.
final class TransferDigest {
  private let context = ls_hash_new()!
  deinit { ls_hash_free(context) }

  func append(_ bytes: UnsafeRawBufferPointer) {
    ls_hash_update(context, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
  }

  func finishBlock() -> [UInt8] {
    var output = [UInt8](repeating: 0, count: 32)
    ls_hash_finish(context, &output)
    return output
  }
}

// Only the desktop stores the journal. The partial itself is the durable record of
// completed blocks, including writes whose acknowledgement was lost.
struct Recovery: Codable, Identifiable {
  // Before the first byte, record the exact source version without reading its
  // contents. Only large, fresh uploads may defer their digest until verification.
  struct SourceVersion: Codable, Equatable {
    let device: Int32
    let inode: UInt64
    let size: Int64
    let modified, changed: [Int]

    init(_ info: stat) {
      device = info.st_dev
      inode = info.st_ino
      size = info.st_size
      modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
      changed = [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
    }

    init(_ url: URL, size: UInt64) throws {
      var info = stat()
      guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == size
      else { throw Failure("Source changed: " + url.lastPathComponent) }
      self.init(info)
    }
  }

  struct File: Codable {
    let id: UUID
    let url: URL
    let remote: String
    let size: UInt64
    var hash: String
    var pending: SourceVersion? = nil

    func checkVersion(_ fd: Int32) throws {
      guard let pending else { return }
      var info = stat()
      guard fstat(fd, &info) == 0, SourceVersion(info) == pending else {
        throw Failure("Source changed: " + name)
      }
    }
    var folder: String { remote.split(separator: "/").dropLast().joined(separator: "/") }
    var name: String { String(remote.split(separator: "/").last ?? "") }
    var part: String { (folder.isEmpty ? "" : folder + "/") + "Lightspeed-\(id).part" }
    var temp: URL { url.deletingLastPathComponent().appendingPathComponent(".\(id).partial") }
  }
  let id: UUID
  let pin: String
  let upload: Bool
  let title: String
  var files: [File]
  var automatic = true
  var reason = "Waiting for phone"
  static let directory = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("Lightspeed/Transfers/v1")
  var path: URL { Self.directory.appendingPathComponent("\(id).lsresume") }
  func save() throws {
    try fm.createDirectory(
      at: Self.directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let encoded = try JSONEncoder().encode(self)
    let saved = encoded.withUnsafeBytes { bytes in
      ls_save_job(path.path, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
    }
    guard saved != 0 else { throw Failure("Couldn’t save transfer progress.") }
  }
  static func load() -> [Self] {
    let urls = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    return urls.filter { $0.pathExtension == "lsresume" }.compactMap {
      try? JSONDecoder().decode(Self.self, from: Data(contentsOf: $0))
    }
  }

  static func localHash(_ url: URL, _ gate: CopyControl) throws -> String {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw Failure("Can’t read " + url.lastPathComponent) }
    defer { Darwin.close(fd) }
    var statInfo = stat()
    guard fstat(fd, &statInfo) == 0, statInfo.st_mode & S_IFMT == S_IFREG else {
      throw Failure("Source changed.")
    }
    let sha = TransferDigest()
    var buffer = Data(count: Int(min(max(1, statInfo.st_size), 1 << 20)))
    try buffer.withUnsafeMutableBytes { bytes in
      while true {
        try gate.checkpoint()
        let n = Darwin.read(fd, bytes.baseAddress, bytes.count)
        if n < 0 && errno == EINTR { continue }
        guard n >= 0 else { throw Failure("Can’t read " + url.lastPathComponent) }
        if n == 0 { break }
        sha.append(UnsafeRawBufferPointer(rebasing: bytes[..<n]))
      }
    }
    return hexString(sha.finishBlock())
  }

  static func prepare(
    _ inputs: [(URL, String, UInt64)], upload: Bool, title: String,
    link: Wireless, gate: CopyControl
  ) throws {
    guard link.trusted, link.alive, gate.journal == nil, !inputs.isEmpty,
      try link.supports("blocks1")
    else { return }
    // Downloads keep an empty digest. Every copy is checked against the phone when it
    // finishes, and resume() reads the digest again before reusing a partial. Asking for
    // it here as well made the phone read the whole selection before the first byte moved.
    var files = try inputs.map { url, remote, size in
      File(
        id: UUID(), url: url, remote: remote, size: size, hash: "",
        pending: upload && size >= 2 << 20 ? try SourceVersion(url, size: size) : nil)
    }
    let small = upload ? files.indices.filter { files[$0].pending == nil } : []
    if !small.isEmpty {
      gate.preparing?("Checking \(small.count) \(small.count == 1 ? "file" : "files")…")
      let hashes = try concurrentMap(small) { try localHash(files[$0].url, gate) }
      for (index, hash) in zip(small, hashes) { files[index].hash = hash }
    }
    let job = Self(id: UUID(), pin: link.wire.pin, upload: upload, title: title, files: files)
    try job.save()
    gate.recovery = job
  }

  // Read each destination folder once. An interrupted folder copy can hold thousands of
  // files, and most of its subfolders may never have been created on the phone.
  func removePartials(_ link: Wireless, _ gate: CopyControl) throws {
    gate.preparing?("Removing partial files…")
    let groups = Dictionary(grouping: files, by: \.folder)
    var missing = Set<String>()
    for folder in groups.keys.sorted() {
      try gate.checkpoint()
      var parent = folder[...]
      while let slash = parent.lastIndex(of: "/"), !missing.contains(String(parent)) {
        parent = parent[..<slash]
      }
      if missing.contains(String(parent)) { continue }
      let names = Set(groups[folder]!.map { "Lightspeed-\($0.id).part" })
      let entries: [Entry]
      do {
        entries = try link.list(folder.isEmpty ? .max : link.identifier(folder))
      } catch let error as Failure
        where error.localizedDescription == "Cannot read this folder."
      {
        missing.insert(folder)
        continue
      }
      for entry in entries where !entry.directory && names.contains(entry.name) {
        try gate.checkpoint()
        try link.remove(entry.id)
      }
    }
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
    for (index, entry) in entries.enumerated() {
      var file = files[index]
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
      guard sourceOK else { throw Failure("Source changed: " + file.name) }
      let digest =
        try upload ? Self.localHash(file.url, gate) : link.remoteHash(file.remote, file.size, gate)
      if let pending = file.pending {
        guard upload, file.hash.isEmpty, try SourceVersion(file.url, size: file.size) == pending
        else { throw Failure("Source changed: " + file.name) }
        file.hash = digest
        file.pending = nil
        gate.recovery?.files[index] = file
        try gate.recovery?.save()
      } else if !upload && file.hash.isEmpty {
        file.hash = digest
        gate.recovery?.files[index] = file
      } else if digest != file.hash {
        throw Failure("Source changed: " + file.name)
      }
      let exists = upload ? remote != nil : fm.fileExists(atPath: file.url.path)
      if exists {
        let matches =
          upload
          ? (remote?.directory == false && remote?.size == file.size)
          : (try local(file.url).size == file.size)
        guard matches,
          try
            (upload
            ? link.remoteHash(file.remote, file.size, gate) : Self.localHash(file.url, gate))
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
  func remoteHash(_ path: String, _ size: UInt64, _ gate: CopyControl) throws -> String {
    try gate.interrupting({ [wire] in wire.close() }) {
      String(
        decoding: try wire.call("hash", path, timeout: max(30, Double(size) / 15e6)),
        as: UTF8.self)
    }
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
    let digest = TransferDigest()
    var local = Data()
    var bytes = Data(count: Int(min(block, length)))
    var offset: UInt64 = 0
    while offset < length {
      try control?.checkpoint()
      let n = Int(min(block, length - offset))
      guard bytes.withUnsafeMutableBytes({ pread(fd, $0.baseAddress!, n, Int64(offset)) }) == n
      else { throw Failure("Can’t read saved transfer.") }
      bytes.withUnsafeBytes { digest.append(UnsafeRawBufferPointer(rebasing: $0[..<n])) }
      local.append(contentsOf: digest.finishBlock())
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
