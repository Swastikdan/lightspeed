import AppKit

final class Memory: Storage {
  var tree = [UInt32: [Entry]](), data = [UInt32: Data]()
  var counter: UInt32 = 0
  func list(_ parent: UInt32) throws -> [Entry] { tree[parent] ?? [] }
  func mkdir(_ name: String, _ parent: UInt32) throws -> UInt32 {
    counter += 1
    tree[parent, default: []].append(Entry(name: name, directory: true, id: counter))
    return counter
  }
  func send(_ item: Entry, _ parent: UInt32) throws {
    counter += 1
    data[counter] = try Data(contentsOf: item.url!)
    tree[parent, default: []].append(
      Entry(name: item.name, directory: false, size: item.size, id: counter))
  }
  func receive(_ item: Entry, _ url: URL) throws { try data[item.id]!.write(to: url) }
}
func rejects(_ block: () throws -> Void) {
  do {
    try block()
    fatalError("Expected transfer rejection")
  } catch {}
}
let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? fm.removeItem(at: base) }
let root = base.appendingPathComponent("Camera")
let nested = root.appendingPathComponent("旅行")
try fm.createDirectory(at: nested, withIntermediateDirectories: true)
let payload = Data((0..<65536).map { _ in UInt8.random(in: 0...255) })
try payload.write(to: nested.appendingPathComponent("test.bin"))
try Data().write(to: root.appendingPathComponent(".empty"))
let device = Memory()
try upload([local(root)], to: .max, on: device)
rejects { try upload([local(root)], to: .max, on: device) }
let item = try device.list(.max).first!
let dest = base.appendingPathComponent("output")
try download(item, to: dest, on: device)
let copy = try Data(contentsOf: dest.appendingPathComponent("旅行/test.bin"))
precondition(payload == copy && fm.fileExists(atPath: dest.appendingPathComponent(".empty").path))
rejects { try download(item, to: dest, on: device) }
let broken = Entry(name: "bad", directory: false, size: 5, id: 42)
device.data[42] = Data([1])
rejects { try download(broken, to: base.appendingPathComponent("bad"), on: device) }
let files = try fm.contentsOfDirectory(atPath: base.path)
precondition(files.count == 2)
for name in ["..", "../file", "/etc", "a/b", ""] { rejects { try validate(name) } }
try fm.createSymbolicLink(at: base.appendingPathComponent("link"), withDestinationURL: root)
rejects { _ = try local(base.appendingPathComponent("link")) }
print("PASS recursive round trip, collisions, truncated file cleanup, unsafe paths, links")
let app = NSApplication.shared
let browser = Browser(autoConnect: false)
browser.browse(root)
browser.browse(nested)
browser.navigate(false, forward: false)
precondition(browser.folder == root && browser.canMove(false, forward: true))
browser.navigate(false, forward: true)
precondition(browser.folder == nested)
browser.navigate(false, forward: false)
browser.browse(dest)
precondition(!browser.canMove(false, forward: true))
browser.navigate(false, forward: false)
precondition(browser.folder == root)
var history = History<PhoneLocation>()
let top = PhoneLocation(volume: 1, path: [])
let child = PhoneLocation(volume: 1, path: [item])
let card = PhoneLocation(volume: 2, path: [])
history.commit(from: top, to: child, move: .visit)
history.commit(from: child, to: card, move: .visit)
history.commit(from: card, to: child, move: .back)
precondition(history.past == [top] && history.future == [card])
print("PASS independent navigation, storage history and forward reset")
let promise = Promise(item, browser)
let paste = NSPasteboard.withUniqueName()
precondition(paste.writeObjects([promise]))
precondition(paste.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil))
paste.releaseGlobally()
print("PASS Finder file promise pasteboard")

for reason in [CopyInterruption.stopped, .disconnected] {
  let gate = CopyControl()
  let finished = DispatchSemaphore(value: 0)
  gate.pause(true)
  DispatchQueue.global().async {
    do {
      try gate.checkpoint()
      fatalError("Unexpected resume")
    } catch { precondition(error as? CopyInterruption == reason) }
    finished.signal()
  }
  precondition(finished.wait(timeout: .now() + 0.05) == .timedOut)
  gate.stop(reason)
  precondition(finished.wait(timeout: .now() + 1) == .success)
}
browser.busy = true
browser.copying = true
browser.android = [item]
browser.path = [item]
browser.disconnectedDuringWork()
precondition(
  browser.android.isEmpty && browser.path.isEmpty
    && browser.error?.contains("Phone disconnected") == true)
print("PASS stop and disconnect while paused, disconnect alert and stale listing cleanup")

precondition(FileTable.shortcut(51, []) == .delete)
precondition(FileTable.shortcut(117, [.function]) == .delete)
precondition(FileTable.shortcut(51, [.command]) == .delete)
precondition(FileTable.shortcut(36, []) == .rename)
precondition(FileTable.shortcut(14, [.command]) == .edit)
precondition(FileTable.shortcut(51, [.option]) == nil)
precondition(FileTable.shortcut(14, []) == nil)
precondition(FileTable.shortcut(49, []) == .preview)
precondition(FileTable.shortcut(49, [.command]) == nil)
print("PASS file shortcut mapping")
let batch = CopyControl()
let mix = Memory()
let one = try local(nested.appendingPathComponent("test.bin"))
try upload([one, one, local(root)], to: .max, on: mix, batch: batch)
precondition(batch.copied == 3 && batch.skipped == 1 && batch.folders == 2)
let back = CopyControl()
let selection = try mix.list(.max)
let target = base.appendingPathComponent("mixed")
try fm.createDirectory(at: target, withIntermediateDirectories: false)
try downloadSelection(selection + selection, to: target, exactURL: false, on: mix, batch: back)
precondition(back.copied == 3 && back.skipped == 2 && back.folders == 2)
precondition(
  fm.contentsEqual(atPath: root.path, andPath: target.appendingPathComponent("Camera").path))
let stopped = CopyControl()
stopped.stop()
rejects { try upload([one], to: .max, on: mix, batch: stopped) }
print("PASS batch totals, duplicate handling, nested roundtrip, stopped batch")
let upd1 = try! AppUpdate.isNewer("1.3.1", than: "1.3.0")
let upd2 = try! AppUpdate.isNewer("2.0", than: "1.9.9")
let upd3 = try! AppUpdate.isNewer("1.3.0", than: "1.3.0")
let upd4 = try! AppUpdate.isNewer("1.2.9", than: "1.3.0")
precondition(upd1 && upd2 && !upd3 && !upd4)
precondition(AppUpdate.versionFromTag("v1.2.3") == "1.2.3")
precondition(AppUpdate.versionFromTag("v1.2.3-build.42") == "1.2.3")
precondition(AppUpdate.versionFromTag("v1.2.3-build.bad") == nil)
precondition(UpdateProgress.downloadPercent(downloaded: 0, total: nil) == nil)
precondition(UpdateProgress.downloadPercent(downloaded: 50, total: 0) == nil)
precondition(UpdateProgress.downloadPercent(downloaded: 0, total: 200) == 0)
precondition(UpdateProgress.downloadPercent(downloaded: 100, total: 200) == 50)
precondition(UpdateProgress.downloadPercent(downloaded: 250, total: 200) == 100)
let sampleBody =
  "### Android\n\n- Android change\n\n### macOS\n\n- `Lightspeed-macOS.zip`\n\nWhat's new\n\n- Faster bonding\n- Auto-update\n"
let macNotes = AppUpdate.appNotes(from: sampleBody)
precondition(macNotes == "What's new\n\n- Faster bonding\n- Auto-update")
precondition(AppUpdate.notesSummary(macNotes) == "Faster bonding · Auto-update")
let fakeSum = String(repeating: "a", count: 64)
let sumsText =
  "\(fakeSum)  Lightspeed-macOS.zip\n\(String(repeating: "b", count: 64)) *Lightspeed.apk\n"
precondition(AppUpdate.parseSHA256Sums(sumsText, assetName: "Lightspeed-macOS.zip") == fakeSum)
precondition(
  AppUpdate.parseSHA256Sums(sumsText, assetName: "Lightspeed.apk")
    == String(repeating: "b", count: 64))
precondition(AppUpdate.parseDigest("sha256:\(fakeSum)") == fakeSum)
precondition(AppUpdate.parseDigest("md5:1234") == nil)
let feedURL = base.appendingPathComponent("feed.json")
try """
{"version":"9.9.9","download":"/tmp/Lightspeed-9.9.9.zip","notes":"- Auto check\\n- SHA-256"}
""".write(to: feedURL, atomically: true, encoding: .utf8)
let fed = try! AppUpdate.feedUpdate(feedURL.path, installed: "1.0.0")
precondition(fed?.version == "9.9.9" && fed?.notes == "- Auto check\n- SHA-256")
precondition(try! AppUpdate.feedUpdate(feedURL.path, installed: "9.9.9") == nil)
let goodManifest = Data(
  """
  {"version":"9.9.9","tag":"v9.9.9-build.9","notes":"- itch.io updates","macos":{"asset":"Lightspeed-macOS.zip","sha256":"\(fakeSum)","url":"https://flux.swastik.workers.dev/games/lightspeed/macos-arm64/v9.9.9-build.9"}}
  """.utf8)
let parsed = try! AppUpdate.parseManifest(goodManifest, installed: "1.0.0")
precondition(parsed?.version == "9.9.9" && parsed?.expectedSHA256 == fakeSum)
precondition(parsed?.notes == "- itch.io updates")
precondition(try! AppUpdate.parseManifest(goodManifest, installed: "9.9.9") == nil)
let badHostManifest = Data(
  """
  {"version":"9.9.9","macos":{"asset":"Lightspeed-macOS.zip","sha256":"\(fakeSum)","url":"https://evil.example/Lightspeed-macOS.zip"}}
  """.utf8)
rejects { _ = try AppUpdate.parseManifest(badHostManifest, installed: "1.0.0") }
let badSchemeManifest = Data(
  """
  {"version":"9.9.9","macos":{"asset":"Lightspeed-macOS.zip","sha256":"\(fakeSum)","url":"http://flux.swastik.workers.dev/games/lightspeed/macos-arm64/v9.9.9-build.9"}}
  """.utf8)
rejects { _ = try AppUpdate.parseManifest(badSchemeManifest, installed: "1.0.0") }
let badHashManifest = Data(
  """
  {"version":"9.9.9","macos":{"asset":"Lightspeed-macOS.zip","sha256":"not-a-hash","url":"https://flux.swastik.workers.dev/games/lightspeed/macos-arm64/v9.9.9-build.9"}}
  """.utf8)
rejects { _ = try AppUpdate.parseManifest(badHashManifest, installed: "1.0.0") }
print(
  "PASS update version comparison, tag parsing, notes, SHA-256 sums, progress, feed, and itch.io manifest"
)
precondition(formatETA(42) == "42s left")
precondition(formatETA(74) == "1m 14s left")
precondition(formatETA(720) == "12m left")
precondition(formatETA(3900) == "1h 5m left")
print("PASS ETA formatting")

let dupes = [
  TargetDevice(
    id: "new-pin", name: "motorola edge 70 pro", address: "192.168.1.6", pin: "new-pin",
    mode: "Wi-Fi"),
  TargetDevice(
    id: "old-pin", name: "motorola edge 70 pro", address: "192.168.1.6", pin: "old-pin",
    mode: "Wi-Fi"),
  TargetDevice(
    id: "pixel-pin", name: "Pixel 9", address: "192.168.1.9", pin: "pixel-pin", mode: "Wi-Fi"),
]
let unique = Browser.dedupeDevices(dupes)
precondition(unique.count == 2 && unique[0].id == "new-pin" && unique[1].id == "pixel-pin")
print("PASS device picker deduplication")

let appDelegate = MacAppDelegate()
precondition(!appDelegate.applicationShouldTerminateAfterLastWindowClosed(app))
var windowOpened = false
let shareBrowser = Browser(autoConnect: false)
shareBrowser.savedDevices = []
shareBrowser.onOpenWindow = { windowOpened = true }
let queuedFile = root.appendingPathComponent(".empty")
shareBrowser.shareFiles([queuedFile])
precondition(windowOpened && shareBrowser.pendingShareURLs == [queuedFile])
precondition(shareBrowser.message.contains("Waiting for your phone to connect"))
precondition(!Browser.requiresInteractiveApproval(trusted: true, savedMatches: true))
precondition(Browser.requiresInteractiveApproval(trusted: false, savedMatches: true))
precondition(Browser.requiresInteractiveApproval(trusted: true, savedMatches: false))
precondition(Browser.requiresInteractiveApproval(trusted: false, savedMatches: false))
print("PASS background lifecycle, offline share queueing, and interactive approval guard")
