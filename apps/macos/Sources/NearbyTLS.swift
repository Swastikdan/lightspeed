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
  let identity: sec_identity_t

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
      let local = sec_identity_create(pair)
    else { throw NearbyFailure("Cannot load Nearby identity") }
    id = nearbyHash(stored.Cert)
    identity = local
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

  func parameters(pin: String?) -> NWParameters {
    let tls = NWProtocolTLS.Options()
    let options = tls.securityProtocolOptions
    sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
    sec_protocol_options_set_local_identity(options, identity)
    sec_protocol_options_set_peer_authentication_required(options, true)
    sec_protocol_options_set_tls_resumption_enabled(options, false)
    sec_protocol_options_set_verify_block(
      options,
      { _, trust, finish in
        let chain =
          SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue())
          as? [SecCertificate]
        guard let cert = chain?.first else { finish(false); return }
        finish(pin == nil || nearbyHash(SecCertificateCopyData(cert) as Data) == pin)
      }, DispatchQueue.global())
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    let parameters = NWParameters(tls: tls, tcp: tcp)
    (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
    return parameters
  }
}

final class NearbyChannel {
  let connection: NWConnection
  init(_ connection: NWConnection) { self.connection = connection }
  deinit { connection.cancel() }

  func handshake() throws -> (String, String) {
    let ready = DispatchSemaphore(value: 0)
    connection.stateUpdateHandler = { state in
      switch state {
      case .ready, .failed, .cancelled, .waiting: ready.signal()
      default: break
      }
    }
    connection.start(queue: DispatchQueue(label: "Lightspeed.Nearby.TLS", qos: .userInitiated))
    guard ready.wait(timeout: .now() + 12) == .success, case .ready = connection.state,
      let tls = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
    else { throw Failure("Nearby connection failed") }
    let metadata = tls.securityProtocolMetadata
    var peer: String?
    sec_protocol_metadata_access_peer_certificate_chain(metadata) { cert in
      if peer == nil {
        peer = nearbyHash(
          SecCertificateCopyData(sec_certificate_copy_ref(cert).takeRetainedValue()) as Data)
      }
    }
    let label = "lightspeed-nearby-1"
    guard let peer,
      let secret = sec_protocol_metadata_create_secret(metadata, label.utf8.count, label, 4)
    else { throw Failure("Cannot authenticate Nearby connection") }
    let code = Data(secret as DispatchData).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    return (peer, approvalCode(code))
  }

  func read(_ count: Int, timeout: Int = 90) throws -> Data {
    let gate = DispatchSemaphore(value: 0)
    var result: Data?
    connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in
      result = data
      gate.signal()
    }
    guard gate.wait(timeout: .now() + Double(timeout)) == .success, let result,
      result.count == count
    else {
      throw Failure("Nearby connection interrupted")
    }
    return result
  }
  func write(_ data: Data) throws {
    let gate = DispatchSemaphore(value: 0)
    var failure: NWError?
    connection.send(
      content: data,
      completion: .contentProcessed { error in
        failure = error; gate.signal()
      })
    guard gate.wait(timeout: .now() + 90) == .success, failure == nil else {
      throw Failure("Nearby send interrupted")
    }
  }
  func send<T: Encodable>(_ value: T) throws {
    let bytes = try JSONEncoder().encode(value)
    guard bytes.count <= 16 << 20 else { throw NearbyFailure("Selection metadata exceeds 16 MiB") }
    try write(withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { Data($0) } + bytes)
  }
  func receive<T: Decodable>(_ type: T.Type, limit: Int = 4096) throws -> T {
    let size = try read(4, timeout: 180).reduce(0) { $0 << 8 | Int($1) }
    guard size > 0, size <= limit else { throw NearbyFailure("Invalid Nearby message length") }
    return try JSONDecoder().decode(type, from: read(size, timeout: 180))
  }
}

func approvalCode(_ code: UInt32) -> String { String(format: "%06u", ls_approval_code(code)) }
