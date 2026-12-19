import AppKit
import Foundation

struct AppUpdate {
  static let repo = "Swastikdan/lightspeed"
  static let assetName = "Lightspeed-macOS.zip"
  static let fallbackAsset = "Galileo-macOS.zip"
  let version: String
  let url: URL
  let releaseURL: URL

  static var currentVersion: String {
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.1"
  }

  static func isNewer(_ candidate: String, than installed: String) throws -> Bool {
    guard
      candidate.range(of: #"^[0-9]{1,9}(\.[0-9]{1,9}){1,2}$"#, options: .regularExpression) != nil
    else {
      throw Failure("Unexpected release version format.")
    }
    let a = candidate.split(separator: ".").compactMap { Int($0) }
    let b = installed.split(separator: ".").compactMap { Int($0) }
    for i in 0..<3 {
      let x = i < a.count ? a[i] : 0
      let y = i < b.count ? b[i] : 0
      if x != y { return x > y }
    }
    return false
  }

  static func latest(installed: String = currentVersion) throws -> AppUpdate? {
    let endpoint = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
    var request = URLRequest(url: endpoint)
    request.timeoutInterval = 15
    request.setValue("Lightspeed-macOS/\(installed)", forHTTPHeaderField: "User-Agent")
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    let (data, response) = try performSync(request)
    guard let http = response as? HTTPURLResponse else {
      throw Failure("GitHub returned an invalid response.")
    }
    if http.statusCode == 404 { throw Failure("No published releases found yet.") }
    guard http.statusCode == 200 else {
      throw Failure("GitHub returned HTTP \(http.statusCode). Try again later.")
    }
    guard data.count <= 2 * 1024 * 1024 else { throw Failure("Release details too large.") }
    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let rawTag = json["tag_name"] as? String,
      let assets = json["assets"] as? [[String: Any]]
    else { throw Failure("Unexpected GitHub release payload.") }
    let version = rawTag.replacingOccurrences(of: #"^[vV]"#, with: "", options: .regularExpression)
    guard try isNewer(version, than: installed) else { return nil }
    let htmlURL =
      (json["html_url"] as? String).flatMap(URL.init(string:))
      ?? URL(string: "https://github.com/\(repo)/releases/latest")!
    for asset in assets {
      guard let name = asset["name"] as? String,
        name == assetName || name == fallbackAsset,
        let link = asset["browser_download_url"] as? String,
        link.hasPrefix("https://github.com/\(repo)/releases/download/"),
        link.hasSuffix("/\(name)"),
        let downloadURL = URL(string: link)
      else { continue }
      return AppUpdate(version: version, url: downloadURL, releaseURL: htmlURL)
    }
    throw Failure("Lightspeed \(version) has no macOS download yet.")
  }

  // Downloads into a private temporary directory, verifies the app bundle,
  // installs it in place after Lightspeed quits, deletes all temporary files, and relaunches.
  func installInPlace() throws {
    let workDir = fm.temporaryDirectory.appendingPathComponent("Lightspeed-update-\(UUID())")
    try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
    let zipURL = workDir.appendingPathComponent("update.zip")
    let extractDir = workDir.appendingPathComponent("app")
    do {
      var request = URLRequest(url: url)
      request.timeoutInterval = 120
      request.setValue("Lightspeed-macOS/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
      let (temp, response) = try Self.downloadSync(request)
      guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
        try? fm.removeItem(at: temp)
        throw Failure("Couldn’t download the update.")
      }
      try fm.moveItem(at: temp, to: zipURL)

      try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
      let unzip = Process()
      unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
      unzip.arguments = ["-xk", zipURL.path, extractDir.path]
      try unzip.run()
      unzip.waitUntilExit()
      guard unzip.terminationStatus == 0 else {
        throw Failure("Couldn’t unpack the update archive.")
      }

      let candidate = extractDir.appendingPathComponent("Lightspeed.app")
      guard fm.fileExists(atPath: candidate.path) else {
        throw Failure("Update archive did not contain Lightspeed.app.")
      }
      let verify = Process()
      verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
      verify.arguments = ["--verify", "--deep", "--strict", candidate.path]
      try verify.run()
      verify.waitUntilExit()
      guard verify.terminationStatus == 0 else {
        throw Failure("Update signature check failed.")
      }

      let bundle = Bundle.main.bundleURL
      let pid = ProcessInfo.processInfo.processIdentifier
      let script = workDir.appendingPathComponent("apply.sh")
      let shell = """
        #!/bin/sh
        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
        rm -rf "\(bundle.path).old"
        mv "\(bundle.path)" "\(bundle.path).old" 2>/dev/null || true
        if ditto "\(candidate.path)" "\(bundle.path)"; then
          rm -rf "\(bundle.path).old"
          pluginkit -a "\(bundle.path)/Contents/PlugIns/LightspeedShare.appex" 2>/dev/null || true
          open "\(bundle.path)"
        else
          mv "\(bundle.path).old" "\(bundle.path)" 2>/dev/null || true
          open "\(bundle.path)"
        fi
        rm -rf "\(workDir.path)"
        """
      try shell.write(to: script, atomically: true, encoding: .utf8)
      try fm.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: script.path)

      let launcher = Process()
      launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
      launcher.arguments = [script.path]
      try launcher.run()
      DispatchQueue.main.async { NSApp.terminate(nil) }
    } catch {
      try? fm.removeItem(at: workDir)
      throw error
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
    URLSession.shared.dataTask(with: request) { d, r, e in
      box.data = d
      box.response = r
      box.error = e
      sem.signal()
    }.resume()
    guard sem.wait(timeout: .now() + 20) == .success else {
      throw Failure("Timed out contacting GitHub.")
    }
    if let error = box.error { throw error }
    guard let data = box.data, let response = box.response else {
      throw Failure("No response from GitHub.")
    }
    return (data, response)
  }

  private static func downloadSync(_ request: URLRequest) throws -> (URL, URLResponse) {
    let sem = DispatchSemaphore(value: 0)
    final class Box: @unchecked Sendable {
      var location: URL?
      var response: URLResponse?
      var error: Error?
    }
    let box = Box()
    URLSession.shared.downloadTask(with: request) { url, r, e in
      if let url {
        let kept = fm.temporaryDirectory.appendingPathComponent("Lightspeed-\(UUID()).zip")
        try? fm.moveItem(at: url, to: kept)
        box.location = kept
      }
      box.response = r
      box.error = e
      sem.signal()
    }.resume()
    guard sem.wait(timeout: .now() + 180) == .success else {
      throw Failure("Download timed out.")
    }
    if let error = box.error { throw error }
    guard let location = box.location, let response = box.response else {
      throw Failure("Download failed.")
    }
    return (location, response)
  }
}
