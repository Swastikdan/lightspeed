import Foundation

func run() throws {
  let token = String(repeating: "a", count: 64)
  let wire = Wire("127.0.0.1", CommandLine.arguments[1], token)
  let pin = try Wire.fingerprint("127.0.0.1")
  precondition(
    pin == CommandLine.arguments[1] && Wire.code(pin, token) == CommandLine.arguments[3]
      && Wire.code(pin, token).count == 4)
  let name = "Ferry-Link-12345678-1234-1234-1234-123456789abc.txt"
  let marker = Data("FERRY2\n192.168.0.4\n\(pin)\n\(name)".utf8)
  let offer = CableOffer(marker, name: name)!
  let proof = offer.proof(token)
  let folderURL = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("Download")
  try fm.createDirectory(at: folderURL, withIntermediateDirectories: true)
  let fileURL = folderURL.appendingPathComponent("Ferry-USB-" + proof + ".txt")
  do {
    try wire.call("cable")
    fatalError("Missing proof accepted")
  } catch {}
  try Data(proof.utf8).write(to: fileURL)
  try wire.call("cable")
  precondition(!fm.fileExists(atPath: fileURL.path))
  try fm.removeItem(at: folderURL)
  print(
    "PASS full TLS pin, four-digit match, automatic cable handshake and missing proof rejection")
  let w = Wireless(wire)
  let p = Phone()
  p.openWireless(w, name: try w.connect())
  defer { p.close() }
  let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try fm.createDirectory(at: dir, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: dir) }
  let folder = dir.appendingPathComponent("Folder 测试")
  try fm.createDirectory(at: folder, withIntermediateDirectories: false)
  let file = folder.appendingPathComponent("It's a file.bin")
  var data = Data()
  for i in 1...21 { data.append(Data(repeating: UInt8(i), count: 1024 * 1024 + 31)) }
  try data.write(to: file)
  try Data().write(to: folder.appendingPathComponent("empty"))
  let batch = CopyControl()
  p.control = batch
  try upload([local(folder)], to: .max, on: p, batch: batch)
  let first = try p.list(.max).first!
  let copy = dir.appendingPathComponent("copied")
  try download(first, to: copy, on: p, batch: batch)
  precondition(fm.contentsEqual(atPath: folder.path, andPath: copy.path))
  try p.rename(first, to: "renamed", parent: .max)
  let renamed = try p.list(.max)
  precondition(renamed.first?.name == "renamed")
  try p.remove(renamed, parent: .max)
  print(try w.testLinks(batch, detectCable: false))
  print("PASS pinned TLS, Java companion server, folders, empty files, checksums and rename/delete")
  let test = try local(file)
  let stage = "Ferry-\(UUID()).part"
  try wire.call("create", stage)
  let shared = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(stage)
  let second = try FileHandle(forUpdating: shared)
  let both = Chunks()
  let mutex = NSLock()
  var lanes = Set<Int>()
  try both.run(test, lanes: 2, control: nil) { lane, range in
    mutex.withLock { _ = lanes.insert(lane) }
    let bytes = data.subdata(in: Int(range.lowerBound)..<Int(range.upperBound))
    if lane == 0 {
      try wire.call("write", stage, offset: range.lowerBound, data: bytes)
    } else {
      Thread.sleep(forTimeInterval: 0.025)
      guard
        bytes.withUnsafeBytes({
          pwrite(second.fileDescriptor, $0.baseAddress!, bytes.count, Int64(range.lowerBound))
        }) == bytes.count
      else { throw Failure("Short parallel write") }
    }
  }
  try second.close()
  precondition(
    both.usbBytes > 0 && both.wifiBytes > 0 && both.usbBytes + both.wifiBytes == test.size)
  try wire.call("hello", to: both.status("done", 2))
  print("PASS two-link byte accounting")
  let remoteDigest = String(decoding: try wire.call("hash", stage), as: UTF8.self)
  precondition(
    lanes.count == 2 && remoteDigest == digest(data).lowercased()
      && fm.contentsEqual(atPath: shared.path, andPath: file.path))
  try wire.call("remove", stage)
  print("PASS simultaneous TLS and positional writes against one staging file")

  let chunks = Chunks()
  let lock = NSLock()
  var output = Data(count: data.count)
  var used = Set<Int>()
  try chunks.run(test, lanes: 2, control: nil) { lane, part in
    lock.withLock { _ = used.insert(lane) }
    if lane == 0 {
      Thread.sleep(forTimeInterval: 0.015)
      throw Failure("Simulated dropped cable")
    }
    Thread.sleep(forTimeInterval: 0.01)
    let range = Int(part.lowerBound)..<Int(part.upperBound)
    lock.withLock { output.replaceSubrange(range, with: data[range]) }
  }
  precondition(used.count == 2 && output == data && chunks.completed == data.count)
  precondition(chunks.usbBytes == test.size && chunks.wifiBytes == 0)
  print("PASS out-of-order reassembly and failed-range retry")
  do {
    try wire.call("list", "../")
    fatalError("Traversal accepted")
  } catch {}
  do {
    try wire.call("create", "Download/Ferry-Link-fake.txt")
    fatalError("Protected session marker accepted")
  } catch {}
  do {
    try wire.call("mkdir", "Android/data/test")
    fatalError("Protected Android/data path accepted")
  } catch {}
  let mismatch = Wire("127.0.0.1", String(repeating: "0", count: 64), token)
  do {
    _ = try mismatch.start()
    fatalError("Bad pin accepted")
  } catch {}
  print("PASS path traversal, protected control paths, and wrong certificate rejection")
}
do { try run() } catch {
  print(error)
  exit(1)
}
