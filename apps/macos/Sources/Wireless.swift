import CryptoKit
import Foundation
import Network

struct WireError: LocalizedError {
  let errorDescription: String?
  let stopped: Bool
  init(_ message: String, stopped: Bool = false) {
    errorDescription = message
    self.stopped = stopped
  }
}
func digest(_ data: Data) -> String {
  SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined()
}
final class Wire {
  let ip: String, pin: String, token: String
  private let lock = NSLock()
  private var socket: NWConnection?
  private var activeGate: DispatchSemaphore?
  private var stoppedByHost = false
  var isStoppedByHost: Bool { lock.withLock { stoppedByHost } }
  private let queue = DispatchQueue(label: "lightspeed.tls")
  init(_ ip: String, _ pin: String, _ token: String) {
    self.ip = ip
    self.pin = pin
    self.token = token
  }
  deinit { close() }
  func close() {
    let (conn, gate) = lock.withLock { () -> (NWConnection?, DispatchSemaphore?) in
      let c = socket
      socket = nil
      let g = activeGate
      activeGate = nil
      return (c, g)
    }
    conn?.cancel()
    gate?.signal()
  }
  func start() throws -> NWConnection {
    if let existing = lock.withLock({ socket }) { return existing }
    let tls = NWProtocolTLS.Options()
    sec_protocol_options_set_verify_block(
      tls.securityProtocolOptions,
      { [pin] _, trust, finish in
        let sec = sec_trust_copy_ref(trust).takeRetainedValue()
        guard let certificate = (SecTrustCopyCertificateChain(sec) as? [SecCertificate])?.first
        else {
          finish(false)
          return
        }
        finish(
          pin.count == 64 && digest(SecCertificateCopyData(certificate) as Data) == pin)
      }, queue)
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    tcp.enableKeepalive = true
    let conn = NWConnection(
      host: NWEndpoint.Host(ip), port: 48371,
      using: NWParameters(tls: tls, tcp: tcp))
    let gate = DispatchSemaphore(value: 0)
    let gateLock = NSLock()
    var settled = false
    conn.stateUpdateHandler = { [weak self, weak conn] state in
      guard let self, let conn else { return }
      switch state {
      case .ready:
        let shouldSignal = gateLock.withLock {
          if !settled {
            settled = true
            return true
          }
          return false
        }
        if shouldSignal { gate.signal() }
      case .failed, .waiting, .cancelled:
        let shouldSignal = gateLock.withLock {
          if !settled {
            settled = true
            return true
          }
          return false
        }
        if shouldSignal {
          gate.signal()
        } else if self.lock.withLock({ self.socket === conn }) {
          // Tear down mid-stream drops immediately instead of waiting for read timeouts.
          self.close()
        }
      default: break
      }
    }
    conn.start(queue: queue)
    guard gate.wait(timeout: .now() + 5) == .success, case .ready = conn.state else {
      conn.stateUpdateHandler = nil
      conn.cancel()
      throw WireError(
        "Cannot connect. Check that both devices are on the same network and sharing is on.")
    }
    lock.withLock { socket = conn }
    return conn
  }
  private func read(_ count: Int, _ connection: NWConnection, _ timeout: Double) throws -> Data {
    if count == 0 { return Data() }
    if lock.withLock({ socket !== connection }) {
      throw WireError("Wi-Fi connection interrupted.")
    }
    let gate = DispatchSemaphore(value: 0)
    let received = Received()
    lock.withLock { activeGate = gate }
    defer { lock.withLock { if activeGate === gate { activeGate = nil } } }
    connection.receive(minimumIncompleteLength: count, maximumLength: count) {
      data, _, _, error in
      received.data = error == nil ? data : nil
      gate.signal()
    }
    guard gate.wait(timeout: .now() + timeout) == .success,
      lock.withLock({ socket === connection }),
      let bytes = received.data,
      bytes.count == count
    else { throw WireError("Wi-Fi connection interrupted.") }
    return bytes
  }
  private final class Received: @unchecked Sendable { var data: Data? }
  @discardableResult func call(
    _ op: String, _ path: String = "", to: String = "", offset: UInt64 = 0, count: Int = 0,
    data: Data? = nil, timeout: Double = 18
  ) throws -> Data {
    let conn = try start()
    do {
      let length = data?.count ?? count
      guard length >= 0, ![op, token, path, to].contains(where: { $0.utf8.contains(0) }) else {
        throw WireError("Invalid request.")
      }
      // Only metadata crosses the bridge. Network.framework sends the original payload.
      let names = path.utf8.count + to.utf8.count
      let capacity = min(96 * 1024 + 4, 64 + op.utf8.count + token.utf8.count + 4 * (names / 3 + 2))
      var frame = Data(count: capacity)
      let used = frame.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
        ls_phone_frame(
          op, token, path, to, offset, UInt64(length), bytes.bindMemory(to: UInt8.self).baseAddress,
          capacity)
      }
      guard used > 0 else { throw WireError("Invalid request header.") }
      frame.count = used
      if let data {
        conn.batch {
          conn.send(content: frame, completion: .idempotent)
          conn.send(content: data, completion: .idempotent)
        }
      } else {
        conn.send(content: frame, completion: .idempotent)
      }
      let n = Int(
        try read(4, conn, timeout).withUnsafeBytes { $0.loadUnaligned(as: Int32.self).bigEndian })
      guard ls_response_valid(Int32(n)) != 0 else { throw WireError("Unexpected Wi-Fi response.") }
      let body = try read(abs(n), conn, timeout)
      if n < 0 {
        let message = String(decoding: body, as: UTF8.self)
        if message == "STOPPED_SHARING" {
          lock.withLock { stoppedByHost = true }
          throw WireError("Android stopped sharing over Wi-Fi.", stopped: true)
        }
        throw Failure(message)
      }
      return body
    } catch {
      close()
      throw error
    }
  }
}
final class Wireless {
  let wire: Wire
  let usb = Phone()
  private let pathLock = NSLock()
  private var paths: [UInt32: String] = [.max: ""]
  private var ids = [String: UInt32]()
  private var next: UInt32 = 0
  private(set) var trusted = false
  private var capabilities: Set<String>?
  var marker = ""
  var lastUSB: UInt64 = 0, lastWiFi: UInt64 = 0
  var readyInfo: String { "ready,\(lastUSB),\(lastWiFi),\(usb.connected ? 2:1)" }
  var alive = true
  var stoppedByHost: Bool { wire.isStoppedByHost }
  init(_ wire: Wire) { self.wire = wire }
  // Resolve an advertised address to an enabled phone. Never fall back to pairing
  // when the phone is unknown or the Mac's authorization has been revoked.
  static func resumeTrusted(
    at address: String, pins: Set<String>,
    credential: (String) -> String?
  ) -> (Wireless, String)? {
    guard !pins.isEmpty else { return nil }
    let pin = pins.count == 1 ? pins.first : try? Wire.fingerprint(address, timeout: 2)
    guard let pin, pins.contains(pin), let token = credential(pin) else { return nil }
    let link = Wireless(Wire(address, pin, token))
    guard let name = try? link.connect(resume: true) else { return nil }
    return (link, name)
  }

  func connect(cable: Bool = false, resume: Bool = false) throws -> String {
    let host = (Host.current().localizedName ?? "Mac")
      .filter { !$0.isNewline && $0.asciiValue.map({ $0 >= 32 }) != false }
    let label = String(host.prefix(48))
    let fields = String(
      decoding: try wire.call(
        resume ? "resume" : (cable ? "pairUSB" : "pair"), to: resume ? "" : "host:" + label,
        timeout: resume ? 5 : 36), as: UTF8.self
    ).components(
      separatedBy: "\n")
    guard fields.count == 3, fields[1].hasPrefix("Lightspeed-Link-"),
      ["trusted", "once"].contains(fields[2]), !resume || fields[2] == "trusted"
    else {
      throw Failure("Invalid phone response.")
    }
    capabilities = nil
    alive = true
    trusted = fields[2] == "trusted"
    marker = fields[1]
    return fields[0]
  }
  func checkCable() {
    if usb.connected { return }
    usb.close()
    do {
      try usb.connect()
      let download = try usb.folderID("Download")
      guard try usb.list(download).contains(where: { $0.name == marker && !$0.directory }) else {
        usb.close()
        return
      }
    } catch { usb.close() }
  }
  func close() {
    wire.close()
    usb.close()
    alive = false
  }
  func path(_ id: UInt32) throws -> String {
    guard let p = pathLock.withLock({ paths[id] }) else {
      throw Failure("Folder changed. Refresh and try again.")
    }
    return p
  }
  func child(_ parent: UInt32, _ name: String) throws -> String {
    try validate(name)
    let base = try path(parent)
    return base.isEmpty ? name : base + "/" + name
  }
  func identifier(_ path: String) -> UInt32 {
    pathLock.lock()
    defer { pathLock.unlock() }
    if let id = ids[path] { return id }
    next += 1
    ids[path] = next
    paths[next] = path
    return next
  }
  func list(_ parent: UInt32) throws -> [Entry] {
    if !alive && usb.connected {
      let folder = try usb.folderID(path(parent))
      return try usb.list(folder).filter { $0.name != marker }.map { entry in
        var result = entry
        result.id = identifier(try child(parent, entry.name))
        return result
      }
    }
    return try listing(parent, using: wire)
  }

  // The transfer owns its socket and the USB handle, even when paused.
  func browse(_ parent: UInt32) throws -> [Entry] {
    let reader = Wire(wire.ip, wire.pin, wire.token)
    defer { reader.close() }
    return try listing(parent, using: reader)
  }

  private func listing(_ parent: UInt32, using reader: Wire) throws -> [Entry] {
    let text = String(decoding: try reader.call("list", path(parent)), as: UTF8.self)
    return try text.split(separator: "\n").map { line in
      let row = line.split(separator: " ")
      guard row.count == 3, let size = UInt64(row[1]),
        let raw = Data(base64Encoded: String(row[2])), let name = String(data: raw, encoding: .utf8)
      else { throw Failure("Invalid phone listing.") }
      return Entry(
        name: name, directory: row[0] == "d", size: size, id: identifier(try child(parent, name)))
    }
  }
  func mkdir(_ name: String, _ parent: UInt32) throws -> UInt32 {
    let dir = try child(parent, name)
    if !alive && usb.connected {
      _ = try usb.mkdir(name, usb.folderID(path(parent)))
    } else {
      try wire.call("mkdir", dir)
    }
    return identifier(dir)
  }
  func rename(_ id: UInt32, _ name: String) throws {
    try validate(name)
    let source = try path(id)
    let dest =
      String(
        source.prefix(
          upTo: source.lastIndex(of: "/").map { source.index(after: $0) } ?? source.startIndex))
      + name
    try wire.call("move", source, to: dest)
    pathLock.lock()
    defer { pathLock.unlock() }
    ids[source] = nil
    ids[dest] = id
    paths[id] = dest
  }
  func remove(_ id: UInt32) throws {
    let source = try path(id)
    guard !source.isEmpty else { throw Failure("Cannot delete shared storage.") }
    try wire.call("remove", source)
    pathLock.lock()
    defer { pathLock.unlock() }
    paths[id] = nil
    ids[source] = nil
  }
  private func openSource(_ item: Entry) throws -> Int32 {
    guard let url = item.url else { throw Failure("Source unavailable.") }
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw Failure("Cannot open file.") }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == item.size else {
      Darwin.close(fd)
      throw Failure("Source changed. Try again.")
    }
    return fd
  }
  func send(_ item: Entry, _ parent: UInt32, control: CopyControl?, existing: Entry? = nil) throws {
    if !alive && usb.connected {
      usb.control = control
      defer { usb.control = nil }
      let folder = try usb.folderID(path(parent))
      guard
        try !usb.list(folder).contains(where: {
          $0.name.caseInsensitiveCompare(item.name) == .orderedSame
        })
      else { throw Failure("Destination already exists.") }
      try usb.send(item, folder)
      lastUSB = item.size
      lastWiFi = 0
      return
    }
    let fd = try openSource(item)
    defer { Darwin.close(fd) }
    let record = control?.journal?.files.first { $0.url == item.url && $0.name == item.name }
    try record?.checkVersion(fd)
    let temp = "Lightspeed-\(record?.id ?? UUID()).part"
    guard existing?.directory != true else { throw Failure("Partial file was replaced.") }
    let staging = try child(parent, temp)
    let dest = try child(parent, item.name)
    var object: UInt32?
    if existing == nil, usb.connected, item.size >= hybridMinimum,
      let folder = try? usb.folderID(path(parent))
    {
      object = try? usb.stage(temp, folder, fd, size: item.size)
    }
    if existing == nil && object == nil {
      do {
        try wire.call("create", staging)
      } catch let error as WireError {
        guard control?.interruption == nil, usb.connected else { throw error }
        alive = false
        try send(item, parent, control: control)
        return
      }
    }
    do {
      try copy(item, fd, staging, object, true, control, record: record, partial: existing?.size)
      if alive {
        do {
          try wire.call("move", staging, to: dest)
          _ = try? wire.call("status", dest, to: "received,0,0,1", offset: item.size, timeout: 2)
        } catch let error as WireError {
          guard let object, usb.connected, control?.interruption == nil else { throw error }
          alive = false
          try usb.publish(object, at: try path(parent), name: item.name)
        }
      } else if let object {
        try usb.publish(object, at: try path(parent), name: item.name)
      } else {
        throw CopyInterruption.disconnected
      }
    } catch {
      if record != nil && !usb.connected { throw error }
      var removed = false
      if alive && !(error is WireError) {
        if (try? wire.call("remove", staging, timeout: 4)) != nil {
          removed = true
        } else {
          let cleanup = Wire(wire.ip, wire.pin, wire.token)
          defer { cleanup.close() }
          if (try? cleanup.call("remove", staging, timeout: 4)) != nil {
            removed = true
          }
        }
      }
      if !removed, let object, usb.connected {
        usb.discardObject(object)
      }
      // If Wi-Fi died without a USB staging object (e.g. < 2 MB or staging failed), retry on USB.
      if error is WireError, object == nil, usb.connected, control?.interruption == nil {
        alive = false
        try send(item, parent, control: control)
        return
      }
      throw error
    }
  }
  func receive(_ item: Entry, _ url: URL, control: CopyControl?, reopening: Bool = false) throws {
    if !alive && usb.connected {
      let source = try path(item.id)
      let folder = try usb.folderID(source.lastIndex(of: "/").map { String(source[..<$0]) } ?? "")
      guard
        let original = try usb.list(folder).first(where: {
          $0.name == item.name && $0.size == item.size && !$0.directory
        })
      else { throw Failure("Source changed during transfer.") }
      usb.control = control
      defer { usb.control = nil }
      try usb.receive(original, url)
      lastUSB = item.size
      lastWiFi = 0
      return
    }
    let record = control?.journal?.files.first { $0.temp == url }
    let fd = open(
      url.path, O_RDWR | O_NOFOLLOW | O_NONBLOCK | (reopening ? 0 : O_CREAT | O_EXCL), 0o600)
    guard fd >= 0 else { throw Failure("Cannot create download.") }
    defer { Darwin.close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1
    else { throw Failure("Invalid partial file.") }
    let source = try path(item.id)
    var object: UInt32?
    if usb.connected, item.size >= hybridMinimum {
      let parent = source.lastIndex(of: "/").map { String(source[..<$0]) } ?? ""
      if let folder = try? usb.folderID(parent) {
        object = try? usb.list(folder).first {
          $0.name == item.name && !$0.directory && $0.size == item.size
        }?.id
      }
    }
    do {
      try copy(
        item, fd, source, object, false, control, record: record,
        partial: reopening ? UInt64(info.st_size) : nil)
    } catch let error as WireError {
      guard object == nil, usb.connected, control?.interruption == nil else { throw error }
      // Wi-Fi dropped without a USB object handle; restart cleanly from offset 0 over USB.
      alive = false
      try? fm.removeItem(at: url)
      try receive(item, url, control: control)
    }
  }
}

extension Wire {
  // First contact obtains the public certificate only. No credentials or file data
  // are sent on this connection. The next connection pins the entire certificate.
  static func fingerprint(_ ip: String, timeout: Double = 5) throws -> String {
    let tls = NWProtocolTLS.Options()
    let q = DispatchQueue(label: "lightspeed.certificate")
    let gate = DispatchSemaphore(value: 0)
    let result = Received()
    sec_protocol_options_set_verify_block(
      tls.securityProtocolOptions,
      { _, trust, finish in
        if let cert =
          (SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue())
          as? [SecCertificate])?.first
        {
          result.data = SecCertificateCopyData(cert) as Data
        }
        finish(false)
        gate.signal()
      }, q)
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    let probe = NWConnection(
      host: NWEndpoint.Host(ip), port: 48371,
      using: NWParameters(tls: tls, tcp: tcp))
    probe.start(queue: q)
    defer { probe.cancel() }
    guard gate.wait(timeout: .now() + timeout) == .success, let data = result.data else {
      throw Failure("No response. Check Start sharing and the Wi-Fi address.")
    }
    return digest(data)
  }
  static func code(_ pin: String, _ token: String) -> String {
    let value = Array((pin + token).utf8)
    let code = value.withUnsafeBufferPointer { ls_phone_code($0.baseAddress, $0.count) }
    return String(format: "%04u", code)
  }
}

// Bonjour only provides candidate addresses. Wire verifies the saved certificate before
// sending any credentials, even when multiple phones advertise the same service.
final class PhoneDiscovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
  static func candidates(_ discovered: [String], saved: String?) -> [String] {
    var seen = Set<String>()
    return (discovered + [saved].compactMap { $0 }).filter {
      CableOffer.validIP($0) && seen.insert($0).inserted
    }
  }
  var onResolved: (() -> Void)?
  func netServiceDidResolveAddress(_ sender: NetService) {
    if services.contains(where: { $0 === sender }) { onResolved?() }
  }
  private var browser: NetServiceBrowser?
  private var services = [NetService]()
  var addresses: [String] {
    services.flatMap { $0.addresses ?? [] }.compactMap { data in
      guard data.count >= MemoryLayout<sockaddr_in>.size else { return nil }
      var address = data.withUnsafeBytes { $0.loadUnaligned(as: sockaddr_in.self) }
      guard address.sin_family == AF_INET else { return nil }
      var host = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
      guard inet_ntop(AF_INET, &address.sin_addr, &host, socklen_t(host.count)) != nil else {
        return nil
      }
      let ip = String(cString: host)
      return CableOffer.validIP(ip) ? ip : nil
    }
  }
  func start() {
    guard browser == nil else { return }
    browser = NetServiceBrowser()
    browser?.delegate = self
    browser?.searchForServices(ofType: "_lightspeed._tcp.", inDomain: "local.")
  }
  func stop() {
    browser?.stop()
    browser = nil
    services.forEach { $0.stop() }
    services.removeAll()
  }
  func netServiceBrowser(
    _ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool
  ) {
    guard browser === self.browser else { return }
    services.append(service)
    service.delegate = self
    service.resolve(withTimeout: 5)
  }
  func netServiceBrowser(
    _ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool
  ) {
    services.removeAll { $0 == service }
  }
}

private let hybridMinimum: UInt64 = 2 * 1024 * 1024

// Only worker zero owns MTP. Keep small files parallel, then let that worker
// stripe each large file across both links, including the last file in a batch.
struct FileSchedule<File: PlannedFile> {
  let files: [File]
  let parallelCount: Int
  var workers: Int { max(1, min(3, parallelCount)) }
  private(set) var next = 0

  init(_ input: [File], hybrid: Bool) {
    if hybrid {
      let small = input.filter { $0.item.size < hybridMinimum }
      parallelCount = small.count
      files = small + input.filter { $0.item.size >= hybridMinimum }
    } else {
      files = input
      parallelCount = input.count
    }
  }

  mutating func claim(worker: Int, packed: Bool) -> Range<Int>? {
    guard next < files.count, worker == 0 || next < parallelCount else { return nil }
    let first = next
    var budget = 2 * 1024 * 1024
    if packed {
      while next < parallelCount, next - first < 50 {
        let size = files[next].item.size
        guard size <= 256 * 1024, Int(size) + 4134 <= budget else { break }
        budget -= Int(size) + 4134
        next += 1
      }
    }
    if next == first { next += 1 }
    return first..<next
  }
}

// A worker owns one TLS connection. Never share a Wire's request/response stream between workers.
extension Wireless {
  func sendFiles(
    _ files: [UploadFile], _ folders: [(name: String, parent: Int)], _ parent: UInt32,
    _ title: String, _ control: CopyControl
  )
    throws
  {
    let packed = try supports("batch1")
    var ids = [parent]
    let initialFolders = control.folders
    var pathsFrame = Data()
    for (i, folder) in folders.enumerated() {
      try control.checkpoint()
      let id = ids[folder.parent]
      if packed {
        let path = try child(id, folder.name)
        try appendPath(path, to: &pathsFrame)
        ids.append(identifier(path))
        if (i + 1).isMultiple(of: 50) || i + 1 == folders.count {
          try wire.call("batch1", offset: 1, data: pathsFrame, timeout: 60)
          pathsFrame.removeAll(keepingCapacity: true)
          control.folders = initialFolders + i + 1
        }
      } else {
        ids.append(try mkdir(folder.name, id))
        control.folders += 1
      }
    }
    try Recovery.prepare(
      try files.map { file in
        guard let url = file.item.url else { throw Failure("Source unavailable.") }
        return (url, try child(ids[file.folder], file.item.name), file.item.size)
      }, upload: true, title: title, link: self, gate: control)
    try runFiles(
      files, title, control, packed: packed,
      single: { worker, file, gate in
        try worker.send(file.item, ids[file.folder], control: gate)
      },
      group: { worker, files, gate in
        try worker.sendBatch(files, ids, gate)
      })
  }

  func hello(timeout: Double) throws {
    let response = try wire.call("hello", to: readyInfo, timeout: timeout)
    capabilities = Set(
      String(decoding: response, as: UTF8.self).components(separatedBy: "\n").dropFirst(2))
  }

  func supports(_ feature: String) throws -> Bool {
    if !alive { return false }
    if let capabilities { return capabilities.contains(feature) }
    do {
      try hello(timeout: 18)
    } catch let error as WireError {
      guard !error.stopped, usb.connected else { throw error }
      alive = false
      return false
    }
    return capabilities?.contains(feature) == true
  }

  func reportSent(_ item: Entry) {
    guard alive, let remotePath = try? path(item.id) else { return }
    _ = try? wire.call("status", remotePath, to: "sent,0,0,1", offset: item.size, timeout: 2)
  }

  func receiveFiles(_ files: [DownloadFile], _ title: String, _ control: CopyControl) throws {
    try runFiles(
      files, title, control, packed: supports("fetch1"),
      single: { worker, file, gate in
        let temp = try file.stage(gate.journal) { try worker.receive(file.item, $0, control: gate) }
        try file.publish(temp)
        worker.reportSent(file.item)
      },
      group: { worker, files, gate in
        try worker.receiveBatch(files, gate)
      })
  }

  private func receiveBatch(_ files: ArraySlice<DownloadFile>, _ gate: CopyControl) throws {
    var frame = Data()
    var size = 0
    for file in files {
      try appendPath(path(file.item.id), to: &frame)
      withUnsafeBytes(of: UInt32(file.item.size).bigEndian) { frame.append(contentsOf: $0) }
      size += Int(file.item.size)
    }
    let response = try wire.call("fetch1", data: frame, timeout: 60)
    guard response.count == size + files.count * 32 else {
      throw Failure("Incomplete download batch.")
    }
    var offset = response.startIndex
    for file in files {
      try gate.checkpoint()
      let expected = response[offset..<(offset + 32)]
      offset += 32
      let end = offset + Int(file.item.size)
      if let record = gate.journal?.files.first(where: { $0.url == file.target }),
        digest(Data(response[offset..<end])).lowercased() != record.hash
      {
        throw Failure("Source changed during download.")
      }
      let temp = try file.stage { url in
        try response[offset..<end].write(to: url, options: .withoutOverwriting)
        guard SHA256.hash(data: try Data(contentsOf: url)).elementsEqual(expected) else {
          throw Failure("Checksum mismatch for “\(file.item.name)”.")
        }
      }
      try file.publish(temp)
      offset = end
    }
    if let first = files.first, let name = try? path(first.item.id) {
      _ = try? wire.call("sentBatch", name, offset: UInt64(size), count: files.count, timeout: 2)
    }
  }

  private func runFiles<File: PlannedFile>(
    _ files: [File], _ title: String, _ control: CopyControl,
    packed: Bool, single: (Wireless, File, CopyControl) throws -> Void,
    group transferGroup: (Wireless, ArraySlice<File>, CopyControl) throws -> Void
  ) throws {
    let hybrid = usb.connected
    var schedule = FileSchedule(files, hybrid: hybrid)
    let files = schedule.files
    let workers = alive ? schedule.workers : 1
    let progress = SelectionProgress(files, title, control, workers: workers)
    let lock = NSLock()
    var retry = [Range<Int>]()
    var failure: Error?
    func claim(_ index: Int) -> Range<Int>? {
      lock.withLock {
        guard failure == nil, retry.isEmpty else { return nil }
        return schedule.claim(worker: index, packed: packed)
      }
    }
    let snapshot = pathLock.withLock { paths }
    DispatchQueue.concurrentPerform(iterations: workers) { index in
      let worker: Wireless
      if index == 0 {
        worker = self
      } else {
        worker = Wireless(Wire(wire.ip, wire.pin, wire.token))
        worker.paths = snapshot
      }
      defer { if index != 0 { worker.wire.close() } }
      let gate = progress.worker(index)
      var pending = claim(index)
      do {
        while let range = pending {
          try gate.checkpoint()
          let group = files[range]
          let size = group.reduce(UInt64(0)) { $0 + $1.item.size }
          let wired: UInt64 = try autoreleasepool {
            if packed && worker.alive && files[range.lowerBound].item.size <= 256 * 1024 {
              try transferGroup(worker, group, gate)
              return 0
            }
            var sent: UInt64 = 0
            for file in group {
              try single(worker, file, gate)
              sent += worker.lastUSB
            }
            return sent
          }
          progress.finish(index, files: range.count, usb: wired, wifi: size - wired)
          pending = claim(index)
        }
      } catch let error as WireError where hybrid && !error.stopped {
        if let pending { lock.withLock { retry.append(pending) } }
      } catch {
        lock.withLock { if failure == nil { failure = error } }
      }
    }
    defer {
      control.copied += progress.done
      lastUSB = progress.usb
      lastWiFi = progress.wifi
    }
    if let failure { throw failure }
    // Drain all Wi-Fi workers before reusing the sole MTP session. send() checks for
    // an existing destination in case the phone published before the reply was lost.
    if !retry.isEmpty {
      guard usb.connected else { throw CopyInterruption.disconnected }
      alive = false
      progress.discardInFlight()
      let gate = progress.worker(0)
      for range in retry + [schedule.next..<files.count] {
        for file in files[range] {
          try gate.checkpoint()
          try autoreleasepool { try single(self, file, gate) }
          progress.finish(0, files: 1, usb: file.item.size, wifi: 0)
        }
      }
    }
  }

  private func appendPath(_ name: String, to frame: inout Data) throws {
    let path = Data(name.utf8)
    guard path.count <= 4096 else { throw Failure("Destination path too long.") }
    withUnsafeBytes(of: UInt16(path.count).bigEndian) { frame.append(contentsOf: $0) }
    frame.append(path)
  }

  private func sendBatch(_ files: ArraySlice<UploadFile>, _ ids: [UInt32], _ gate: CopyControl)
    throws
  {
    var frame = Data()
    for file in files {
      try gate.checkpoint()
      let item = file.item
      try appendPath(child(ids[file.folder], item.name), to: &frame)
      let fd = try openSource(item)
      defer { Darwin.close(fd) }
      var data = Data(count: Int(item.size))
      if !data.isEmpty {
        let n = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress!, $0.count, 0) }
        guard n == data.count else { throw Failure("Source file changed.") }
      }
      withUnsafeBytes(of: UInt32(item.size).bigEndian) { frame.append(contentsOf: $0) }
      if let record = gate.journal?.files.first(where: { $0.url == item.url }),
        digest(data).lowercased() != record.hash
      {
        throw Failure("Source changed during upload.")
      }
      frame.append(contentsOf: SHA256.hash(data: data))
      frame.append(data)
    }
    try gate.checkpoint()
    try wire.call("batch1", data: frame, timeout: 60)
  }
}
