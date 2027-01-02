import Foundation

// One directory shared by all of its entries. Creating a URL costs more than reading
// the directory record, so entries build theirs only when something asks for it.
final class EntryFolder: Sendable {
  let url: URL
  init(_ url: URL) { self.url = url }
}

struct Entry: Hashable {
  var name: String {
    // Renaming the copy must not change which file it reads from.
    willSet { if file == nil { file = url } }
  }
  var directory: Bool
  var size: UInt64
  var id: UInt32
  private var folder: EntryFolder?
  private var file: URL?

  init(name: String, directory: Bool, size: UInt64 = 0, id: UInt32 = 0, url: URL? = nil) {
    self.name = name
    self.directory = directory
    self.size = size
    self.id = id
    file = url
  }
  init(name: String, directory: Bool, size: UInt64, in folder: EntryFolder) {
    self.init(name: name, directory: directory, size: size)
    self.folder = folder
  }

  var url: URL? {
    file ?? folder?.url.appendingPathComponent(name, isDirectory: directory)
  }

  static func == (a: Entry, b: Entry) -> Bool {
    guard a.size == b.size, a.id == b.id, a.directory == b.directory, a.name == b.name
    else { return false }
    if a.file == nil, b.file == nil, a.folder === b.folder { return true }
    return a.url == b.url
  }
  func hash(into hasher: inout Hasher) {
    hasher.combine(name)
    hasher.combine(size)
    hasher.combine(id)
  }
}

func hexString(_ bytes: some Sequence<UInt8>, uppercase: Bool = false) -> String {
  let letter: UInt8 = uppercase ? 55 : 87
  var text = [UInt8]()
  text.reserveCapacity(64)
  for byte in bytes {
    let high = byte >> 4
    let low = byte & 15
    text.append(high < 10 ? high + 48 : high + letter)
    text.append(low < 10 ? low + 48 : low + letter)
  }
  return String(decoding: text, as: UTF8.self)
}

// Runs independent file work on a few threads and keeps results in input order.
func concurrentMap<T, R>(_ items: [T], _ body: (T) throws -> R) throws -> [R] {
  let workers = min(8, ProcessInfo.processInfo.activeProcessorCount, items.count)
  guard workers > 1 else { return try items.map(body) }
  let lock = NSLock()
  var results = [R?](repeating: nil, count: items.count)
  var next = 0
  var failure: Error?
  DispatchQueue.concurrentPerform(iterations: workers) { _ in
    while let index = lock.withLock({ () -> Int? in
      guard failure == nil, next < items.count else { return nil }
      defer { next += 1 }
      return next
    }) {
      do {
        let value = try autoreleasepool { try body(items[index]) }
        lock.withLock { results[index] = value }
      } catch {
        lock.withLock { if failure == nil { failure = error } }
      }
    }
  }
  if let failure { throw failure }
  return results.map { $0! }
}

// Read names, kinds, visibility and sizes in bulk instead of one lookup per file.
// Returns nil when the volume cannot answer, so the caller can use Foundation.
func bulkContents(_ url: URL, hidden: Bool) throws -> [Entry]? {
  let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
  guard fd >= 0 else { return nil }
  defer { close(fd) }
  func bits(_ value: some BinaryInteger) -> attrgroup_t { attrgroup_t(truncatingIfNeeded: value) }
  let failed = bits(ATTR_CMN_ERROR)
  let named = bits(ATTR_CMN_NAME)
  let typed = bits(ATTR_CMN_OBJTYPE)
  let finder = bits(ATTR_CMN_FNDRINFO)
  let flagged = bits(ATTR_CMN_FLAGS)
  let sized = bits(ATTR_FILE_DATALENGTH)
  var request = attrlist()
  request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
  request.commonattr = bits(ATTR_CMN_RETURNED_ATTRS) | failed | named | typed | finder | flagged
  request.fileattr = sized
  let folder = EntryFolder(url)
  var entries = [Entry]()
  let capacity = 256 * 1024
  let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 8)
  defer { buffer.deallocate() }
  while true {
    let count = getattrlistbulk(fd, &request, buffer, capacity, 0)
    if count < 0 && errno == EINTR { continue }
    guard count >= 0 else { return nil }
    if count == 0 { return entries }
    var record = UnsafeRawPointer(buffer)
    for _ in 0..<count {
      defer { record += Int(record.loadUnaligned(as: UInt32.self)) }
      var field = record + 4
      func next<T>(_ type: T.Type) -> T {
        defer { field += MemoryLayout<T>.size }
        return field.loadUnaligned(as: T.self)
      }
      let returned = next(attribute_set_t.self)
      if returned.commonattr & failed != 0, next(UInt32.self) != 0 {
        // The item disappeared or is unreadable. Copies must not skip it silently.
        if hidden { return nil }
        continue
      }
      guard returned.commonattr & named != 0, returned.commonattr & typed != 0 else { return nil }
      let start = field
      let reference = next(attrreference_t.self)
      let name = String(
        cString: (start + Int(reference.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
      let type = next(fsobj_type_t.self)
      var invisible = name.utf8.first == 46
      if returned.commonattr & finder != 0 {
        // FinderInfo is big-endian. Bytes 8 and 9 hold the Finder flags.
        if (field + 8).load(as: UInt8.self) & 0x40 != 0 { invisible = true }
        field += 32
      }
      if returned.commonattr & flagged != 0 {
        let flags = next(UInt32.self)
        if flags & UInt32(UF_HIDDEN) != 0 { invisible = true }
      }
      let size = returned.fileattr & sized != 0 ? next(off_t.self) : 0
      let directory = type == VDIR.rawValue
      guard directory || type == VREG.rawValue else {
        if hidden { throw Failure("Can’t copy link or special file “\(name)”.") }
        continue
      }
      if !hidden && invisible { continue }
      entries.append(
        Entry(
          name: name, directory: directory, size: UInt64(max(0, size)), in: folder))
    }
  }
}

// Folders first, then Finder order. Asking the system to compare two names is slow, so sort
// by a cheap approximation first. The exact sort then finds the list already in order and
// needs about one comparison per name. A wrong guess costs time but never changes the result.
func sortedEntries(_ items: [Entry]) -> [Entry] {
  guard items.count > 1 else { return items }
  let names = items.map { $0.name as NSString }
  var keys = [UInt8]()
  keys.reserveCapacity(items.count * 24)
  var ends = [Int]()
  ends.reserveCapacity(items.count + 1)
  ends.append(0)
  for item in items {
    keys.append(item.directory ? 0 : 1)
    appendSortKey(item.name, to: &keys)
    ends.append(keys.count)
  }
  var order = Array(0..<items.count)
  keys.withUnsafeBufferPointer { keys in
    order.sort { a, b in
      let (x, y) = (ends[a + 1] - ends[a], ends[b + 1] - ends[b])
      let result = memcmp(keys.baseAddress! + ends[a], keys.baseAddress! + ends[b], min(x, y))
      return result == 0 ? x < y : result < 0
    }
  }
  order.sort { a, b in
    let first = items[a].directory
    if first != items[b].directory { return first }
    return names[a].localizedStandardCompare(names[b] as String) == .orderedAscending
  }
  return order.map { items[$0] }
}

// Punctuation, then numbers by value, then letters without case.
private let sortRanks: [UInt8] = {
  var ranks = (0..<256).map { UInt8($0) }
  for (i, byte) in " _-,;:!?.'\"()[]{}@*/\\&#%`^+<=>|~$".utf8.enumerated() {
    ranks[Int(byte)] = UInt8(i + 1)
  }
  for letter in UInt8(97)...122 { ranks[Int(letter) - 32] = letter }
  return ranks
}()
private func appendSortKey(_ name: String, to key: inout [UInt8]) {
  var name = name
  name.withUTF8 { bytes in
    var i = 0
    while i < bytes.count {
      guard bytes[i] &- 48 < 10 else {
        key.append(sortRanks[Int(bytes[i])])
        i += 1
        continue
      }
      // A longer number is larger once leading zeros are gone.
      while i + 1 < bytes.count && bytes[i] == 48 && bytes[i + 1] &- 48 < 10 { i += 1 }
      let start = i
      while i < bytes.count && bytes[i] &- 48 < 10 { i += 1 }
      key.append(48)
      key.append(UInt8(min(255, i - start)))
      key.append(contentsOf: bytes[start..<i])
    }
  }
}

// Remembers the last result. SwiftUI asks again on every state change, and returning the
// same array lets the table skip comparing each row.
final class EntryFilter {
  private var rows = [Entry]()
  private var query = ""
  private var result = [Entry]()

  func callAsFunction(_ rows: [Entry], _ query: String) -> [Entry] {
    if query.isEmpty { return rows }
    if query == self.query && rows == self.rows { return result }
    self.rows = rows
    self.query = query
    result = Self.matches(rows, query)
    return result
  }

  static func matches(_ rows: [Entry], _ query: String) -> [Entry] {
    // Turkic and Lithuanian case rules differ even for plain Latin letters.
    let language = Locale.current.language.languageCode?.identifier ?? ""
    let plain = !["tr", "az", "lt"].contains(language)
    let wanted = query.utf8.map(lower)
    guard plain, wanted.allSatisfy({ $0 < 128 }) else {
      return rows.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }
    return rows.filter { row in
      var name = row.name
      let found = name.withUTF8 { contains($0, wanted) }
      return found ?? row.name.localizedCaseInsensitiveContains(query)
    }
  }
  private static func lower(_ byte: UInt8) -> UInt8 { byte &- 65 < 26 ? byte | 32 : byte }
  // Nil means the name needs Unicode rules.
  private static func contains(_ name: UnsafeBufferPointer<UInt8>, _ wanted: [UInt8]) -> Bool? {
    guard name.allSatisfy({ $0 < 128 }) else { return nil }
    guard name.count >= wanted.count else { return false }
    return wanted.withUnsafeBufferPointer { wanted in
      for start in 0...(name.count - wanted.count) {
        var i = 0
        while i < wanted.count && lower(name[start + i]) == wanted[i] { i += 1 }
        if i == wanted.count { return true }
      }
      return false
    }
  }
}
