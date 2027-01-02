import CryptoKit
import Foundation

func validNearbyID(_ value: String) -> Bool {
  value.utf8.count == 64
    && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}

struct NearbyEntry: Codable, Equatable {
  let Path, Hash: String
  let Size: Int64
  let Directory: Bool
}

struct NearbyOffer: Codable {
  var Sync: String?
  let ID: String
  var Files: [NearbyEntry]

  // Normalize only the validation snapshot for macOS filename equivalence.
  // Wire paths and receipt keys must remain byte-for-byte unchanged.
  private func snapshot() throws -> Data {
    guard Sync.map(validNearbyID) ?? true else { throw NearbyFailure("Invalid sync identifier") }
    var copy = self
    copy.Files = Files.map { entry in
      NearbyEntry(
        Path: entry.Path.precomposedStringWithCanonicalMapping, Hash: entry.Hash,
        Size: entry.Size, Directory: entry.Directory)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    return try encoder.encode(copy)
  }

  func validate() throws -> Int64 {
    let total = try snapshot().withUnsafeBytes { bytes in
      ls_nearby_plan(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, nil, 0, nil, 0)
    }
    guard total >= 0 else { throw NearbyFailure("Invalid or conflicting file selection") }
    return total
  }

  func changes(since delivered: [String: NearbyEntry]) throws -> [UInt8] {
    var previous = [String: NearbyEntry]()
    for entry in Files {
      if let old = delivered[entry.Path] {
        let path = old.Path.precomposedStringWithCanonicalMapping
        previous[path] = NearbyEntry(
          Path: path, Hash: old.Hash, Size: old.Size, Directory: old.Directory)
      }
    }
    let prior = try JSONEncoder().encode(previous)
    let count = Files.count
    var mask = [UInt8](repeating: 0, count: count)
    let total = try snapshot().withUnsafeBytes { bytes in
      prior.withUnsafeBytes { history in
        ls_nearby_plan(
          bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
          history.bindMemory(to: UInt8.self).baseAddress, history.count, &mask, count)
      }
    }
    guard total >= 0 else { throw NearbyFailure("Invalid sync selection") }
    return mask
  }

  // The original Go receiver keyed receipts by the exact encoding/json field order.
  func receipt(_ sender: String) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    let json = try encoder.encode(self)
    let peer = Array(sender.utf8)
    guard peer.count == 64 else { throw NearbyFailure("Invalid sender") }
    var output = [UInt8](repeating: 0, count: 64)
    let ok = json.withUnsafeBytes { bytes in
      ls_receipt(peer, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &output)
    }
    guard ok != 0 else { throw NearbyFailure("Invalid receipt metadata") }
    return String(decoding: output, as: UTF8.self)
  }
}

struct NearbyJob: Codable {
  let Target: NearbyDevice
  var Offer: NearbyOffer
  var Sources: [String]
  var Hold = ""

  static func prepare(_ urls: [URL], for peer: NearbyDevice, rule: NearbyRule? = nil) throws
    -> NearbyJob?
  {
    var job = NearbyJob(
      Target: peer,
      Offer: NearbyOffer(Sync: rule?.ID, ID: nearbyHash(Data(UUID().uuidString.utf8)), Files: []),
      Sources: [])
    // List everything first so an oversized selection fails before any file is read.
    var found = [(item: Entry, path: String, source: String)]()
    func visit(_ item: Entry, _ path: String, _ source: String) throws {
      guard found.count < 50000, path.utf8.count <= 4096 else {
        throw NearbyFailure("Selection too large")
      }
      found.append((item, path, source))
      guard item.directory else { return }
      let folder = URL(fileURLWithPath: source, isDirectory: true)
      for child in try contents(folder, hidden: true).sorted(by: { $0.name < $1.name }) {
        try visit(child, path + "/" + child.name, source + "/" + child.name)
      }
    }
    for url in urls { try visit(local(url), url.lastPathComponent, url.path) }
    if found.isEmpty { return nil }
    job.Sources = found.map(\.source)
    job.Offer.Files = try concurrentMap(found) { item, path, source in
      NearbyEntry(
        Path: path,
        Hash: item.directory ? "" : try NearbyDisk.source(source).checksum(Int64(item.size)),
        Size: item.directory ? 0 : Int64(item.size), Directory: item.directory)
    }
    if let rule {
      let mask = try job.Offer.changes(since: rule.Delivered)
      let indices = mask.indices.filter { mask[$0] != 0 }
      if indices.isEmpty { return nil }
      job.Offer.Files = indices.map { job.Offer.Files[$0] }
      job.Sources = indices.map { job.Sources[$0] }
    } else {
      _ = try job.Offer.validate()
    }
    return job
  }
}

struct NearbyRule: Codable {
  let ID, PeerID, Folder: String
  var Delivered: [String: NearbyEntry] = [:]
  var Pending = ""
}

extension FileHandle {
  func hashBytes(_ length: Int64, into hash: inout SHA256) throws {
    guard length > 0 else { return }
    var left = length
    var buffer = Data(count: min(Int(length), 1 << 20))
    try buffer.withUnsafeMutableBytes { bytes in
      while left > 0 {
        let n = Darwin.read(fileDescriptor, bytes.baseAddress, min(Int(left), bytes.count))
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw NearbyFailure("Source changed while reading") }
        hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: bytes[..<n]))
        left -= Int64(n)
      }
    }
  }
  func checksum(_ size: Int64) throws -> String {
    var hash = SHA256()
    try hashBytes(size, into: &hash)
    return hexString(hash.finalize())
  }
}

// Keep every receiver operation relative to an open directory descriptor. A
// symlink in Downloads must never redirect a resumed write or a sync rename.
final class NearbyDisk {
  let fd: Int32
  private init(fd: Int32) { self.fd = fd }
  deinit { close(fd) }
  static func downloads(_ url: URL) throws -> NearbyDisk {
    try fm.createDirectory(at: url, withIntermediateDirectories: true)
    let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else { throw POSIXError(.EACCES) }
    return NearbyDisk(fd: fd)
  }

  func directory(_ path: String, create: Bool = true) throws -> NearbyDisk {
    var dir = self
    for part in path.split(separator: "/") {
      let name = String(part)
      if create && mkdirat(dir.fd, name, 0o700) != 0 && errno != EEXIST {
        throw POSIXError(.EACCES)
      }
      let next = openat(dir.fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard next >= 0 else { throw NearbyFailure("Unsafe or unavailable folder: " + name) }
      dir = NearbyDisk(fd: next)
    }
    return dir
  }

  func parent(_ path: String, create: Bool = true) throws -> (NearbyDisk, String) {
    let parts = path.split(separator: "/")
    guard let name = parts.last else { throw NearbyFailure("Invalid path") }
    return (try directory(parts.dropLast().joined(separator: "/"), create: create), String(name))
  }

  func exists(_ name: String) throws -> Bool {
    var info = stat()
    if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return true }
    guard errno == ENOENT else { throw POSIXError(.EACCES) }
    return false
  }

  static func source(_ path: String) throws -> FileHandle {
    let file = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    return try regular(file, singleLink: false)
  }
  private static func regular(_ file: Int32, singleLink: Bool) throws -> FileHandle {
    var info = stat()
    guard file >= 0, fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      !singleLink || info.st_nlink == 1
    else {
      if file >= 0 { close(file) }
      throw NearbyFailure("File unavailable or unsafe")
    }
    return FileHandle(fileDescriptor: file, closeOnDealloc: true)
  }
  func file(_ name: String, write: Bool = false) throws -> FileHandle {
    let flags = (write ? O_RDWR | O_CREAT : O_RDONLY) | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
    return try Self.regular(openat(fd, name, flags, 0o600), singleLink: true)
  }
  func move(_ name: String, to dir: NearbyDisk, as target: String) throws {
    guard renameatx_np(fd, name, dir.fd, target, UInt32(RENAME_EXCL)) == 0 else {
      throw NearbyFailure("Can’t publish " + name)
    }
  }

  // A parent directory that stays open while consecutive files share it.
  final class Cursor {
    private let root: NearbyDisk
    private let create: Bool
    private var path: Substring?
    private var folder: NearbyDisk
    init(_ root: NearbyDisk, create: Bool) {
      self.root = root
      self.create = create
      folder = root
    }
    func parent(_ file: String) throws -> (NearbyDisk, String) {
      let split = file.lastIndex(of: "/")
      let parent = split.map { file[..<$0] } ?? ""
      if path != parent {
        folder = try root.directory(String(parent), create: create)
        path = parent
      }
      let name = split.map { String(file[file.index(after: $0)...]) } ?? file
      guard !name.isEmpty else { throw NearbyFailure("Invalid path") }
      return (folder, name)
    }
  }

  func verify(_ offer: NearbyOffer) throws {
    func check(_ item: NearbyEntry, _ cursor: Cursor) throws {
      if item.Directory { _ = try directory(item.Path, create: false); return }
      let (parent, name) = try cursor.parent(item.Path)
      let handle = try parent.file(name)
      defer { try? handle.close() }
      guard try handle.checksum(item.Size) == item.Hash, try handle.seekToEnd() == UInt64(item.Size)
      else {
        throw NearbyFailure("File changed during transfer: " + item.Path)
      }
    }
    // Verify independent files concurrently, but never publish a partial selection.
    let lock = NSLock()
    var next = 0
    var failure: Error?
    let workers = min(4, offer.Files.count)
    DispatchQueue.concurrentPerform(iterations: workers) { _ in
      let cursor = Cursor(self, create: false)
      while let item = lock.withLock({ () -> NearbyEntry? in
        guard failure == nil, next < offer.Files.count else { return nil }
        defer { next += 1 }
        return offer.Files[next]
      }) {
        do { try autoreleasepool { try check(item, cursor) } } catch {
          lock.withLock { failure = error }
        }
      }
    }
    if let failure { throw failure }
  }

  func publish(_ offer: NearbyOffer, stage: String, folder: String) throws {
    let scratch = try directory(stage, create: false)
    try scratch.verify(offer)
    guard offer.Sync != nil else { try move(stage, to: self, as: folder); return }
    let output = try directory(folder)
    for item in offer.Files {
      if item.Directory { _ = try output.directory(item.Path); continue }
      let (from, name) = try scratch.parent(item.Path, create: false)
      let (to, _) = try output.parent(item.Path)
      if try to.exists(name) {
        let previous = try to.file(name)
        let size = try previous.seekToEnd()
        try previous.seek(toOffset: 0)
        if size == UInt64(item.Size), try previous.checksum(item.Size) == item.Hash {
          guard unlinkat(from.fd, name, 0) == 0 else { throw POSIXError(.EACCES) }
          continue
        }
        try to.move(name, to: to, as: name + ".previous-" + UUID().uuidString)
      }
      try from.move(name, to: to, as: name)
    }
    for item in offer.Files.reversed() {
      var parts = item.Path.split(separator: "/")
      if !item.Directory { parts.removeLast() }
      while let part = parts.popLast() {
        if let dir = try? scratch.directory(parts.joined(separator: "/"), create: false) {
          _ = unlinkat(dir.fd, String(part), AT_REMOVEDIR)
        }
      }
    }
    _ = unlinkat(fd, stage, AT_REMOVEDIR)
  }
}
