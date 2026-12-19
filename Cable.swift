import Foundation

struct CableOffer {
  let address: String
  let fingerprint: String
  let marker: String
  static func validIP(_ ip: String) -> Bool {
    let parts = ip.split(separator: ".").compactMap { UInt8($0) }
    guard parts.count == 4, parts.map({ String($0) }).joined(separator: ".") == ip else {
      return false
    }
    return parts[0] == 10 || (parts[0] == 192 && parts[1] == 168)
      || (parts[0] == 172 && (16...31).contains(parts[1]))
  }
  init?(_ bytes: Data, name: String) {
    let fields = String(decoding: bytes, as: UTF8.self).components(separatedBy: "\n")
    guard fields.count == 4, fields[0] == "FERRY2", Self.validIP(fields[1]),
      fields[2].utf8.count == 64,
      fields[2].allSatisfy({ $0.isHexDigit }), fields[3] == name,
      name.hasPrefix("Ferry-Link-"), name.hasSuffix(".txt"),
      UUID(uuidString: String(name.dropFirst(11).dropLast(4))) != nil
    else { return nil }
    address = fields[1]
    fingerprint = fields[2]
    marker = name
  }
  func proof(_ token: String) -> String { digest(Data((marker + token).utf8)).lowercased() }
}
extension Phone {
  func offer() throws -> CableOffer? {
    let folder = try folderID("Download")
    let files = try list(folder)
    let markers = files.filter {
      $0.name.hasPrefix("Ferry-Link-") && $0.name.hasSuffix(".txt") && (120...256).contains($0.size)
        && !$0.directory
    }.sorted { $0.id > $1.id }
    for file in markers.prefix(4) {
      let url = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? fm.removeItem(at: url) }
      try receive(file, url)
      if let offer = CableOffer(try Data(contentsOf: url), name: file.name) { return offer }
    }
    if files.contains(where: {
      $0.name.hasPrefix("Ferry-Link-") && $0.name.hasSuffix(".txt") && $0.size == 51
        && UUID(uuidString: String($0.name.dropFirst(11).dropLast(4))) != nil
    }) {
      throw Failure("Update Twinport on Android to 1.3 or later, then tap Start sharing.")
    }
    return nil
  }
  func pairCable(_ offer: CableOffer, token: String) throws -> (Wireless, String) {
    let wire = Wire(offer.address, offer.fingerprint, token)
    _ = try wire.start()
    let proof = offer.proof(token)
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: dir) }
    let file = dir.appendingPathComponent("Ferry-USB-" + proof + ".txt")
    try Data(proof.utf8).write(to: file)
    let folder = try folderID("Download")
    try send(local(file), folder)
    let link = Wireless(wire)
    do {
      let name = try link.connect(cable: true)
      guard link.marker == offer.marker else { throw Failure("Phone sharing session changed.") }
      return (link, name)
    } catch {
      if let receipt = try? list(folder).first(where: {
        $0.name == file.lastPathComponent && $0.size == 64
      }) {
        try? remove([receipt], parent: folder)
      }
      throw error
    }
  }
}
