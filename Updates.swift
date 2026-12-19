import AppKit
import Foundation

struct AppUpdate {
  static let repo = "Swastikdan/twinport"
  static let assetName = "Galileo-macOS.zip"
  static let fallbackAsset = "Twinport-macOS.zip"
  let version: String
  let url: URL
  let releaseURL: URL

  static var currentVersion: String {
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.3.0"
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
    request.setValue("Galileo-macOS/\(installed)", forHTTPHeaderField: "User-Agent")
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
    throw Failure("Galileo \(version) has no macOS download yet.")
  }

  func downloadToDownloads() throws -> URL {
    let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    let target = downloads.appendingPathComponent(Self.assetName)
    let stem = (Self.assetName as NSString).deletingPathExtension
    let ext = (Self.assetName as NSString).pathExtension
    var destination = target
    var index = 2
    while fm.fileExists(atPath: destination.path) {
      destination = downloads.appendingPathComponent("\(stem)-\(index).\(ext)")
      index += 1
    }
    var request = URLRequest(url: url)
    request.timeoutInterval = 120
    request.setValue("Galileo-macOS/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
    let (temp, response) = try Self.downloadSync(request)
    guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
      throw Failure("Couldn’t download \(Self.assetName).")
    }
    defer { try? fm.removeItem(at: temp) }
    try fm.moveItem(at: temp, to: destination)
    return destination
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
        let kept = fm.temporaryDirectory.appendingPathComponent("Twinport-\(UUID()).zip")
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
