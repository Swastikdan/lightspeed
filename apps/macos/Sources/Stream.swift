import Foundation
import Network
import Security
import UniformTypeIdentifiers

protocol StreamReader: AnyObject {
  func read(path: String, offset: UInt64, count: Int) throws -> Data
  func close()
}

private final class WireStreamReader: StreamReader {
  private let wire: Wire
  init(ip: String, pin: String, authToken: String) {
    self.wire = Wire(ip, pin, authToken)
  }
  func read(path: String, offset: UInt64, count: Int) throws -> Data {
    try wire.call("read", path, offset: offset, count: count, timeout: 30)
  }
  func close() {
    wire.close()
  }
}

// Loopback-only HTTP Range server so QuickTime, VLC, Preview, or Safari can stream
// phone files directly over pinned TLS or USB MTP without downloading the whole file first.
final class StreamServer {
  struct EntryInfo {
    let remotePath: String
    let name: String
    let size: UInt64
    let mime: String
  }

  private final class ActiveStream {
    let id = UUID()
    let key: String
    let reader: StreamReader
    let conn: NWConnection
    var cancelled = false
    init(key: String, reader: StreamReader, conn: NWConnection) {
      self.key = key
      self.reader = reader
      self.conn = conn
    }
  }

  private let lock = NSLock()
  private var listener: NWListener?
  private var port: UInt16 = 0
  private var token = ""
  private var entries = [String: EntryInfo]()
  private var active = [String: [UUID: ActiveStream]]()
  private let queue = DispatchQueue(label: "lightspeed.stream", attributes: .concurrent)
  private let chunkSize: Int
  private let makeReader: () -> StreamReader
  private var stopped = false

  init(chunkSize: Int = 1024 * 1024, makeReader: @escaping () -> StreamReader) {
    self.chunkSize = max(64 * 1024, chunkSize)
    self.makeReader = makeReader
    var bytes = [UInt8](repeating: 0, count: 16)
    _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    self.token = bytes.map { String(format: "%02x", $0) }.joined()
  }

  convenience init(ip: String, pin: String, authToken: String) {
    self.init(chunkSize: 1024 * 1024) {
      WireStreamReader(ip: ip, pin: pin, authToken: authToken)
    }
  }

  func start() throws -> UInt16 {
    if let existing = lock.withLock({ port > 0 ? port : nil }) { return existing }
    let params = NWParameters.tcp
    params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    let lst = try NWListener(using: params)
    let gate = DispatchSemaphore(value: 0)
    final class ErrBox: @unchecked Sendable { var error: Error? }
    let errBox = ErrBox()
    lst.stateUpdateHandler = { [weak self] state in
      switch state {
      case .ready:
        if let p = lst.port?.rawValue {
          self?.lock.withLock { self?.port = p }
        }
        gate.signal()
      case .failed(let err):
        errBox.error = err
        gate.signal()
      case .cancelled:
        gate.signal()
      default:
        break
      }
    }
    lst.newConnectionHandler = { [weak self] conn in
      self?.handleConnection(conn)
    }
    lock.withLock { listener = lst }
    lst.start(queue: queue)
    guard gate.wait(timeout: .now() + 5) == .success else {
      lst.cancel()
      throw Failure("Couldn’t start local preview server.")
    }
    if let err = errBox.error { throw err }
    let bound = lock.withLock { port }
    guard bound > 0 else { throw Failure("Couldn’t bind local preview port.") }
    return bound
  }

  func register(remotePath: String, name: String, size: UInt64) throws -> URL {
    let bound = try start()
    let ext = (name as NSString).pathExtension
    let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    let key = UUID().uuidString.lowercased()
    lock.withLock {
      entries[key] = EntryInfo(remotePath: remotePath, name: name, size: size, mime: mime)
    }
    let encodedName =
      name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "file"
    guard let url = URL(string: "http://127.0.0.1:\(bound)/\(token)/\(key)/\(encodedName)") else {
      throw Failure("Couldn’t build stream URL.")
    }
    return url
  }

  func unregister(_ url: URL) {
    let segs = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    guard segs.count >= 2, segs[0] == token else { return }
    let key = segs[1]
    let toClose = lock.withLock { () -> [ActiveStream] in
      entries.removeValue(forKey: key)
      guard let sessions = active.removeValue(forKey: key) else { return [] }
      for session in sessions.values { session.cancelled = true }
      return Array(sessions.values)
    }
    for session in toClose {
      session.reader.close()
      session.conn.cancel()
    }
  }

  func stop() {
    let toClose = lock.withLock { () -> [ActiveStream] in
      stopped = true
      listener?.cancel()
      listener = nil
      port = 0
      entries.removeAll()
      let sessions = active.values.flatMap(\.values)
      for session in sessions { session.cancelled = true }
      active.removeAll()
      return Array(sessions)
    }
    for session in toClose {
      session.reader.close()
      session.conn.cancel()
    }
  }

  static func parseRange(_ header: String?, total: UInt64) -> ClosedRange<UInt64>? {
    guard let header else { return nil }
    let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.lowercased().hasPrefix("bytes=") else { return nil }
    let spec = String(trimmed.dropFirst(6)).split(separator: ",", maxSplits: 1).first ?? ""
    let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 2, total > 0 else { return nil }
    let startStr = parts[0].trimmingCharacters(in: .whitespaces)
    let endStr = parts[1].trimmingCharacters(in: .whitespaces)
    if startStr.isEmpty {
      guard let suffix = UInt64(endStr), suffix > 0 else { return nil }
      let len = min(suffix, total)
      return (total - len)...(total - 1)
    }
    guard let start = UInt64(startStr), start < total else { return nil }
    if endStr.isEmpty { return start...(total - 1) }
    guard let end = UInt64(endStr), end >= start else { return nil }
    return start...min(end, total - 1)
  }

  private func handleConnection(_ conn: NWConnection) {
    conn.start(queue: queue)
    readRequest(conn, buffer: Data())
  }

  private func readRequest(_ conn: NWConnection, buffer: Data) {
    var acc = buffer
    conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) {
      [weak self] data, _, isComplete, err in
      guard let self else {
        conn.cancel()
        return
      }
      if err != nil {
        conn.cancel()
        return
      }
      if let data { acc.append(data) }
      if let range = acc.range(of: Data("\r\n\r\n".utf8)) {
        let headerData = acc.subdata(in: 0..<range.lowerBound)
        self.dispatch(conn, headerText: String(decoding: headerData, as: UTF8.self))
      } else if isComplete || acc.count > 32768 {
        conn.cancel()
      } else {
        self.readRequest(conn, buffer: acc)
      }
    }
  }

  private func dispatch(_ conn: NWConnection, headerText: String) {
    let lines = headerText.components(separatedBy: "\r\n")
    guard let first = lines.first else {
      conn.cancel()
      return
    }
    let parts = first.split(separator: " ")
    guard parts.count >= 2 else {
      sendSimple(conn, status: "400 Bad Request")
      return
    }
    let method = String(parts[0]).uppercased()
    let rawPath = String(parts[1]).split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
    guard method == "GET" || method == "HEAD" else {
      sendSimple(conn, status: "405 Method Not Allowed")
      return
    }
    let segs = rawPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    guard segs.count >= 2, segs[0] == token else {
      sendSimple(conn, status: "403 Forbidden")
      return
    }
    let key = segs[1]
    let info = lock.withLock { entries[key] }
    guard let info else {
      sendSimple(conn, status: "404 Not Found")
      return
    }

    var headers = [String: String]()
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
      let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      headers[k] = v
    }

    let total = info.size
    let rangeHeader = headers["range"]
    var status = "200 OK"
    var start: UInt64 = 0
    var end: UInt64 = total > 0 ? total - 1 : 0
    var contentLength: UInt64 = total

    if let rangeHeader {
      guard let parsed = Self.parseRange(rangeHeader, total: total) else {
        let resp =
          "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(total)\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
        return
      }
      status = "206 Partial Content"
      start = parsed.lowerBound
      end = parsed.upperBound
      contentLength = end - start + 1
    }

    var resp = "HTTP/1.1 \(status)\r\n"
    resp += "Content-Type: \(info.mime)\r\n"
    resp += "Accept-Ranges: bytes\r\n"
    resp += "Content-Length: \(contentLength)\r\n"
    if status.hasPrefix("206") {
      resp += "Content-Range: bytes \(start)-\(end)/\(total)\r\n"
    }
    resp += "Cache-Control: no-store\r\n"
    resp += "Connection: close\r\n\r\n"

    let headerBytes = Data(resp.utf8)
    if method == "HEAD" || contentLength == 0 {
      conn.send(content: headerBytes, completion: .contentProcessed { _ in conn.cancel() })
      return
    }

    // Dedicated reader per active stream so seeking/playing never blocks browsing.
    let reader = makeReader()
    let session = ActiveStream(key: key, reader: reader, conn: conn)
    let accepted = lock.withLock { () -> Bool in
      guard !stopped, entries[key] != nil else { return false }
      active[key, default: [:]][session.id] = session
      return true
    }
    guard accepted else {
      reader.close()
      conn.cancel()
      return
    }
    conn.stateUpdateHandler = { [weak self] state in
      switch state {
      case .cancelled, .failed:
        self?.cancelSession(session)
      default:
        break
      }
    }
    conn.send(
      content: headerBytes,
      completion: .contentProcessed { [weak self] sendErr in
        guard let self, sendErr == nil else {
          self?.finishSession(session, sendComplete: false)
          return
        }
        self.streamChunks(
          session: session, path: info.remotePath, cursor: start, end: end)
      })
  }

  private func cancelSession(_ session: ActiveStream) {
    let shouldClose = lock.withLock { () -> Bool in
      if session.cancelled { return false }
      session.cancelled = true
      active[session.key]?.removeValue(forKey: session.id)
      if active[session.key]?.isEmpty == true { active.removeValue(forKey: session.key) }
      return true
    }
    if shouldClose {
      session.reader.close()
    }
  }

  private func finishSession(_ session: ActiveStream, sendComplete: Bool) {
    lock.withLock {
      session.cancelled = true
      active[session.key]?.removeValue(forKey: session.id)
      if active[session.key]?.isEmpty == true { active.removeValue(forKey: session.key) }
    }
    session.reader.close()
    if sendComplete {
      session.conn.send(
        content: nil, isComplete: true,
        completion: .contentProcessed { _ in session.conn.cancel() })
    } else {
      session.conn.cancel()
    }
  }

  private func streamChunks(
    session: ActiveStream, path: String, cursor: UInt64, end: UInt64
  ) {
    if lock.withLock({ stopped || session.cancelled }) {
      finishSession(session, sendComplete: false)
      return
    }
    if cursor > end {
      finishSession(session, sendComplete: true)
      return
    }
    let want = Int(min(UInt64(chunkSize), end - cursor + 1))
    let data: Data
    do {
      data = try session.reader.read(path: path, offset: cursor, count: want)
    } catch {
      finishSession(session, sendComplete: false)
      return
    }
    guard !data.isEmpty, !lock.withLock({ stopped || session.cancelled }) else {
      finishSession(session, sendComplete: false)
      return
    }
    let nextCursor = cursor + UInt64(data.count)
    session.conn.send(
      content: data,
      completion: .contentProcessed { [weak self] err in
        guard let self, err == nil, !self.lock.withLock({ self.stopped || session.cancelled }) else {
          self?.finishSession(session, sendComplete: false)
          return
        }
        self.queue.async {
          self.streamChunks(session: session, path: path, cursor: nextCursor, end: end)
        }
      })
  }

  private func sendSimple(_ conn: NWConnection, status: String) {
    let text = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    conn.send(content: Data(text.utf8), completion: .contentProcessed { _ in conn.cancel() })
  }
}
