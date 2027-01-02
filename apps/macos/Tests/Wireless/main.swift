import AVFoundation
import Foundation

func run() throws {
  let token = String(repeating: "a", count: 64)
  let wire = Wire("127.0.0.1", CommandLine.arguments[1], token)
  let pin = try Wire.fingerprint("127.0.0.1")
  precondition(
    pin == CommandLine.arguments[1] && Wire.code(pin, token) == CommandLine.arguments[3]
      && Wire.code(pin, token).count == 4)
  let trusted = Wireless(Wire("127.0.0.1", pin, String(repeating: "b", count: 64)))
  let restored = try trusted.connect(resume: true)
  precondition(restored == "Android fixture" && trusted.trusted)
  try trusted.hello(timeout: 4)
  let advertised = try ["batch1", "blocks1", "fetch1", "unknown"].map { try trusted.supports($0) }
  precondition(advertised == [true, true, true, false])
  let listing = try trusted.browse(.max)
  let original = try trusted.list(.max)
  precondition(listing.map(\.id) == original.map(\.id))
  print("PASS independent folder reader preserves transfer socket and IDs")
  trusted.close()
  do {
    _ = try Wireless(Wire("127.0.0.1", pin, String(repeating: "c", count: 64))).connect(
      resume: true)
    fatalError("Unknown Mac silently authorized")
  } catch {}
  let savedPins = Set([pin, String(repeating: "0", count: 64)])
  let background = Wireless.resumeTrusted(at: "127.0.0.1", pins: savedPins) { match in
    precondition(match == pin)
    return trusted.wire.token
  }
  precondition(background?.0.trusted == true && background?.1 == "Android fixture")
  background?.0.close()
  let disabled = Wireless.resumeTrusted(at: "127.0.0.1", pins: savedPins) { _ in nil }
  precondition(disabled == nil)
  print("PASS trusted resume, multiple saved phones, disabled and untrusted rejection")
  let name = "Lightspeed-Link-12345678-1234-1234-1234-123456789abc.txt"
  let marker = Data("LIGHTSPEED2\n192.168.0.4\n\(pin)\n\(name)".utf8)
  let offer = CableOffer(marker, name: name)!
  let proof = offer.proof(token)
  let folderURL = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("Download")
  try fm.createDirectory(at: folderURL, withIntermediateDirectories: true)
  let fileURL = folderURL.appendingPathComponent("Lightspeed-USB-" + proof + ".txt")
  do {
    try wire.call("pairUSB", to: "host:Fixture")
    fatalError("Missing proof accepted")
  } catch {}
  try Data(proof.utf8).write(to: fileURL)
  let other = Wire("127.0.0.1", pin, String(repeating: "c", count: 64))
  do {
    try other.call("list")
    fatalError("Unapproved file operation")
  } catch {}
  let deniedProof = offer.proof(other.token)
  let deniedURL = folderURL.appendingPathComponent("Lightspeed-USB-" + deniedProof + ".txt")
  try Data(deniedProof.utf8).write(to: deniedURL)
  do {
    _ = try Wireless(other).connect(cable: true)
    fatalError("Cable proof overrode denial")
  } catch {}
  precondition(!fm.fileExists(atPath: deniedURL.path))
  let temporary = Wireless(wire)
  _ = try temporary.connect(cable: true)
  precondition(!temporary.trusted)
  do {
    _ = try temporary.connect(resume: true)
    fatalError("Temporary permission resumed automatically")
  } catch {}
  let trustedProof = offer.proof(trusted.wire.token)
  let trustedURL = folderURL.appendingPathComponent("Lightspeed-USB-" + trustedProof + ".txt")
  try Data(trustedProof.utf8).write(to: trustedURL)
  _ = try trusted.connect(cable: true)
  precondition(trusted.trusted && !fm.fileExists(atPath: trustedURL.path))
  let readOnly = folderURL.deletingLastPathComponent().appendingPathComponent("readOnly")
  try Data().write(to: readOnly)
  try trusted.wire.call("list")
  do {
    try trusted.wire.call("mkdir", "blocked")
    fatalError("Read-only session created a directory")
  } catch is Failure {}
  precondition(
    !fm.fileExists(
      atPath: readOnly.deletingLastPathComponent().appendingPathComponent("blocked").path))
  try fm.removeItem(at: readOnly)
  print("PASS read-only sharing permits browsing and rejects writes")
  let revoked = folderURL.deletingLastPathComponent().appendingPathComponent("revoked")
  try Data().write(to: revoked)
  do {
    try trusted.wire.call("list")
    fatalError("Revoked device kept access on its existing connection")
  } catch {}
  do {
    _ = try trusted.connect(resume: true)
    fatalError("Revoked device resumed")
  } catch {}
  let revokedResume = Wireless.resumeTrusted(at: "127.0.0.1", pins: [pin]) { _ in trusted.wire.token
  }
  precondition(revokedResume == nil)
  try fm.removeItem(at: revoked)
  _ = try trusted.connect(resume: true)
  do {
    let root = folderURL.deletingLastPathComponent()
    let source = root.appendingPathComponent("original")
    let bytes = Data(repeating: 0x37, count: 4 << 20)
    try bytes.write(to: source)
    let file = Recovery.File(
      id: UUID(), url: source, remote: "restored", size: UInt64(bytes.count),
      hash: digest(bytes).lowercased())
    let job = Recovery(id: UUID(), pin: pin, upload: true, title: "Test", files: [file])
    let part = root.appendingPathComponent(file.part)
    var damaged = bytes
    damaged[1 << 20] = 0
    try damaged.write(to: part)
    let gate = CopyControl()
    var preparation = ""
    gate.preparing = { preparation = $0 }
    var initial: UInt64?
    gate.update = { if initial == nil { initial = $0.transferred } }
    let decoded = try JSONDecoder().decode(Recovery.self, from: JSONEncoder().encode(job))
    try decoded.resume(trusted, gate)
    let published = root.appendingPathComponent("restored")
    let actual = try Data(contentsOf: published)
    precondition(!preparation.isEmpty && initial == 3 << 20 && actual == bytes)
    try decoded.resume(trusted, CopyControl())
    try damaged.write(to: source)
    do {
      try decoded.resume(trusted, CopyControl()); fatalError("Changed source accepted")
    } catch let failure as Failure {
      precondition(failure.localizedDescription.contains("Source changed"))
    }
    let target = root.appendingPathComponent("downloaded")
    let download = Recovery.File(
      id: UUID(), url: target, remote: "restored", size: file.size, hash: file.hash)
    try damaged.prefix(3 << 20).write(to: download.temp)
    initial = nil
    try Recovery(id: UUID(), pin: pin, upload: false, title: "Test", files: [download]).resume(
      trusted, gate)
    let received = try Data(contentsOf: target)
    precondition(initial == 2 << 20 && received == bytes)
    for url in [source, published, target] { try fm.removeItem(at: url) }
    do {
      let inputs = [Data(repeating: 0x19, count: (16 << 20) + 7), bytes, damaged, Data()]
      let localFolder = root.appendingPathComponent("local-inputs")
      try fm.createDirectory(at: localFolder, withIntermediateDirectories: false)
      defer { try? fm.removeItem(at: localFolder) }
      let urls = inputs.indices.map { localFolder.appendingPathComponent("source-\($0)") }
      for (url, data) in zip(urls, inputs) { try data.write(to: url) }
      defer { for url in urls { try? fm.removeItem(at: url) } }
      let checks = CopyControl()
      try Recovery.prepare(
        urls.indices.map { (urls[$0], "source-\($0)", UInt64(inputs[$0].count)) },
        upload: true, title: "parallel", link: trusted, gate: checks)
      guard let prepared = checks.recovery else { fatalError("Missing upload hashes") }
      defer { try? fm.removeItem(at: prepared.path) }
      precondition(prepared.files.prefix(3).allSatisfy { $0.pending != nil && $0.hash.isEmpty })
      precondition(prepared.files.last?.hash == digest(Data()).lowercased())
      precondition(prepared.files.map(\.url) == urls)
      try trusted.send(local(urls[0]), .max, control: checks)
      let destination = root.appendingPathComponent("source-0")
      precondition(fm.contentsEqual(atPath: destination.path, andPath: urls[0].path))
      try fm.removeItem(at: destination)
      try damaged.write(to: urls[1], options: .atomic)
      do {
        try trusted.send(local(urls[1]), .max, control: checks)
        fatalError("Replaced source accepted")
      } catch let error as Failure {
        precondition(error.localizedDescription.contains("Source changed"))
      }
      print("PASS deferred large upload hashes, empty files and same-size source replacement")
    }
    let files = [root.appendingPathComponent("one"), root.appendingPathComponent("two")]
    for url in files { try bytes.write(to: url) }
    try trusted.wire.call("mkdir", "nested")
    let batch = CopyControl()
    try Recovery.prepare(
      files.map { ($0, "nested/" + $0.lastPathComponent, file.size) },
      upload: true, title: "nested", link: trusted, gate: batch)
    guard let queued = batch.recovery else { fatalError("No journal") }
    defer { try? fm.removeItem(at: queued.path) }
    let nested = root.appendingPathComponent("nested")
    try bytes.write(to: nested.appendingPathComponent("one"))
    try bytes.prefix(1 << 20).write(to: root.appendingPathComponent(queued.files[1].part))
    guard let reloaded = Recovery.load().first(where: { $0.id == queued.id }) else {
      fatalError("Missing journal")
    }
    var snapshot = CopyProgress()
    batch.update = { snapshot = $0 }
    try reloaded.resume(trusted, batch)
    let second = try Data(contentsOf: nested.appendingPathComponent("two"))
    precondition(second == bytes && snapshot.copied == 2 && snapshot.fraction == 1)
    precondition(snapshot.segments.allSatisfy { $0 == SegmentState.wifi.rawValue })
    for url in files + [nested] { try fm.removeItem(at: url) }
    do {
      try trusted.wire.call("mkdir", "partials")
      let folder = root.appendingPathComponent("partials")
      let abandoned = ["partials", "partials/never", "partials/never/made", "absent/deeper"]
        .flatMap { parent in
          (0..<200).map { index in
            Recovery.File(
              id: UUID(), url: source, remote: "\(parent)/file-\(index)", size: 1, hash: "")
          }
        }
      let job = Recovery(id: UUID(), pin: pin, upload: true, title: "Discard", files: abandoned)
      for file in abandoned.prefix(3) {
        try Data([1]).write(to: root.appendingPathComponent(file.part))
      }
      try Data([2]).write(to: folder.appendingPathComponent("keep"))
      let stopped = CopyControl()
      stopped.stop()
      do {
        try job.removePartials(trusted, stopped)
        fatalError("Discard ignored Stop")
      } catch CopyInterruption.stopped {}
      try job.removePartials(trusted, CopyControl())
      let left = try fm.contentsOfDirectory(atPath: folder.path)
      precondition(left == ["keep"])
      try fm.removeItem(at: folder)
      print("PASS discard removes only its own partials, skips missing folders and obeys Stop")
    }
    do {
      let big = root.appendingPathComponent("stop-source")
      try Data(repeating: 0x42, count: 96 << 20).write(to: big)
      let entry = try trusted.list(.max).first { $0.name == "stop-source" }!
      let target = root.appendingPathComponent("stop-target")
      let halted = CopyControl()
      halted.update = { if $0.transferred > 0 { halted.stop() } }
      do {
        try trusted.receive(entry, target, control: halted)
        fatalError("Stopped copy finished")
      } catch CopyInterruption.stopped {}
      var closed = false
      let idle = CopyControl()
      try idle.interrupting({ closed = true }) {}
      idle.stop()
      precondition(!closed && trusted.alive)
      let active = CopyControl()
      do {
        try CopyControl(parent: active).interrupting({ closed = true }) {
          active.stop()
          throw WireError("Closed socket")
        }
        fatalError("Interrupted request succeeded")
      } catch CopyInterruption.stopped {}
      precondition(closed)
      _ = try trusted.list(.max)
      for url in [big, target] { try fm.removeItem(at: url) }
      print("PASS Stop closes the request in flight and keeps the phone connected")
    }
    print("PASS persistent folder queue, skip verified files, segmented progress")
    print(
      "PASS restored upload and download, damaged and missing blocks, lost acknowledgement and changed source"
    )
  }
  print("PASS revocation blocks existing and new connections")
  trusted.close()
  precondition(!fm.fileExists(atPath: fileURL.path))
  try fm.removeItem(at: folderURL)
  print(
    "PASS full TLS pin, four-digit match, USB approval, denial, trusted reattachment and temporary access"
  )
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
  try data.write(to: folder.appendingPathComponent("second.bin"))
  try data.write(to: folder.appendingPathComponent("third.bin"))
  try Data().write(to: folder.appendingPathComponent("empty"))
  let batch = CopyControl()
  p.control = batch
  try upload([local(folder)], to: .max, on: p, batch: batch)
  precondition(batch.copied == 4)
  let first = try p.list(.max).first!
  let copy = dir.appendingPathComponent("copied")
  try download(first, to: copy, on: p, batch: batch)
  precondition(fm.contentsEqual(atPath: folder.path, andPath: copy.path))
  try p.rename(first, to: "renamed", parent: .max)
  let renamed = try p.list(.max)
  precondition(renamed.first?.name == "renamed")
  try p.remove(renamed, parent: .max)
  let tiny = dir.appendingPathComponent("Tiny files")
  let count = ProcessInfo.processInfo.environment["LIGHTSPEED_STRESS"] == "1" ? 100_000 : 157
  let deep = (1...55).reduce(tiny) { $0.appendingPathComponent("d\($1)") }
  try fm.createDirectory(at: deep, withIntermediateDirectories: true)
  for index in 0..<count {
    let sub = tiny.appendingPathComponent("part-\(index / 1000)")
    if index % 1000 == 0 { try fm.createDirectory(at: sub, withIntermediateDirectories: true) }
    try Data(repeating: UInt8(truncatingIfNeeded: index), count: 300)
      .write(to: sub.appendingPathComponent(".测试-\(index)"))
  }
  let small = CopyControl()
  p.control = small
  var snapshots = [CopyProgress]()
  small.update = { snapshots.append($0) }
  let started = Date()
  try upload([local(tiny)], to: .max, on: p, batch: small)
  let elapsed = Date().timeIntervalSince(started)
  precondition(small.copied == count && snapshots.last?.copied == count)
  precondition(snapshots.first?.fraction == 0 && snapshots.last?.fraction == 1)
  precondition(snapshots.last?.wifiBytes == UInt64(count * 300))
  precondition(snapshots.allSatisfy { $0.name == tiny.lastPathComponent && $0.fileCount == count })
  precondition(zip(snapshots, snapshots.dropFirst()).allSatisfy { $0.fraction <= $1.fraction })
  let received = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(
    tiny.lastPathComponent)
  precondition(fm.contentsEqual(atPath: tiny.path, andPath: received.path))
  print("PASS \(count) tiny files in \(elapsed)s, \(snapshots.count) folder progress updates")
  let remoteTiny = try p.list(.max).first { $0.name == tiny.lastPathComponent }!
  let restoredTiny = dir.appendingPathComponent("restored-tiny")
  let inbound = CopyControl()
  p.control = inbound
  snapshots.removeAll()
  inbound.update = { snapshots.append($0) }
  let downloadStart = Date()
  try downloadSelection([remoteTiny], to: restoredTiny, exactURL: true, on: p, batch: inbound)
  let duration = Date().timeIntervalSince(downloadStart)
  precondition(inbound.copied == count && snapshots.last?.copied == count)
  precondition(snapshots.first?.fraction == 0 && snapshots.last?.fraction == 1)
  precondition(snapshots.last?.wifiBytes == UInt64(count * 300))
  precondition(snapshots.allSatisfy { $0.name == tiny.lastPathComponent && $0.fileCount == count })
  precondition(zip(snapshots, snapshots.dropFirst()).allSatisfy { $0.fraction <= $1.fraction })
  precondition(fm.contentsEqual(atPath: tiny.path, andPath: restoredTiny.path))
  print(
    "PASS downloaded \(count) tiny files in \(duration)s, \(snapshots.count) folder progress updates"
  )
  let stale = try w.list(w.identifier("Tiny files/part-0")).filter { !$0.directory }.prefix(2)
  let invalid = dir.appendingPathComponent("changed-source")
  try fm.createDirectory(at: invalid, withIntermediateDirectories: false)
  try Data().write(
    to: received.appendingPathComponent("part-0").appendingPathComponent(stale.first!.name))
  do {
    try downloadSelection(Array(stale), to: invalid, exactURL: false, on: p, batch: CopyControl())
    fatalError("Changed source accepted")
  } catch is Failure {}
  let leftovers = try fm.contentsOfDirectory(atPath: invalid.path)
  precondition(leftovers.isEmpty)
  print("PASS changed download source rejected without publishing partial files")
  try fm.removeItem(at: received)
  p.control = batch
  print(try w.testLinks(batch, detectCable: false))
  print("PASS pinned TLS, Java companion server, folders, empty files, checksums and rename/delete")
  let test = try local(file)
  let stage = "Lightspeed-\(UUID()).part"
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
  precondition(chunks.allWiFiDead)
  print("PASS out-of-order reassembly and failed-range retry")
  let wifiDrop = Chunks()
  let dropLock = NSLock()
  var wifiAttempts = [Int: Int]()
  var usbOnly = Data(count: data.count)
  try wifiDrop.run(test, lanes: 3, activeLanes: [0, 1, 2], control: nil) { lane, part in
    if lane != 1 {
      dropLock.withLock { wifiAttempts[lane, default: 0] += 1 }
      throw WireError("Simulated Wi-Fi drop")
    }
    let range = Int(part.lowerBound)..<Int(part.upperBound)
    dropLock.withLock { usbOnly.replaceSubrange(range, with: data[range]) }
  }
  precondition(
    wifiDrop.allWiFiDead && wifiAttempts[0] == 1 && wifiAttempts[2] == 1
      && wifiDrop.usbBytes == test.size && wifiDrop.wifiBytes == 0 && usbOnly == data)
  print("PASS fast Wi-Fi drop failover to USB without retrying dead Wi-Fi lanes")
  do {
    try wire.call("list", "../")
    fatalError("Traversal accepted")
  } catch {}
  do {
    try wire.call("create", "Download/Lightspeed-Link-fake.txt")
    fatalError("Protected session marker accepted")
  } catch {}
  do {
    try wire.call("mkdir", "Android/data/test")
    fatalError("Protected Android/data path accepted")
  } catch {}
  let root = URL(fileURLWithPath: CommandLine.arguments[2])
  let before = Set(try fm.contentsOfDirectory(atPath: root.path))
  for path in ["corrupt", "../outside", "Lightspeed-Link-fake.txt"] {
    var frame = Data([0, UInt8(path.utf8.count)])
    frame.append(contentsOf: path.utf8)
    frame.append(Data(repeating: 0, count: 36))  // Empty file with an invalid checksum.
    do {
      try wire.call("batch1", data: frame)
      fatalError("Invalid batch accepted")
    } catch let error as Failure {
      if path == "corrupt" {
        precondition(error.errorDescription == "Checksum mismatch.")
      } else {
        precondition(error.errorDescription != "Checksum mismatch.")
      }
    }
  }
  for path in ["../outside", "Lightspeed-Link-fake.txt", stage] {
    var frame = Data([0, UInt8(path.utf8.count)])
    frame.append(contentsOf: path.utf8)
    frame.append(Data(repeating: 0, count: 4))
    do {
      try wire.call("fetch1", data: frame)
      fatalError("Invalid download request accepted")
    } catch is Failure {}
  }
  let after = Set(try fm.contentsOfDirectory(atPath: root.path))
  precondition(before == after)
  print("PASS invalid batch paths and checksums rejected without staging leftovers")
  let mismatch = Wire("127.0.0.1", String(repeating: "0", count: 64), token)
  do {
    _ = try mismatch.start()
    fatalError("Bad pin accepted")
  } catch {}
  print("PASS path traversal, protected control paths, and wrong certificate rejection")

  // Verify loopback HTTP-Range media streaming against the real Java TLS companion.
  let sampleName = "clip.bin"
  let sampleURL = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(sampleName)
  var sampleData = Data(capacity: 256 * 1024)
  for i in 0..<(256 * 1024) { sampleData.append(UInt8(i % 251)) }
  try sampleData.write(to: sampleURL)
  defer { try? fm.removeItem(at: sampleURL) }

  let streamer = StreamServer(ip: "127.0.0.1", pin: CommandLine.arguments[1], authToken: token)
  defer { streamer.stop() }
  let streamURL = try streamer.register(
    remotePath: sampleName, name: sampleName, size: UInt64(sampleData.count))

  func fetch(_ url: URL, range: String? = nil) throws -> (Int, Data) {
    var req = URLRequest(url: url)
    if let range { req.setValue(range, forHTTPHeaderField: "Range") }
    let sem = DispatchSemaphore(value: 0)
    final class Box: @unchecked Sendable { var code = 0; var data = Data(); var err: Error? }
    let box = Box()
    URLSession.shared.dataTask(with: req) { d, r, e in
      box.code = (r as? HTTPURLResponse)?.statusCode ?? 0
      box.data = d ?? Data()
      box.err = e
      sem.signal()
    }.resume()
    precondition(sem.wait(timeout: .now() + 10) == .success)
    if let err = box.err { throw err }
    return (box.code, box.data)
  }

  let (probeCode, probe) = try fetch(streamURL, range: "bytes=0-1")
  precondition(probeCode == 206 && probe == sampleData.prefix(2))
  let (tailCode, tail) = try fetch(streamURL, range: "bytes=-4096")
  precondition(tailCode == 206 && tail == sampleData.suffix(4096))
  let (seekCode, seek) = try fetch(streamURL, range: "bytes=262140-")
  precondition(seekCode == 206 && seek == sampleData.suffix(4))
  let (partialCode, partialData) = try fetch(streamURL, range: "bytes=1024-5119")
  precondition(partialCode == 206 && partialData == sampleData.subdata(in: 1024..<5120))
  let (fullCode, fullData) = try fetch(streamURL)
  precondition(fullCode == 200 && fullData == sampleData)
  let badTokenURL = URL(
    string: streamURL.absoluteString.replacingOccurrences(
      of: streamURL.pathComponents[1], with: String(repeating: "0", count: 32)))!
  let (badCode, _) = try fetch(badTokenURL)
  precondition(badCode == 403)
  let (oobCode, _) = try fetch(streamURL, range: "bytes=999999999-")
  precondition(oobCode == 416)
  print(
    "PASS localhost HTTP-Range streaming (206 partial, 200 full, 403 bad token, 416 out-of-range)")

  streamer.unregister(streamURL)
  let (gone, _) = try fetch(streamURL)
  precondition(gone == 404)
  try checkMoviePreview()

  try checkQueue(Wire("127.0.0.1", pin, token), root: root)

  // Verify Android explicitly stopping Wi-Fi sharing notifies the connected idle Mac client.
  let idleWire = Wire("127.0.0.1", CommandLine.arguments[1], token)
  let idleLink = Wireless(idleWire)
  _ = try idleWire.call("hello")
  let stopSignal = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(
    "stopByUser")
  try Data().write(to: stopSignal)
  var sawStopped = false
  for _ in 0..<40 {
    do {
      _ = try idleWire.call("hello")
      Thread.sleep(forTimeInterval: 0.05)
    } catch let error as WireError where error.stopped {
      sawStopped = true
      break
    }
  }
  precondition(sawStopped && idleLink.stoppedByHost)
  print("PASS Android stop-sharing notice conveyed to macOS client")
}
do { try run() } catch {
  print(error)
  exit(1)
}

func checkQueue(_ wire: Wire, root: URL) throws {
  let link = Wireless(wire)
  let phone = Phone()
  phone.openWireless(link, name: "Fixture")
  let browser = Browser(autoConnect: false, phone: phone)
  browser.onOpenWindow = {}
  let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try fm.createDirectory(at: dir, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: dir) }
  let files = try ["first.txt", "second.txt", "remove.txt", "last.txt"].map { name in
    let url = dir.appendingPathComponent(name)
    try Data(name.utf8).write(to: url)
    return url
  }
  func waitFor(_ predicate: () -> Bool) {
    let end = Date().addingTimeInterval(12)
    while !predicate() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    precondition(
      predicate() && browser.error == nil, browser.error ?? "Timed out waiting for queue")
  }
  let folder = Entry(name: "QueueTest", directory: true, id: try link.mkdir("QueueTest", .max))
  let incoming = root.appendingPathComponent("incoming.txt")
  try Data("from phone".utf8).write(to: incoming)
  guard let source = try link.list(.max).first(where: { $0.name == "incoming.txt" }) else {
    throw Failure("Missing test file")
  }
  browser.push([files[0]])
  browser.push([files[1]])
  browser.togglePause()
  browser.push([files[2]])
  browser.shareFiles([files[3]], dropped: true)
  precondition(browser.paused && browser.queued.count == 3 && !browser.showDevicePicker)
  browser.removeQueued(browser.queued[1].id)
  browser.open([folder])
  waitFor { !browser.readingFolder }
  precondition(browser.path == [folder] && browser.paused && browser.queued.count == 2)
  var received = false
  browser.promise([source])(dir) { received = $0 == nil }
  browser.togglePause()
  waitFor { !browser.busy }
  let downloaded = try Data(contentsOf: dir.appendingPathComponent(source.name))
  precondition(received && downloaded == Data("from phone".utf8))
  precondition(
    browser.queued.isEmpty
      && browser.completedTransfers.map(\.title) == [
        "incoming.txt", "last.txt", "second.txt", "first.txt",
      ])
  for path in ["first.txt", "second.txt", "Download/last.txt"] {
    let url = root.appendingPathComponent(path)
    let data = try Data(contentsOf: url)
    precondition(data == Data(url.lastPathComponent.utf8))
  }
  precondition(!fm.fileExists(atPath: root.appendingPathComponent("remove.txt").path))
  print(
    "PASS queue while running and paused, cancel queued item, browse concurrently and preserve destinations"
  )
}

// Two seconds of silent, all-keyframe H.264 (blue then red). Insert a large free
// atom before the trailing movie index so a player must seek to avoid a full copy.
func checkMoviePreview() throws {
  let sample = try Data(contentsOf: URL(fileURLWithPath: "Tests/Wireless/seek.mp4"))
  let index = sample.range(of: Data("moov".utf8))!.lowerBound - 4
  let gap = 32 << 20
  var movie = Data(sample.prefix(index))
  withUnsafeBytes(of: UInt32(gap).bigEndian) { movie.append(contentsOf: $0) }
  movie.append(Data("free".utf8))
  movie.append(Data(count: gap - 8))
  movie.append(sample.suffix(from: index))

  final class Reader: StreamReader {
    let movie: Data
    let lock = NSLock()
    var opens = 0
    var bytes = 0
    var closes = 0
    init(_ movie: Data) { self.movie = movie }
    func read(path: String, offset: UInt64, count: Int) throws -> Data {
      // Simulate a phone link instead of letting loopback buffer the entire movie instantly.
      Thread.sleep(forTimeInterval: 0.005)
      return try lock.withLock {
        guard closes == 0 else { throw Failure("Preview closed.") }
        bytes += count
        return movie.subdata(in: Int(offset)..<(Int(offset) + count))
      }
    }
    func close() { lock.withLock { closes += 1 } }
  }
  let reader = Reader(movie)
  let server = StreamServer(chunkSize: 64 * 1024) {
    reader.lock.withLock { reader.opens += 1 }
    return reader
  }
  defer { server.stop() }
  let url = try server.register(
    remotePath: "clip", name: "Test video.mp4", size: UInt64(movie.count))
  let frames = AVAssetImageGenerator(asset: AVURLAsset(url: url))
  frames.requestedTimeToleranceBefore = .zero
  frames.requestedTimeToleranceAfter = .zero
  for tick: Int64 in [0, 3, 1] {
    var actual = CMTime.invalid
    let image = try frames.copyCGImage(at: CMTime(value: tick, timescale: 2), actualTime: &actual)
    precondition(
      image.width == 96 && image.height == 64 && actual == CMTime(value: tick, timescale: 2))
  }
  server.unregister(url)
  reader.lock.withLock {
    precondition(
      reader.opens == 1 && reader.closes == 1 && reader.bytes > 0 && reader.bytes < movie.count)
  }
  print("PASS video startup and bidirectional seeking without a full transfer")
}
