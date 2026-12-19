import Foundation
import Network
import Security
import UniformTypeIdentifiers

// Loopback-only HTTP Range server so QuickTime, VLC, Preview, or Safari can stream
// phone files directly over pinned TLS without downloading the whole file first.
final class StreamServer {
  struct EntryInfo {
    let remotePath: String
    let name: String
    let size: UInt64
    let mime: String
  }

  private let lock = NSLock()
  private var listener: NWListener?
  private var port: UInt16 = 0
  private var token = ""
  private var entries = [String: EntryInfo]()
  private let queue = DispatchQueue(label: "lightspeed.stream", attributes: .concurrent)
  private let ip: String
  private let pin: String
  private let authToken: String
  private var stopped = false

  init(ip: String, pin: String, authToken: String) {
    self.ip = ip
    self.pin = pin
    self.authToken = authToken
    var bytes = [UInt8](repeating: 0, count: 16)
    _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    self.token = bytes.map { String(format: "%02x", $0) }.joined()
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

  func stop() {
    lock.withLock {
      stopped = true
      listener?.cancel()
      listener = nil
      port = 0
      entries.removeAll()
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
    let info = lock.withLock { entries[segs[1]] }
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

    // Dedicated TLS socket per active stream so seeking/playing never blocks browsing.
    let wire = Wire(ip, pin, authToken)
    conn.send(
      content: headerBytes,
      completion: .contentProcessed { [weak self] sendErr in
        guard let self, sendErr == nil else {
          wire.close()
          conn.cancel()
          return
        }
        self.streamChunks(
          conn: conn, wire: wire, path: info.remotePath, cursor: start, end: end)
      })
  }

  private func streamChunks(
    conn: NWConnection, wire: Wire, path: String, cursor: UInt64, end: UInt64
  ) {
    if lock.withLock({ stopped }) || cursor > end {
      wire.close()
      conn.send(
        content: nil, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
      return
    }
    let chunkSize = Int(min(UInt64(1024 * 1024), end - cursor + 1))
    let data: Data
    do {
      data = try wire.call("read", path, offset: cursor, count: chunkSize, timeout: 30)
    } catch {
      wire.close()
      conn.cancel()
      return
    }
    guard !data.isEmpty else {
      wire.close()
      conn.cancel()
      return
    }
    let nextCursor = cursor + UInt64(data.count)
    conn.send(
      content: data,
      completion: .contentProcessed { [weak self] err in
        guard let self, err == nil else {
          wire.close()
          conn.cancel()
          return
        }
        self.queue.async {
          self.streamChunks(conn: conn, wire: wire, path: path, cursor: nextCursor, end: end)
        }
      })
  }

  private func sendSimple(_ conn: NWConnection, status: String) {
    let text = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    conn.send(content: Data(text.utf8), completion: .contentProcessed { _ in conn.cancel() })
  }
}
