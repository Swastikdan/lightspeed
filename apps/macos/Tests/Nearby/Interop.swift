import Foundation
import Network

func testNearby(_ root: URL, helper: String) throws {
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  let source = root.appendingPathComponent("旅行 & photos")
  try fm.createDirectory(
    at: source.appendingPathComponent("empty"), withIntermediateDirectories: true)
  let bytes = Data(repeating: 65, count: 32 << 20)
  try bytes.write(to: source.appendingPathComponent("movie"))
  try Data().write(to: source.appendingPathComponent("zero"))

  let fresh = root.appendingPathComponent("fresh.json")
  let freshIdentity = try NearbyIdentity(at: fresh)
  let reloaded = try NearbyIdentity(at: fresh)
  precondition(freshIdentity.id == reloaded.id)
  try checkConformance()
  try checkPublication(root)
  try testNativeQueue(root)
  let peer = Process()
  peer.executableURL = URL(fileURLWithPath: helper)
  peer.arguments = ["-test.run", "^TestInterop$", "-test.timeout=45s"]
  peer.environment = ["NEARBY_TEST_ROOT": root.path, "TMPDIR": root.path]
  let output = Pipe(), input = Pipe()
  peer.standardOutput = output
  peer.standardInput = input
  try peer.run()
  defer { if peer.isRunning { peer.terminate() } }
  func line() throws -> String {
    var data = Data()
    while let byte = try output.fileHandleForReading.read(upToCount: 1)?.first {
      if byte == 10 { return String(decoding: data, as: UTF8.self) }
      data.append(byte)
    }
    throw Failure("Go peer exited")
  }
  let header = try line().split(separator: " ").map(String.init)
  guard header.count == 3, let port = UInt16(header[1]) else {
    throw Failure("Go peer unavailable: " + header.joined(separator: " "))
  }
  let downloads = root.appendingPathComponent("inbox")
  var prompts = [String]()
  let mac = try NearbyService(
    dir: root.appendingPathComponent("mac/private"), downloads: downloads, name: "Mac",
    emit: { _ in },
    approve: { text in
      prompts.append(text); return true
    })
  precondition(mac.identity.id == header[2])
  let target = NearbyDevice(ID: header[0], Name: "Go", IP: "127.0.0.1", Online: true, Known: false)
  let job = try NearbyJob.prepare([source], for: target)!
  let receipt = try job.Offer.receipt(mac.identity.id)
  let partial = root.appendingPathComponent(
    "peer/downloads/.lightspeed-" + receipt + ".partial/旅行 & photos")
  try fm.createDirectory(at: partial, withIntermediateDirectories: true)
  try bytes.prefix(1024 * 1024).write(to: partial.appendingPathComponent("movie"))
  let conn = NWConnection(
    host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!,
    using: mac.identity.parameters())
  let start = Date()
  try mac.transmit(
    job, peer: target, channel: NearbyChannel(conn, identity: mac.identity, pin: target.ID))
  print("Swift to Go", Date().timeIntervalSince(start))
  let prompt = try line()
  let code = prompts.first?.split(separator: " ").first {
    $0.count == 6 && $0.allSatisfy(\.isNumber)
  }
  guard let code, prompt.contains(code) else { throw Failure("Pairing code mismatch") }
  _ = try line()
  let received = root.appendingPathComponent("peer/downloads/Lightspeed-" + receipt.prefix(16))
  try NearbyDisk.downloads(received).verify(job.Offer)

  let config = mac.identity.parameters()
  config.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
  let server = try NWListener(using: config)
  defer { server.cancel() }
  let ready = DispatchSemaphore(value: 0), incoming = DispatchSemaphore(value: 0)
  var connections = [NWConnection]()
  let lock = NSLock()
  server.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
  server.newConnectionHandler = { c in
    lock.withLock { connections.append(c) }; incoming.signal()
  }
  server.start(queue: .global())
  guard ready.wait(timeout: .now() + 5) == .success, let inbound = server.port else {
    throw Failure("Listener unavailable")
  }
  try input.fileHandleForWriting.write(contentsOf: Data("\(inbound.rawValue)\n".utf8))
  let key = try line()
  for attempt in 0...1 {
    guard incoming.wait(timeout: .now() + 10) == .success else {
      throw Failure("No incoming connection")
    }
    let channel = try NearbyChannel(
      lock.withLock { connections.removeFirst() }, identity: mac.identity, pin: nil)
    do {
      try mac.receive(channel, ip: "127.0.0.1")
      precondition(attempt == 1)
    } catch {
      if attempt == 1 { throw error }
      let part = downloads.appendingPathComponent(
        ".lightspeed-" + key + ".partial/旅行 & photos/movie")
      let size = try local(part).size
      precondition(size > 0 && size < bytes.count)
    }
  }
  let final = downloads.appendingPathComponent("Lightspeed-" + key.prefix(16))
  try NearbyDisk.downloads(final).verify(job.Offer)
  precondition(prompts.count == 2)
  peer.waitUntilExit()
  print(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
  precondition(peer.terminationStatus == 0)
  print(
    "PASS Nearby mutual TLS, existing identity, matching code, cross-platform receipts, interrupted copy and resume"
  )
}

private func checkPublication(_ root: URL) throws {
  let output = root.appendingPathComponent("sync")
  let disk = try NearbyDisk.downloads(output)
  let folder = "Lightspeed-Sync-test"
  let sync = String(repeating: "a", count: 64)
  for text in ["first", "second", "second"] {
    let stage = UUID().uuidString
    let bytes = Data(text.utf8)
    let dir = try disk.directory(stage)
    let file = try dir.file("file", write: true)
    try file.write(contentsOf: bytes)
    try file.close()
    let offer = NearbyOffer(
      Sync: sync, ID: sync,
      Files: [
        NearbyEntry(
          Path: "file", Hash: nearbyHash(bytes), Size: Int64(bytes.count), Directory: false)
      ])
    try disk.publish(offer, stage: stage, folder: folder)
  }
  let destination = output.appendingPathComponent(folder)
  let names = try fm.contentsOfDirectory(atPath: destination.path)
  let old = names.filter { $0.hasPrefix("file.previous-") }
  precondition(old.count == 1)
  let original = try Data(contentsOf: destination.appendingPathComponent(old[0]))
  let updated = try Data(contentsOf: destination.appendingPathComponent("file"))
  precondition(original == Data("first".utf8) && updated == Data("second".utf8))
  try fm.createSymbolicLink(at: output.appendingPathComponent("linked"), withDestinationURL: root)
  do { _ = try disk.directory("linked"); fatalError("Followed a link") } catch {}
  for unsafe in [
    "../escape", "/absolute", "dir/../file", "nested//file", "dir\\escape", "dir./file", "bad ",
    "a\nb",
  ] {
    let offer = NearbyOffer(
      ID: sync, Files: [NearbyEntry(Path: unsafe, Hash: sync, Size: 0, Directory: false)])
    do { _ = try offer.validate(); fatalError("Unsafe path accepted") } catch {}
  }
  let limitEntries = (0..<32).map {
    NearbyEntry(Path: "file\($0)", Hash: sync, Size: 1 << 50, Directory: false)
  }
  let total = try NearbyOffer(ID: sync, Files: limitEntries).validate()
  precondition(total == 1 << 55)
  for extra in [
    NearbyEntry(Path: "extra", Hash: sync, Size: 1, Directory: false),
    NearbyEntry(Path: "FILE0/child", Hash: sync, Size: 0, Directory: false),
  ] {
    do {
      _ = try NearbyOffer(ID: sync, Files: limitEntries + [extra]).validate()
      fatalError("Invalid selection accepted")
    } catch {}
  }
  let large = Data(repeating: 12, count: (2 << 20) + 1)
  let stage = try disk.directory("checks")
  let entries = try ["one", "two", "three"].map { name -> NearbyEntry in
    let handle = try stage.file(name, write: true)
    try handle.write(contentsOf: large)
    try handle.close()
    return NearbyEntry(
      Path: name, Hash: nearbyHash(large), Size: Int64(large.count), Directory: false)
  }
  let selection = NearbyOffer(ID: sync, Files: entries)
  try stage.verify(selection)
  let changed = try stage.file("two", write: true)
  try changed.write(contentsOf: Data([0]))
  try changed.close()
  do {
    try disk.publish(selection, stage: "checks", folder: "corrupt")
    fatalError("Published a damaged selection")
  } catch is NearbyFailure {}
  let leaked = try disk.exists("corrupt")
  precondition(!leaked)
  print("PASS parallel verification rejects one corrupt file before publication")
  print("PASS sync updates, previous versions, unchanged content and unsafe path rejection")
}

private func testNativeQueue(_ root: URL) throws {
  let inbox = root.appendingPathComponent("native-inbox")
  let approvalLock = NSLock()
  var approvals = [String]()
  let receiver = try NearbyService(
    dir: root.appendingPathComponent("receiver"), downloads: inbox, name: "Receiver",
    emit: { _ in },
    approve: { text in
      approvalLock.withLock { approvals.append(text) }
      return true
    })
  try receiver.listen(on: .hostPort(host: "127.0.0.1", port: .any))
  defer { receiver.listener?.cancel() }
  func waitFor(_ test: () -> Bool) throws {
    for _ in 0..<500 {
      if test() { return }
      Thread.sleep(forTimeInterval: 0.02)
    }
    throw Failure("Timed out waiting for native Nearby")
  }
  try waitFor { (receiver.listener?.port?.rawValue ?? 0) > 0 }
  guard let port = receiver.listener?.port else { throw Failure("Missing port") }
  let sender = try NearbyService(
    dir: root.appendingPathComponent("sender"),
    downloads: root.appendingPathComponent("sender-inbox"), name: "Sender", peerPort: port,
    emit: { _ in }, approve: { _ in true })
  let target = NearbyDevice(
    ID: receiver.identity.id, Name: "Receiver", IP: "127.0.0.1", Online: true, Known: false)
  sender.state.sync { sender.devices[target.ID] = target }
  let source = root.appendingPathComponent("queue-test")
  try Data("Queued".utf8).write(to: source)
  sender.command("send", id: target.ID, ip: "", paths: [source])
  try waitFor {
    sender.state.sync { sender.devices[target.ID]?.Known == true && sender.files(".job").isEmpty }
  }
  let batch = try fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil).first {
    $0.lastPathComponent.hasPrefix("Lightspeed-")
  }
  guard let batch else { throw Failure("Missing received copy") }
  let bytes = try Data(contentsOf: batch.appendingPathComponent("queue-test"))
  precondition(bytes == Data("Queued".utf8))
  func newSelection(_ text: String) throws {
    try Data(text.utf8).write(to: source)
    sender.command("send", id: target.ID, ip: "", paths: [source])
    try waitFor {
      let folders = (try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? []
      return folders.contains { dir in
        dir.lastPathComponent.hasPrefix("Lightspeed-")
          && (try? Data(contentsOf: dir.appendingPathComponent("queue-test"))) == Data(text.utf8)
      }
    }
  }
  precondition(approvalLock.withLock { approvals.count } == 2)
  try newSelection("Still ask")
  precondition(approvalLock.withLock { approvals.count } == 3)
  receiver.command("receive-auto", id: sender.identity.id, ip: "", paths: [])
  receiver.state.sync { precondition(receiver.automaticReceivers.contains(sender.identity.id)) }
  let restored = try NearbyService(
    dir: receiver.dir, downloads: inbox, name: "Receiver", emit: { _ in }, approve: { _ in false })
  precondition(restored.automaticReceivers == [sender.identity.id])
  try newSelection("Allowed")
  precondition(approvalLock.withLock { approvals.count } == 3)
  receiver.command("receive-ask", id: sender.identity.id, ip: "", paths: [])
  receiver.state.sync { precondition(receiver.automaticReceivers.isEmpty) }
  try newSelection("Ask again")
  precondition(approvalLock.withLock { approvals.count } == 4)
  receiver.command("receive-auto", id: sender.identity.id, ip: "", paths: [])
  let folder = root.appendingPathComponent("sync-source")
  try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  try bytes.write(to: folder.appendingPathComponent("item"))
  sender.command("sync", id: target.ID, ip: "", paths: [folder])
  try waitFor {
    sender.state.sync {
      guard let file = sender.files(".sync").first,
        let rule = try? sender.load(NearbyRule.self, file)
      else { return false }
      return rule.Pending.isEmpty && rule.Delivered.count == 2
    }
  }
  let sync = try fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil).first {
    $0.lastPathComponent.hasPrefix("Lightspeed-Sync-")
  }
  guard let sync else { throw Failure("Missing synced folder") }
  let synced = try Data(contentsOf: sync.appendingPathComponent("sync-source/item"))
  precondition(synced == bytes)
  precondition(approvalLock.withLock { approvals.count == 5 && approvals.last!.contains("sync") })
  print("PASS per-device Nearby auto-receive, persistence, revocation and separate sync approval")
  let ruleID = nearbyHash(Data((target.ID + "\n" + folder.resolvingSymlinksInPath().path).utf8))
  sender.command("unsync", id: ruleID, ip: "", paths: [])
  sender.state.sync { precondition(sender.files(".sync").isEmpty) }
  receiver.command("forget", id: sender.identity.id, ip: "", paths: [])
  receiver.state.sync {
    precondition(receiver.automaticReceivers.isEmpty)
    precondition(receiver.files(".grant").isEmpty && receiver.devices[sender.identity.id] == nil)
  }
  sender.command("hide", id: "", ip: "", paths: [])
  sender.state.sync {}
  let restarted = try NearbyService(
    dir: sender.dir, downloads: sender.downloads, name: "Sender", emit: { _ in },
    approve: { _ in false })
  precondition(
    restarted.hidden && restarted.devices[target.ID]?.Known == true
      && restarted.identity.id == sender.identity.id)
  print("PASS native listener, queue delivery, saved identity, visibility and pairing")
}

private struct ConformanceVectors: Codable {
  struct IDCase: Codable {
    let value: String
    let valid: Bool
  }
  struct IPCase: Codable {
    let ip: String
    let allowed: Bool
  }
  struct OfferCase: Codable {
    let name: String
    let valid: Bool
    let total: Int64?
    let offer: NearbyOffer
  }
  struct ReceiptCase: Codable {
    let name: String
    let sender: String
    let offer: NearbyOffer
    let expected: String
  }
  let version: Int
  let ids: [IDCase]
  let localIPs: [IPCase]
  let offers: [OfferCase]
  let receipts: [ReceiptCase]
}

private func checkConformance() throws {
  guard let path = ProcessInfo.processInfo.environment["NEARBY_CONFORMANCE_VECTORS"], !path.isEmpty
  else { return }
  let data = try Data(contentsOf: URL(fileURLWithPath: path))
  let vectors = try JSONDecoder().decode(ConformanceVectors.self, from: data)
  precondition(vectors.version == 1)
  for tc in vectors.ids {
    precondition(validNearbyID(tc.value) == tc.valid, "id mismatch: \(tc.value)")
  }
  for tc in vectors.localIPs {
    precondition(NearbyService.localIP(tc.ip) == tc.allowed, "localIP mismatch: \(tc.ip)")
  }
  for tc in vectors.offers {
    if tc.valid {
      let total = try tc.offer.validate()
      precondition(total == tc.total, "offer total mismatch: \(tc.name)")
    } else {
      var rejected = false
      do {
        _ = try tc.offer.validate()
      } catch {
        rejected = true
      }
      precondition(rejected, "accepted invalid offer: \(tc.name)")
    }
  }
  for tc in vectors.receipts {
    guard (try? tc.offer.validate()) != nil else {
      // The core refuses to make a receipt for a path that is not portable.
      precondition((try? tc.offer.receipt(tc.sender)) == nil, "receipt accepted: \(tc.name)")
      continue
    }
    let actual = try tc.offer.receipt(tc.sender)
    precondition(actual == tc.expected, "receipt mismatch: \(tc.name)")
  }
  print("PASS shared Nearby conformance vectors")
}
