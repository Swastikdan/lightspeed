import Foundation

// The fast listing, sort and filter must give exactly the results they replaced.
func testListing(_ root: URL) throws {
  // Foundation resolves /var to /private/var. Start from the resolved path to compare both.
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  let real = realpath(root.path, nil)!
  defer { free(real) }
  let dir = URL(fileURLWithPath: String(cString: real)).appendingPathComponent("listing 列表")
  try fm.createDirectory(
    at: dir.appendingPathComponent("Folder 10"), withIntermediateDirectories: true)
  try fm.createDirectory(
    at: dir.appendingPathComponent("folder 9"), withIntermediateDirectories: true)
  let names = [
    "a.txt", "B.txt", "img10.png", "img9.png", "é.txt", "É2.txt", "ß", ".hidden", "..odd",
    "It's a file.bin", "İstanbul", "日本語.txt", "emoji 👩‍👩‍👧.png", "a b", "a_b", "a-b", "Z", "zero",
  ]
  for (i, name) in names.enumerated() {
    try Data(count: name == "zero" ? 0 : i * 777 + 1).write(to: dir.appendingPathComponent(name))
  }
  for i in 0..<1500 {
    try Data(count: i % 7).write(to: dir.appendingPathComponent("file \(i * 7919 % 1500).\(i % 3)"))
  }
  var flagged = dir.appendingPathComponent("flagged")
  try Data(count: 5).write(to: flagged)
  var values = URLResourceValues()
  values.isHidden = true
  try flagged.setResourceValues(values)

  func old(_ hidden: Bool) throws -> Set<String> {
    let urls = try fm.contentsOfDirectory(
      at: dir, includingPropertiesForKeys: nil, options: hidden ? [] : [.skipsHiddenFiles])
    return Set(
      try urls.compactMap {
        guard let item = hidden ? try local($0) : try? local($0) else { return nil }
        return "\(item.name)|\(item.directory)|\(item.directory ? 0 : item.size)|\(item.url!.path)"
      })
  }
  func new(_ hidden: Bool) throws -> Set<String> {
    Set(
      try bulkContents(dir, hidden: hidden)!.map {
        "\($0.name)|\($0.directory)|\($0.directory ? 0 : $0.size)|\($0.url!.path)"
      })
  }
  for hidden in [false, true] {
    let (a, b) = (try old(hidden), try new(hidden))
    precondition(a == b, "listing differs: \(Array(a.symmetricDifference(b).prefix(6)))")
  }
  // A link is skipped while browsing but stops a copy.
  try fm.createSymbolicLink(
    at: dir.appendingPathComponent("link"), withDestinationURL: dir.appendingPathComponent("Z"))
  let visible = try contents(dir)
  precondition(!visible.contains { $0.name == "link" || $0.name == "flagged" })
  rejects { _ = try contents(dir, hidden: true) }

  let sorted = visible.sorted {
    $0.directory == $1.directory
      ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.directory
  }
  precondition(sortedEntries(visible.shuffled()).map(\.name) == sorted.map(\.name))
  let few = Array(visible.prefix(20))
  precondition(Set(sortedEntries(few)) == Set(few) && sortedEntries([]).isEmpty)

  let filter = EntryFilter()
  for query in [
    "", "a", "FILE 1", ".1", "é", "É", "ss", "i", "I", "日本", "k", "nothing at all", "👧",
  ] {
    let expected =
      query.isEmpty ? sorted : sorted.filter { $0.name.localizedCaseInsensitiveContains(query) }
    precondition(filter(sorted, query) == expected, "filter differs: \(query)")
    precondition(filter(sorted, query) == expected)
  }
  precondition(filter(few, "a") == few.filter { $0.name.localizedCaseInsensitiveContains("a") })

  var renamed = visible.first { $0.name == "Z" }!
  let source = renamed.url
  renamed.name = "other"
  precondition(renamed.url == source)

  let bytes = (0...255).map { UInt8($0) }
  precondition(hexString(bytes) == bytes.map { String(format: "%02x", $0) }.joined())
  precondition(
    hexString(bytes, uppercase: true) == bytes.map { String(format: "%02X", $0) }.joined())
  let ordered = try concurrentMap(Array(0..<1000)) { $0 * 2 }
  precondition(ordered == (0..<1000).map { $0 * 2 })
  rejects { _ = try concurrentMap(Array(0..<100)) { if $0 == 50 { throw Failure("x") } } }

  let files = (0..<300).map {
    Recovery.File(
      id: UUID(), url: dir.appendingPathComponent("n\($0)"), remote: "n\($0)", size: 1, hash: "")
  }
  let gate = CopyControl()
  let child = CopyControl(parent: gate)
  precondition(child.record(at: files[0].url) == nil)
  gate.recovery = Recovery(id: UUID(), pin: "", upload: false, title: "", files: files)
  for file in files {
    precondition(child.record(at: file.url)?.id == file.id)
    precondition(gate.record(partial: file.temp)?.id == file.id)
  }
  precondition(child.record(partial: dir.appendingPathComponent(".nothing.partial")) == nil)
  print("PASS bulk listing, parallel sort, filter, journal index and digests match the originals")
}
