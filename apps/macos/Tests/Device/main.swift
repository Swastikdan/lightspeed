import Foundation

func run() throws {
  let p = Phone()
  try p.connect()
  defer { p.close() }
  let name = "Lightspeed-tests-\(UUID())"
  let dir = fm.temporaryDirectory.appendingPathComponent(name)
  try fm.createDirectory(at: dir, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: dir) }
  let parent = try p.mkdir(name, .max)
  guard let root = try p.list(.max).first(where: { $0.id == parent && $0.name == name }) else {
    throw Failure("No folder")
  }
  defer {
    p.control = nil
    if let files = try? p.list(parent),
      files.allSatisfy({ $0.name.hasPrefix("Lightspeed-") && !$0.directory })
    {
      do {
        try p.remove(files, parent: parent)
        try p.remove([root], parent: .max)
        print("Removed temporary files and folder")
      } catch { print("Cleanup failed", error) }
    }
  }
  let file = dir.appendingPathComponent("Lightspeed-data.bin")
  try Data(repeating: 71, count: 32 * 1024 * 1024 + 231).write(to: file)
  let entry = try local(file)
  let gate = CopyControl()
  p.control = gate
  var once = false
  p.report = { message in
    if message.contains("%") && !once {
      once = true
      gate.pause(true)
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { gate.pause(false) }
    }
  }
  try p.send(entry, parent)
  guard once, let saved = try p.list(parent).first else { throw Failure("No progress") }
  let copy = dir.appendingPathComponent("copy")
  once = false
  try download(saved, to: copy, on: p)
  guard once, fm.contentsEqual(atPath: file.path, andPath: copy.path) else {
    throw Failure("Wrong bytes")
  }
  print("PASS paused upload/download")
  try p.remove([saved], parent: parent)
  p.report = { text in if text.contains("MB/s") { gate.stop() } }
  do {
    try p.send(entry, parent)
    throw Failure("Did not stop")
  } catch CopyInterruption.stopped {}
  p.control = nil
  p.report = { _ in }
  print("After stop", try p.list(parent).map { $0.size })
  let url = dir.appendingPathComponent("Lightspeed-a.txt")
  try Data("original".utf8).write(to: url)
  try p.send(local(url), parent)
  let item = try p.list(parent).first { $0.name == "Lightspeed-a.txt" }!
  try p.rename(item, to: "Lightspeed-b.txt", parent: parent)
  let renamed = try p.list(parent).first { $0.name == "Lightspeed-b.txt" }!
  let original = dir.appendingPathComponent("original")
  try fm.copyItem(at: url, to: original)
  try Data("edited".utf8).write(to: url)
  try p.replace(
    EditSession(
      item: renamed, parent: parent, volume: p.volume, session: p.session, url: url,
      original: original))
  let edited = try p.list(parent).first { $0.name == "Lightspeed-b.txt" }!
  let readback = dir.appendingPathComponent("edited")
  try download(edited, to: readback, on: p)
  guard fm.contentsEqual(atPath: url.path, andPath: readback.path) else {
    throw Failure("Incorrect edit")
  }
  print("PASS rename, delete and verified edit")
  let folder = dir.appendingPathComponent("Lightspeed-folder")
  let nested = folder.appendingPathComponent("nested")
  try fm.createDirectory(
    at: nested.appendingPathComponent("empty"), withIntermediateDirectories: true)
  for index in 0..<12 {
    try Data("test-\(index)".utf8).write(to: nested.appendingPathComponent("Test \(index).txt"))
  }
  try Data().write(to: folder.appendingPathComponent("zero.bin"))
  let batch = CopyControl()
  p.control = batch
  let start = Date()
  try upload([local(folder), entry, local(url), entry], to: parent, on: p, batch: batch)
  print(batch.summary, Date().timeIntervalSince(start))
  guard batch.copied == 15, batch.folders == 3, batch.skipped == 1 else {
    throw Failure("Unexpected upload totals")
  }
  let all = try p.list(parent)
  let target = dir.appendingPathComponent("roundtrip")
  try fm.createDirectory(at: target, withIntermediateDirectories: false)
  let back = CopyControl()
  try downloadSelection(all + all, to: target, exactURL: false, on: p, batch: back)
  guard back.copied == 16, back.folders == 3, back.skipped == all.count,
    fm.contentsEqual(
      atPath: folder.path, andPath: target.appendingPathComponent(folder.lastPathComponent).path),
    fm.contentsEqual(
      atPath: file.path, andPath: target.appendingPathComponent(file.lastPathComponent).path)
  else { throw Failure("Unexpected download content or totals") }
  print("PASS mixed batch, nested and empty folders, duplicates and byte comparison")
  try p.remove(all, parent: parent)
}
do { try run() } catch {
  print(error)
  exit(1)
}
