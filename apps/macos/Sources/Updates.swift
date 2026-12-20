import AppKit
import CryptoKit
import Foundation

enum UpdateProgress: Equatable {
  case downloading(downloaded: Int64, total: Int64?)
  case installing

  static func downloadPercent(downloaded: Int64, total: Int64?) -> Int? {
    guard let total, total > 0 else { return nil }
    return Int(min(100, max(0, (downloaded * 100) / total)))
  }
}

enum UpdateStatus: Equatable {
  case idle
  case checking
  case current
  case available(AppUpdate)
  case downloading(percent: Int?)
  case installing
  case failed(String)
}

struct AppUpdate: Equatable {
  static let updateOrigin = "https://flux.swastik.workers.dev"
  static let manifestURL = URL(
    string: "\(updateOrigin)/games/lightspeed/update-manifest/latest")!
  static let allowedUpdateHosts: Set<String> = [
    "flux.swastik.workers.dev",
    "flux-itch-downloads.swastik.workers.dev",
  ]
  static let assetName = "Lightspeed-macOS.zip"
  static let fallbackAsset = "Galileo-macOS.zip"
  static let checksumAsset = "SHA256SUMS.txt"

  let version: String
  let url: URL
  let releaseURL: URL
  let assetName: String
  let expectedSHA256: String?
  let checksumURL: URL?
  let notes: String

  static var currentVersion: String {
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.1"
  }

  /// Parses `1.2.3` or `1.2` into three numeric components for comparison.
  static func versionNumber(_ version: String) -> [Int]? {
    guard
      version.range(of: #"^[0-9]{1,9}(\.[0-9]{1,9}){1,2}$"#, options: .regularExpression) != nil
    else { return nil }
    let parts = version.split(separator: ".").compactMap { Int($0) }
    guard parts.count == 2 || parts.count == 3 else { return nil }
    return [parts[0], parts[1], parts.count == 3 ? parts[2] : 0]
  }

  static func isNewer(_ candidate: String, than installed: String) throws -> Bool {
    guard let a = versionNumber(candidate) else {
      throw Failure("Unexpected release version format.")
    }
    let b = versionNumber(installed) ?? [0, 0, 0]
    for i in 0..<3 where a[i] != b[i] {
      return a[i] > b[i]
    }
    return false
  }

  /// Strips `v`/`V` and optional `-build.N` suffix (Flux release tag convention).
  static func versionFromTag(_ tag: String) -> String? {
    var raw = tag
    if raw.hasPrefix("v") || raw.hasPrefix("V") {
      raw.removeFirst()
    }
    if let range = raw.range(of: "-build.") {
      let build = raw[range.upperBound...]
      guard !build.isEmpty, build.allSatisfy(\.isNumber) else { return nil }
      raw = String(raw[..<range.lowerBound])
    }
    return versionNumber(raw) != nil ? raw : nil
  }

  /// Extracts one platform's notes section from a shared GitHub release body.
  /// Older releases without the heading fall back to the full body.
  static func appNotes(from body: String, heading: String = "### macOS") -> String {
    var selected = false
    var lines = [String]()
    for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("### ") {
        selected = trimmed.lowercased().hasPrefix(heading.lowercased())
        continue
      }
      if selected && !trimmed.hasPrefix("- `") {
        lines.append(String(line).trimmingCharacters(in: .whitespacesAndNewlines))
      }
    }
    let scoped = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return scoped.isEmpty ? body.trimmingCharacters(in: .whitespacesAndNewlines) : scoped
  }

  /// Compact summary suitable for alerts and status notices (mirrors Flux).
  static func notesSummary(_ notes: String, maxLength: Int = 240) -> String {
    let summary =
      notes
      .split(separator: "\n")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty && $0.lowercased() != "what's new" }
      .prefix(3)
      .map { line -> String in
        if line.hasPrefix("- ") || line.hasPrefix("* ") {
          return String(line.dropFirst(2))
        }
        return line
      }
      .joined(separator: " · ")
    guard summary.count > maxLength else { return summary }
    return String(summary.prefix(maxLength - 1)) + "…"
  }

  /// Parses standard `sha256sum` output (`<hash>  <name>` or `<hash> *<name>`).
  static func parseSHA256Sums(_ text: String, assetName: String) -> String? {
    for line in text.split(separator: "\n") {
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { continue }
      let parts = trimmed.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
      guard parts.count == 2 else { continue }
      let hash = parts[0].lowercased()
      var name = String(parts[1]).trimmingCharacters(in: .whitespaces)
      if name.hasPrefix("*") { name.removeFirst() }
      if name.hasPrefix("./") { name.removeFirst(2) }
      if hash.count == 64, hash.allSatisfy(\.isHexDigit), name == assetName {
        return hash
      }
    }
    return nil
  }

  static func parseDigest(_ digest: String?) -> String? {
    guard let digest else { return nil }
    let lower = digest.lowercased()
    guard lower.hasPrefix("sha256:") else { return nil }
    let hex = String(lower.dropFirst("sha256:".count))
    return hex.count == 64 && hex.allSatisfy(\.isHexDigit) ? hex : nil
  }

  static func sha256File(_ url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
      let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
      if chunk.isEmpty { break }
      hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  private static func localPath(_ value: String) -> URL? {
    if value.hasPrefix("file://") {
      return URL(string: value)
    }
    if !value.contains("://"), value.hasPrefix("/") {
      return URL(fileURLWithPath: value)
    }
    return nil
  }

  /// Parses the itch.io-hosted `update.json` manifest published alongside each release.
  static func parseManifest(_ data: Data, installed: String = currentVersion) throws -> AppUpdate? {
    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let macos = json["macos"] as? [String: Any],
      let rawVersion = (macos["version"] ?? json["version"]) as? String,
      let version = versionFromTag(rawVersion)
    else {
      throw Failure("Unexpected update manifest payload.")
    }
    guard try isNewer(version, than: installed) else { return nil }
    guard let rawURL = macos["url"] as? String,
      let downloadURL = URL(string: rawURL),
      downloadURL.scheme?.lowercased() == "https",
      downloadURL.user == nil,
      let host = downloadURL.host?.lowercased(),
      allowedUpdateHosts.contains(host)
    else {
      throw Failure("Update download URL is missing or not trusted.")
    }
    guard let rawHash = (macos["sha256"] as? String)?.lowercased(),
      rawHash.count == 64, rawHash.allSatisfy(\.isHexDigit)
    else {
      throw Failure("Update manifest is missing a valid SHA-256 checksum.")
    }
    let name = (macos["asset"] as? String) ?? assetName
    let notes = (macos["notes"] as? String) ?? (json["notes"] as? String) ?? ""
    return AppUpdate(
      version: version,
      url: downloadURL,
      releaseURL: downloadURL,
      assetName: name,
      expectedSHA256: rawHash,
      checksumURL: nil,
      notes: notes
    )
  }

  static func latest(installed: String = currentVersion) throws -> AppUpdate? {
    if let feed = ProcessInfo.processInfo.environment["LIGHTSPEED_UPDATE_FEED"]?
      .trimmingCharacters(in: .whitespacesAndNewlines), !feed.isEmpty
    {
      return try feedUpdate(feed, installed: installed)
    }

    var request = URLRequest(url: manifestURL)
    request.timeoutInterval = 15
    request.setValue("Lightspeed-macOS/\(installed)", forHTTPHeaderField: "User-Agent")
    let (data, response) = try performSync(request)
    guard let http = response as? HTTPURLResponse else {
      throw Failure("The update server returned an invalid response.")
    }
    if http.statusCode == 404 {
      throw Failure("No published updates found yet.")
    }
    guard http.statusCode == 200 else {
      throw Failure("Update server returned HTTP \(http.statusCode). Try again later.")
    }
    guard data.count <= 256 * 1024 else {
      throw Failure("Update details too large.")
    }
    return try parseManifest(data, installed: installed)
  }

  /// Reads a local or HTTP JSON feed (`{"version","download","sha256"?,"notes"?}`).
  static func feedUpdate(_ feed: String, installed: String = currentVersion) throws -> AppUpdate? {
    let data: Data
    if let pathURL = localPath(feed) {
      data = try Data(contentsOf: pathURL)
    } else if let remoteURL = URL(string: feed),
      remoteURL.scheme == "http" || remoteURL.scheme == "https"
    {
      var request = URLRequest(url: remoteURL)
      request.timeoutInterval = 15
      request.setValue("Lightspeed-macOS/\(installed)", forHTTPHeaderField: "User-Agent")
      let (body, response) = try performSync(request)
      guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
        throw Failure("The update feed returned an invalid response.")
      }
      data = body
    } else {
      throw Failure("The update feed URL is invalid.")
    }
    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let version = json["version"] as? String,
      let downloadRaw = json["download"] as? String
    else {
      throw Failure("The update feed is missing version or download.")
    }
    guard try isNewer(version, than: installed) else { return nil }
    let downloadURL: URL
    if let local = localPath(downloadRaw) {
      downloadURL = local
    } else if let remote = URL(string: downloadRaw),
      remote.scheme == "http" || remote.scheme == "https"
    {
      downloadURL = remote
    } else {
      throw Failure("The update feed download URL is invalid.")
    }
    let notes = (json["notes"] as? String) ?? (json["releaseNotes"] as? String) ?? ""
    let rawHash = (json["sha256"] as? String)?.lowercased()
    let expected =
      rawHash.flatMap { $0.count == 64 && $0.allSatisfy(\.isHexDigit) ? $0 : nil }
    return AppUpdate(
      version: version,
      url: downloadURL,
      releaseURL: downloadURL,
      assetName: downloadURL.lastPathComponent,
      expectedSHA256: expected,
      checksumURL: nil,
      notes: notes
    )
  }

  /// Resolves the running `.app` bundle path, refusing non-bundle executions.
  static func appBundle() -> URL? {
    let bundle = Bundle.main.bundleURL
    return bundle.pathExtension == "app" ? bundle : nil
  }

  private func resolveExpectedSHA256() -> String? {
    if let expectedSHA256 { return expectedSHA256 }
    guard let checksumURL else { return nil }
    var request = URLRequest(url: checksumURL)
    request.timeoutInterval = 15
    request.setValue("Lightspeed-macOS/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
    guard let (data, response) = try? Self.performSync(request),
      let http = response as? HTTPURLResponse,
      (200...299).contains(http.statusCode),
      let text = String(data: data, encoding: .utf8)
    else { return nil }
    return Self.parseSHA256Sums(text, assetName: assetName)
  }

  private static func stageApp(from archive: URL, into workDir: URL) throws -> URL {
    let ext = archive.pathExtension.lowercased()
    if ext == "dmg" {
      let mount = workDir.appendingPathComponent("mnt")
      try fm.createDirectory(at: mount, withIntermediateDirectories: true)
      let attach = Process()
      attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
      attach.arguments = [
        "attach", "-nobrowse", "-readonly", "-mountpoint", mount.path, archive.path,
      ]
      try attach.run()
      attach.waitUntilExit()
      guard attach.terminationStatus == 0 else {
        throw Failure("Could not mount the update image.")
      }
      defer {
        let detach = Process()
        detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        detach.arguments = ["detach", mount.path, "-force"]
        try? detach.run()
        detach.waitUntilExit()
      }
      let sourceApp = mount.appendingPathComponent("Lightspeed.app")
      guard fm.fileExists(atPath: sourceApp.path) else {
        throw Failure("The update image did not contain Lightspeed.app.")
      }
      let staged = workDir.appendingPathComponent("Lightspeed.app")
      let copy = Process()
      copy.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
      copy.arguments = [sourceApp.path, staged.path]
      try copy.run()
      copy.waitUntilExit()
      guard copy.terminationStatus == 0 else {
        throw Failure("Could not prepare the downloaded update.")
      }
      return staged
    }

    let extractDir = workDir.appendingPathComponent("app")
    try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
    let unzip = Process()
    unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    unzip.arguments = ["-xk", archive.path, extractDir.path]
    try unzip.run()
    unzip.waitUntilExit()
    guard unzip.terminationStatus == 0 else {
      throw Failure("Couldn’t unpack the update archive.")
    }
    let candidate = extractDir.appendingPathComponent("Lightspeed.app")
    guard
      candidate.resolvingSymlinksInPath().path
        == extractDir.resolvingSymlinksInPath().appendingPathComponent("Lightspeed.app").path
    else {
      throw Failure("Update archive contained an unexpected symlink.")
    }
    return candidate
  }

  /// Downloads with live progress, verifies SHA-256 + bundle identity + codesign,
  /// installs in place after Lightspeed quits, strips quarantine, cleans up temp files, and relaunches.
  func installInPlace(onProgress: ((UpdateProgress) -> Void)? = nil) throws {
    guard let bundle = Self.appBundle() else {
      throw Failure("The app bundle could not be located.")
    }
    if bundle.path.hasPrefix("/Volumes/") || bundle.path.contains("/AppTranslocation/") {
      throw Failure("Move Lightspeed to Applications before updating.")
    }

    let workDir = fm.temporaryDirectory.appendingPathComponent("Lightspeed-update-\(UUID())")
    try fm.createDirectory(
      at: workDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let ext = url.pathExtension.lowercased() == "dmg" ? "dmg" : "zip"
    let archiveURL = workDir.appendingPathComponent("update.\(ext)")

    do {
      if url.isFileURL {
        let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
        onProgress?(.downloading(downloaded: 0, total: size))
        try fm.copyItem(at: url, to: archiveURL)
        onProgress?(.downloading(downloaded: size ?? 0, total: size))
      } else {
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        request.setValue(
          "Lightspeed-macOS/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        let (temp, response) = try Self.downloadSync(request, onProgress: onProgress)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
          try? fm.removeItem(at: temp)
          throw Failure("Couldn’t download the update.")
        }
        try fm.moveItem(at: temp, to: archiveURL)
      }

      onProgress?(.installing)

      if let expected = resolveExpectedSHA256() {
        let actual = try Self.sha256File(archiveURL)
        guard actual == expected else {
          throw Failure("Update checksum did not match the published release.")
        }
      }

      let candidate = try Self.stageApp(from: archiveURL, into: workDir)
      try? fm.removeItem(at: archiveURL)

      guard let update = Bundle(url: candidate),
        update.bundleIdentifier == Bundle.main.bundleIdentifier,
        update.infoDictionary?["CFBundleShortVersionString"] as? String == version
      else {
        throw Failure("Update bundle identity or version did not match.")
      }

      let verify = Process()
      verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
      verify.arguments = ["--verify", "--deep", "--strict", candidate.path]
      try verify.run()
      verify.waitUntilExit()
      guard verify.terminationStatus == 0 else {
        throw Failure("Update signature check failed.")
      }

      let pid = ProcessInfo.processInfo.processIdentifier
      let script = workDir.appendingPathComponent("apply.sh")
      let shell = """
        #!/bin/bash
        set -euo pipefail
        pid="$1"
        target="$2"
        new_app="$3"
        tmp="$4"
        while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done
        previous="$target.previous"
        rm -rf "$previous"
        mv "$target" "$previous"
        if ditto "$new_app" "$target"; then
          rm -rf "$previous"
          xattr -dr com.apple.quarantine "$target" >/dev/null 2>&1 || true
          pluginkit -a "$target/Contents/PlugIns/LightspeedShare.appex" 2>/dev/null || true
        else
          rm -rf "$target"
          mv "$previous" "$target"
        fi
        open "$target"
        rm -rf "$tmp"
        """
      try shell.write(to: script, atomically: true, encoding: .utf8)
      try fm.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: script.path)

      let launcher = Process()
      launcher.executableURL = URL(fileURLWithPath: "/bin/bash")
      launcher.arguments = [script.path, String(pid), bundle.path, candidate.path, workDir.path]
      try launcher.run()
      DispatchQueue.main.async { NSApp.terminate(nil) }
    } catch {
      try? fm.removeItem(at: workDir)
      throw error
    }
  }

  private final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
      _ session: URLSession,
      task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest,
      completionHandler: @escaping (URLRequest?) -> Void
    ) {
      guard let url = request.url,
        url.scheme?.lowercased() == "https",
        url.user == nil,
        !(url.query?.lowercased().contains("api_key=") ?? false)
      else {
        completionHandler(nil)
        return
      }
      completionHandler(request)
    }
  }

  private static func performSync(_ request: URLRequest) throws -> (Data, URLResponse) {
    let sem = DispatchSemaphore(value: 0)
    final class Box: @unchecked Sendable {
      var data: Data?
      var response: URLResponse?
      var error: Error?
    }
    let box = Box()
    let session = URLSession(
      configuration: .ephemeral, delegate: RedirectGuard(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    session.dataTask(with: request) { d, r, e in
      box.data = d
      box.response = r
      box.error = e
      sem.signal()
    }.resume()
    guard sem.wait(timeout: .now() + 20) == .success else {
      throw Failure("Timed out contacting the update server.")
    }
    if let error = box.error { throw error }
    guard let data = box.data, let response = box.response else {
      throw Failure("No response from the update server.")
    }
    return (data, response)
  }

  private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let sem = DispatchSemaphore(value: 0)
    let onProgress: ((UpdateProgress) -> Void)?
    var location: URL?
    var response: URLResponse?
    var error: Error?

    init(onProgress: ((UpdateProgress) -> Void)?) {
      self.onProgress = onProgress
    }

    func urlSession(
      _ session: URLSession,
      task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest,
      completionHandler: @escaping (URLRequest?) -> Void
    ) {
      guard let url = request.url,
        url.scheme?.lowercased() == "https",
        url.user == nil,
        !(url.query?.lowercased().contains("api_key=") ?? false)
      else {
        completionHandler(nil)
        return
      }
      completionHandler(request)
    }

    func urlSession(
      _ session: URLSession,
      downloadTask: URLSessionDownloadTask,
      didWriteData bytesWritten: Int64,
      totalBytesWritten: Int64,
      totalBytesExpectedToWrite: Int64
    ) {
      let total: Int64? = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
      onProgress?(.downloading(downloaded: totalBytesWritten, total: total))
    }

    func urlSession(
      _ session: URLSession,
      downloadTask: URLSessionDownloadTask,
      didFinishDownloadingTo location: URL
    ) {
      let kept = fm.temporaryDirectory.appendingPathComponent("Lightspeed-\(UUID()).download")
      do {
        try fm.moveItem(at: location, to: kept)
        self.location = kept
      } catch {
        self.error = error
      }
      self.response = downloadTask.response
    }

    func urlSession(
      _ session: URLSession,
      task: URLSessionTask,
      didCompleteWithError error: Error?
    ) {
      if let error { self.error = error }
      if self.response == nil { self.response = task.response }
      sem.signal()
    }
  }

  private static func downloadSync(
    _ request: URLRequest,
    onProgress: ((UpdateProgress) -> Void)?
  ) throws -> (URL, URLResponse) {
    let delegate = DownloadDelegate(onProgress: onProgress)
    let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    session.downloadTask(with: request).resume()
    guard delegate.sem.wait(timeout: .now() + 180) == .success else {
      throw Failure("Download timed out.")
    }
    if let error = delegate.error {
      if let location = delegate.location { try? fm.removeItem(at: location) }
      throw error
    }
    guard let location = delegate.location, let response = delegate.response else {
      throw Failure("Download failed.")
    }
    return (location, response)
  }
}
