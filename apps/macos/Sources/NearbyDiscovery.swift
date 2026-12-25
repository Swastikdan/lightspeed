import Foundation
import Network

extension NearbyService {
  static func localIP(_ ip: String) -> Bool {
    guard let address = IPv4Address(ip) else { return false }
    let value = address.rawValue.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    return ls_nearby_ipv4(value) != 0
  }
  func listen(on endpoint: NWEndpoint? = nil) throws {
    let params = identity.parameters()
    params.requiredLocalEndpoint = endpoint
    let server = try NWListener(using: params, on: endpoint == nil ? NearbyService.port : .any)
    server.stateUpdateHandler = { [weak self] state in
      if case .failed(let error) = state {
        self?.status("Nearby unavailable: " + error.localizedDescription)
      }
    }
    server.newConnectionHandler = { [weak self] conn in
      guard let self, !hidden, !receiving, case .hostPort(let host, _) = conn.endpoint,
        case .ipv4(let address) = host
      else { conn.cancel(); return }
      let ip = address.rawValue.map(String.init).joined(separator: ".")
      guard Self.localIP(ip) else { conn.cancel(); return }
      receiving = true
      DispatchQueue.global(qos: .userInitiated).async { [self] in
        defer { conn.cancel(); self.state.async { self.receiving = false } }
        do {
          try self.receive(NearbyChannel(conn, identity: self.identity, pin: nil), ip: ip)
        } catch {
          self.status("Nearby receive: " + error.localizedDescription)
        }
      }
    }
    listener = server
    server.start(queue: state)
  }
  private func interfaces() -> [(String, String)] {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let head else { return [] }
    defer { freeifaddrs(head) }
    var results = [(String, String)]()
    for item in sequence(first: head, next: { $0.pointee.ifa_next }) {
      guard let address = item.pointee.ifa_addr, address.pointee.sa_family == AF_INET,
        let mask = item.pointee.ifa_netmask
      else { continue }
      let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
      let bits = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
        $0.pointee.sin_addr.s_addr
      }
      let text = Self.ipString(ip)
      if CableOffer.validIP(text) {
        results.append((text, Self.ipString(in_addr(s_addr: ip.s_addr | ~bits))))
      }
    }
    return results
  }
  private static func ipString(_ address: in_addr) -> String {
    var value = address
    var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
    return String(cString: inet_ntop(AF_INET, &value, &buffer, socklen_t(buffer.count)))
  }
  func list() {
    var peers = [NearbyDevice]()
    for (id, peer) in devices {
      let online =
        ls_peer_returned(
          0, UInt64(max(0, Date().timeIntervalSince(seen[id] ?? .distantPast) * 1000))) == 0
      if !peer.Known && !online { devices[id] = nil; seen[id] = nil; continue }
      peers.append(
        NearbyDevice(ID: id, Name: peer.Name, IP: peer.IP, Online: online, Known: peer.Known))
    }
    peers.sort { $0.Known != $1.Known ? $0.Known : $0.Name + $0.ID < $1.Name + $1.ID }
    emit(
      .peers(peers, hidden, interfaces().map { $0.0 }.joined(separator: " · "), automaticReceivers))
  }
  func broadcast() {
    announce("255.255.255.255", query: false)
    for (_, ip) in interfaces() { announce(ip, query: false) }
  }
  func announce(_ ip: String, query: Bool) {
    guard !hidden, let fd = discovery?.handle else { return }
    let record = Array(identity.id.utf8) + [UInt8(query ? 1 : 0)] + Array(name.utf8)
    var bytes = [UInt8](repeating: 0, count: 1024)
    let size = ls_beacon(1, record, record.count, &bytes, 1024)
    guard size > 0 else { return }
    var target = sockaddr_in()
    target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    target.sin_family = sa_family_t(AF_INET)
    target.sin_port = Self.port.rawValue.bigEndian
    guard inet_pton(AF_INET, ip, &target.sin_addr) == 1 else { return }
    bytes.withUnsafeBytes { raw in
      withUnsafePointer(to: &target) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          _ = sendto(
            Int32(fd), raw.baseAddress, size, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
      }
    }
  }
  func discover() {
    let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = Self.port.rawValue.bigEndian
    var yes: Int32 = 1
    let bound = withUnsafePointer(to: &address) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bound == 0,
      setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size)) == 0
    else {
      if fd >= 0 { close(fd) }
      status("Discovery unavailable. Check for another running copy of Lightspeed.")
      return
    }
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: state)
    source.setCancelHandler { close(fd) }
    source.setEventHandler { [weak self] in self?.readBeacon(fd) }
    discovery = source
    source.resume()
  }
  private func readBeacon(_ fd: Int32) {
    var source = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    var bytes = [UInt8](repeating: 0, count: 1025)
    let count = withUnsafeMutablePointer(to: &source) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        recvfrom(fd, &bytes, 1025, MSG_DONTWAIT, $0, &length)
      }
    }
    let ip = Self.ipString(source.sin_addr)
    guard count > 0, Self.localIP(ip) else { return }
    var record = [UInt8](repeating: 0, count: 1024)
    let size = ls_beacon(0, bytes, count, &record, 1024)
    guard size > 65 else { return }
    let id = String(decoding: record.prefix(64), as: UTF8.self)
    let name = Self.label(String(decoding: record[65..<size], as: UTF8.self))
    guard id != identity.id, !name.isEmpty else { return }
    let old = devices[id]
    guard old != nil || devices.count < 128 else { return }
    let known = old?.Known == true
    let elapsed = max(0, Date().timeIntervalSince(seen[id] ?? .distantPast) * 1000)
    let returned = ls_peer_returned(old?.IP != ip ? 1 : 0, UInt64(elapsed)) != 0
    devices[id] = NearbyDevice(
      ID: id, Name: known ? old?.Name ?? "" : name, IP: ip, Online: true,
      Known: known)
    seen[id] = Date()
    if record[64] != 0 || old == nil { announce(ip, query: false) }
    if returned { list(); if known { work(returned: id) } }
  }
}
