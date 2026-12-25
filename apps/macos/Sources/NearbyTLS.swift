import CryptoKit
import Foundation
import Network
import Security

struct NearbyFailure: LocalizedError {
  let errorDescription: String?
  init(_ text: String) { errorDescription = text }
}

func nearbyHash(_ data: Data) -> String {
  SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

struct NearbyIdentity {
  struct Credentials: Codable {
    let Key, Cert: Data
  }
  let id: String
  let credentials: Credentials

  init(at file: URL) throws {
    let stored: Credentials
    if FileManager.default.fileExists(atPath: file.path) {
      stored = try JSONDecoder().decode(Credentials.self, from: Data(contentsOf: file))
    } else {
      stored = try Self.generate()
      try JSONEncoder().encode(stored).write(to: file, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    let key = try P256.Signing.PrivateKey(derRepresentation: stored.Key)
    let attributes =
      [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate]
      as CFDictionary
    guard let privateKey = SecKeyCreateWithData(key.x963Representation as CFData, attributes, nil),
      let certificate = SecCertificateCreateWithData(nil, stored.Cert as CFData),
      let pair = SecIdentityCreate(nil, certificate, privateKey),
      sec_identity_create(pair) != nil
    else { throw NearbyFailure("Cannot load Nearby identity") }
    id = nearbyHash(stored.Cert)
    credentials = stored
  }

  // Self-signed P-256 certificate. Nearby authenticates the exact DER fingerprint.
  private static func generate() throws -> Credentials {
    let key = P256.Signing.PrivateKey()
    func der(_ tag: UInt8, _ value: Data) -> Data {
      let n = value.count
      let length: [UInt8] =
        n < 128 ? [UInt8(n)] : n < 256 ? [129, UInt8(n)] : [130, UInt8(n >> 8), UInt8(n & 255)]
      return Data([tag] + length) + value
    }
    let algorithm = Data([0x30, 10, 6, 8, 0x2a, 0x86, 0x48, 0xce, 0x3d, 4, 3, 2])
    let name = der(
      48, der(49, der(48, Data([6, 3, 85, 4, 3]) + der(12, Data("Lightspeed Nearby".utf8)))))
    let validity = der(
      48, der(23, Data("200101000000Z".utf8)) + der(24, Data("20991231235959Z".utf8)))
    let version = Data([0xa0, 3, 2, 1, 2, 2, 1, 1])
    let tbs = der(
      48, version + algorithm + name + validity + name + key.publicKey.derRepresentation)
    let signature = try key.signature(for: tbs).derRepresentation
    let cert = der(48, tbs + algorithm + der(3, Data([0]) + signature))
    // SEC1 encoding is shared with previous versions and the Go peers.
    let curve = Data([0xa0, 10, 6, 8, 0x2a, 0x86, 0x48, 0xce, 0x3d, 3, 1, 7])
    let point = der(0xa1, der(3, Data([0]) + key.publicKey.x963Representation))
    return Credentials(
      Key: der(48, Data([2, 1, 1]) + der(4, key.rawRepresentation) + curve + point), Cert: cert)
  }

  func parameters() -> NWParameters {
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    // The Rust session encrypts every byte written to this transport.
    let parameters = NWParameters(tls: nil, tcp: tcp)
    (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
    return parameters
  }
}

final class NearbyChannel {
  let connection: NWConnection
  private let session: UnsafeMutableRawPointer
  private var inbound = Data()
  private var scratch = Data(count: 272 << 10)

  init(_ connection: NWConnection, identity: NearbyIdentity, pin: String?) throws {
    self.connection = connection
    if let pin, !validNearbyID(pin) { throw NearbyFailure("Invalid peer identity") }
    let stored = identity.credentials
    let peer = Array((pin ?? "").utf8)
    let handle = stored.Cert.withUnsafeBytes { cert in
      stored.Key.withUnsafeBytes { key in
        peer.withUnsafeBufferPointer { expected in
          ls_peer_new(
            cert.bindMemory(to: UInt8.self).baseAddress, cert.count,
            key.bindMemory(to: UInt8.self).baseAddress, key.count,
            pin == nil ? nil : expected.baseAddress)
        }
      }
    }
    guard let handle else { throw NearbyFailure("Cannot load Nearby identity") }
    session = handle
  }

  deinit {
    connection.cancel()
    ls_peer_free(session)
  }

  // One worker owns the session. Cancellation only touches NWConnection.
  private func input(_ operation: Int, _ data: Data, offset: Int = 0) throws -> Int {
    let used = data.withUnsafeBytes { bytes in
      ls_peer_io(
        session, UInt32(operation),
        UnsafeMutablePointer(mutating: bytes.bindMemory(to: UInt8.self).baseAddress! + offset),
        bytes.count - offset)
    }
    guard used > 0 else { throw Failure("Nearby authentication or transfer failed") }
    return Int(used)
  }

  private func output(_ operation: Int, _ data: inout Data, offset: Int = 0) throws -> Int {
    let count = data.withUnsafeMutableBytes { bytes in
      ls_peer_io(
        session, UInt32(operation), bytes.bindMemory(to: UInt8.self).baseAddress! + offset,
        bytes.count - offset)
    }
    guard count >= 0 else { throw Failure("Nearby TLS interrupted") }
    return Int(count)
  }

  private func flush() throws {
    while true {
      let n = try output(Int(LS_DRAIN), &scratch)
      if n == 0 { return }
      let gate = DispatchSemaphore(value: 0)
      var failure: NWError?
      connection.send(
        content: scratch.prefix(n),
        completion: .contentProcessed { error in
          failure = error
          gate.signal()
        })
      guard gate.wait(timeout: .now() + 90) == .success, failure == nil else {
        throw Failure("Nearby send interrupted")
      }
    }
  }

  private func feed(until deadline: DispatchTime) throws {
    if inbound.isEmpty {
      let gate = DispatchSemaphore(value: 0)
      var result: Data?
      connection.receive(minimumIncompleteLength: 1, maximumLength: 256 << 10) {
        data, _, _, _ in
        result = data
        gate.signal()
      }
      guard gate.wait(timeout: deadline) == .success, let result, !result.isEmpty else {
        throw Failure("Nearby connection interrupted")
      }
      inbound = result
    }
    let n = try input(Int(LS_FEED), inbound)
    inbound.removeFirst(n)
    try flush()
  }

  func handshake() throws -> (String, String) {
    let deadline = DispatchTime.now() + 12
    let ready = DispatchSemaphore(value: 0)
    connection.stateUpdateHandler = { state in
      switch state {
      case .ready, .failed, .cancelled, .waiting: ready.signal()
      default: break
      }
    }
    connection.start(queue: DispatchQueue(label: "Lightspeed.Nearby.TLS", qos: .userInitiated))
    guard ready.wait(timeout: deadline) == .success, case .ready = connection.state else {
      throw Failure("Nearby connection failed")
    }
    try flush()
    var result = Data(count: 68)
    while try output(Int(LS_IDENTITY), &result) == 0 { try feed(until: deadline) }
    let peer = String(decoding: result.prefix(64), as: UTF8.self)
    let code = result.suffix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    return (peer, approvalCode(code))
  }

  func read(_ count: Int, timeout: Int = 90) throws -> Data {
    let deadline = DispatchTime.now() + timeout
    var data = Data(count: count)
    var offset = 0
    while offset < count {
      let n = try output(Int(LS_READ), &data, offset: offset)
      if n == 0 { try feed(until: deadline) }
      offset += n
    }
    return data
  }

  func write(_ data: Data) throws {
    var offset = 0
    while offset < data.count {
      offset += try input(Int(LS_WRITE), data, offset: offset)
      try flush()
    }
  }

  func send<T: Encodable>(_ value: T) throws {
    let bytes = try JSONEncoder().encode(value)
    var header = [UInt8](repeating: 0, count: 4)
    guard !bytes.isEmpty, ls_frame_header(&header, UInt32(clamping: bytes.count), 16 << 20) != 0
    else {
      throw NearbyFailure("Selection metadata exceeds 16 MiB")
    }
    try write(Data(header) + bytes)
  }
  func receive<T: Decodable>(_ type: T.Type, limit: Int = 4096) throws -> T {
    var header = Array(try read(4, timeout: 180))
    guard header.count == 4 else { throw NearbyFailure("Incomplete frame") }
    let size = Int(ls_frame_header(&header, 0, UInt32(clamping: limit)))
    guard size > 0 else {
      throw NearbyFailure("Invalid Nearby message length")
    }
    return try JSONDecoder().decode(type, from: read(size, timeout: 180))
  }
}

func approvalCode(_ code: UInt32) -> String { String(format: "%06u", ls_approval_code(code)) }
