import Foundation
import Network

// Two Swift peers over TLS on loopback. Covers grouped small files, resumed and damaged
// partials, large files between small ones and a receiver that cannot save.
func testNearbyBatch(_ root: URL) throws {
  let source = root.appendingPathComponent("Selection")
  var total = 0
  for index in 0..<600 {
    let dir = source.appendingPathComponent("part \(index / 100)")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let size = index % 97 == 0 ? 700_000 + index : index * 13
    total += size
    try Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ index) }).write(
      to: dir.appendingPathComponent("file \(index)"))
  }
  try fm.createDirectory(
    at: source.appendingPathComponent("empty"), withIntermediateDirectories: true)
  let downloads = root.appendingPathComponent("downloads")
  var fractions = [Double]()
  func service(_ name: String) throws -> NearbyService {
    try NearbyService(
      dir: root.appendingPathComponent(name), downloads: downloads, name: name,
      emit: { if name == "sender", case .status(_, let value?) = $0 { fractions.append(value) } },
      approve: { _ in true })
  }
  let sender = try service("sender")
  let receiver = try service("receiver")
  let peer = NearbyDevice(
    ID: receiver.identity.id, Name: "Receiver", IP: "127.0.0.1", Online: true, Known: false)

  func transfer(_ job: NearbyJob) throws -> (sent: Error?, saved: Error?) {
    let config = receiver.identity.parameters()
    config.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let server = try NWListener(using: config)
    defer { server.cancel() }
    let ready = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
    var saved: Error?
    server.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
    server.newConnectionHandler = { connection in
      DispatchQueue.global().async {
        do {
          let channel = try NearbyChannel(connection, identity: receiver.identity, pin: nil)
          try receiver.receive(channel, ip: "127.0.0.1")
        } catch { saved = error }
        done.signal()
      }
    }
    server.start(queue: .global())
    guard ready.wait(timeout: .now() + 5) == .success, let port = server.port else {
      throw Failure("Listener unavailable")
    }
    let connection = NWConnection(
      host: "127.0.0.1", port: port, using: sender.identity.parameters())
    let channel = try NearbyChannel(connection, identity: sender.identity, pin: peer.ID)
    var sent: Error?
    do { try sender.transmit(job, peer: peer, channel: channel) } catch { sent = error }
    connection.cancel()
    guard done.wait(timeout: .now() + 20) == .success else { throw Failure("Receiver stalled") }
    return (sent, saved)
  }

  let job = try NearbyJob.prepare([source], for: peer)!
  let paths = job.Offer.Files.map(\.Path)
  precondition(paths.count == 608 && paths.first == "Selection" && paths[1] == "Selection/empty")
  precondition(zip(job.Sources, paths).allSatisfy { $0.hasSuffix("/" + $1) })
  let key = try job.Offer.receipt(sender.identity.id)
  let stage = downloads.appendingPathComponent(".lightspeed-\(key).partial/Selection/part 0")
  try fm.createDirectory(at: stage, withIntermediateDirectories: true)
  let original = try Data(contentsOf: source.appendingPathComponent("part 0/file 97"))
  try original.prefix(300_000).write(to: stage.appendingPathComponent("file 97"))
  try Data(repeating: 9, count: 100).write(to: stage.appendingPathComponent("file 50"))
  try Data(contentsOf: source.appendingPathComponent("part 0/file 60")).write(
    to: stage.appendingPathComponent("file 60"))
  try Data(count: 99_999).write(to: stage.appendingPathComponent("file 61"))
  // A folder where a file belongs cannot be saved. The sender must learn why.
  let blocked = stage.appendingPathComponent("file 70")
  try fm.createDirectory(at: blocked, withIntermediateDirectories: false)
  let refused = try transfer(job)
  precondition(refused.saved != nil && refused.sent is NearbyFailure, "\(refused)")
  try fm.removeItem(at: blocked)

  fractions.removeAll()
  let started = Date()
  let result = try transfer(job)
  precondition(result.sent == nil && result.saved == nil, "\(result)")
  let final = downloads.appendingPathComponent("Lightspeed-" + key.prefix(16))
  precondition(
    fm.contentsEqual(atPath: source.path, andPath: final.appendingPathComponent("Selection").path))
  precondition(fractions.last == 1 && fractions == fractions.sorted() && fractions.count < 200)
  // The receipt makes a repeat delivery a no-op.
  let again = try transfer(job)
  precondition(again.sent == nil && again.saved == nil)

  let second = try NearbyJob.prepare([source], for: peer)!
  try Data(repeating: 1, count: 100 * 13).write(
    to: source.appendingPathComponent("part 1/file 100"))
  let changed = try transfer(second)
  precondition(
    (changed.sent as? NearbyFailure)?.errorDescription?.hasPrefix("Source changed") == true)
  let other = try second.Offer.receipt(sender.identity.id)
  precondition(
    !fm.fileExists(atPath: downloads.appendingPathComponent("Lightspeed-" + other.prefix(16)).path))
  print(
    "PASS Nearby small-file groups, resume, damaged partials, refusal and changed source · \(total) bytes in \(Date().timeIntervalSince(started))s"
  )
}
