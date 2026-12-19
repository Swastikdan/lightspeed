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
  private let queue = DispatchQueue(label: "ferry.tls")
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
      let fields = [
        op, token, Data(path.utf8).base64EncodedString(), Data(to.utf8).base64EncodedString(),
        String(offset), String(data?.count ?? count),
      ]
      let header = Data(fields.joined(separator: "\n").utf8)
      var frame = withUnsafeBytes(of: UInt32(header.count).bigEndian) { Data($0) }
      frame.append(header)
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
      guard abs(n) <= 64 * 1024 * 1024 else { throw WireError("Unexpected Wi-Fi response.") }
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
  private var paths: [UInt32: String] = [.max: ""]
  private var ids = [String: UInt32]()
  private var next: UInt32 = 0
  private(set) var trusted = false
  var marker = ""
  var lastUSB: UInt64 = 0, lastWiFi: UInt64 = 0
  var readyInfo: String { "ready,\(lastUSB),\(lastWiFi),\(usb.connected ? 2:1)" }
  var alive = true
  var stoppedByHost: Bool { wire.isStoppedByHost }
  init(_ wire: Wire) { self.wire = wire }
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
    guard fields.count == 3, fields[1].hasPrefix("Ferry-Link-"),
      ["trusted", "once"].contains(fields[2]), !resume || fields[2] == "trusted"
    else {
      throw Failure("Invalid phone response.")
    }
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
    guard let p = paths[id] else { throw Failure("Folder changed. Refresh and try again.") }
    return p
  }
  func child(_ parent: UInt32, _ name: String) throws -> String {
    try validate(name)
    let base = try path(parent)
    return base.isEmpty ? name : base + "/" + name
  }
  func identifier(_ path: String) -> UInt32 {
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
    let text = String(decoding: try wire.call("list", path(parent)), as: UTF8.self)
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
    ids[source] = nil
    ids[dest] = id
    paths[id] = dest
  }
  func remove(_ id: UInt32) throws {
    let source = try path(id)
    guard !source.isEmpty else { throw Failure("Cannot delete shared storage.") }
    try wire.call("remove", source)
    paths[id] = nil
    ids[source] = nil
  }
  func send(_ item: Entry, _ parent: UInt32, control: CopyControl?) throws {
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
      return
    }
    guard let url = item.url else { throw Failure("Source unavailable.") }
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw Failure("Cannot open file.") }
    defer { Darwin.close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == item.size else {
      throw Failure("Source changed. Try again.")
    }
    let temp = "Ferry-\(UUID()).part"
    let staging = try child(parent, temp)
    let dest = try child(parent, item.name)
    var object: UInt32?
    if usb.connected, item.size >= 2 * 1024 * 1024, let folder = try? usb.folderID(path(parent)) {
      object = try? usb.stage(temp, folder, fd, size: item.size)
    }
    if object == nil {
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
      try copy(item, fd, staging, object, true, control)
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
  func receive(_ item: Entry, _ url: URL, control: CopyControl?) throws {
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
      return
    }
    let fd = open(url.path, O_CREAT | O_EXCL | O_RDWR, 0o600)
    guard fd >= 0 else { throw Failure("Cannot create download.") }
    defer { Darwin.close(fd) }
    let source = try path(item.id)
    var object: UInt32?
    if usb.connected, item.size >= 2 * 1024 * 1024 {
      let parent = source.lastIndex(of: "/").map { String(source[..<$0]) } ?? ""
      if let folder = try? usb.folderID(parent) {
        object = try? usb.list(folder).first {
          $0.name == item.name && !$0.directory && $0.size == item.size
        }?.id
      }
    }
    do {
      try copy(item, fd, source, object, false, control)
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
  static func fingerprint(_ ip: String) throws -> String {
    let tls = NWProtocolTLS.Options()
    let q = DispatchQueue(label: "ferry.certificate")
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
    guard gate.wait(timeout: .now() + 5) == .success, let data = result.data else {
      throw Failure("No response. Check Start sharing and the Wi-Fi address.")
    }
    return digest(data)
  }
  static func code(_ pin: String, _ token: String) -> String {
    let value = SHA256.hash(data: Data((pin + token).utf8)).prefix(3).reduce(0) {
      ($0 << 8) + Int($1)
    }
    return String(format: "%04d", value % 10000)
  }
}

// Bonjour only provides candidate addresses. Wire verifies the saved certificate before
// sending any credentials, even when multiple phones advertise the same service.
final class PhoneDiscovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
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
