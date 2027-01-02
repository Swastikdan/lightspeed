import AppKit
import CryptoKit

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
do {
  let folder = base.appendingPathComponent("pairings")
  let file = folder.appendingPathComponent("devices.json")
  let store = PairingStore(directory: folder)
  let partial = try store.migrate(["one", "two"]) { $0 == "one" ? "first" : nil }
  precondition(partial && store.token(for: "one") == "first" && store.token(for: "two") == nil)
  try store.set("second", for: "two")
  try store.set("updated", for: "one")
  let reopened = PairingStore(directory: folder)
  precondition(reopened.token(for: "one") == "updated" && reopened.token(for: "two") == "second")
  for (path, mode) in [(folder, 0o700), (file, 0o600)] {
    let attributes = try fm.attributesOfItem(atPath: path.path)
    precondition(attributes[.posixPermissions] as? Int == mode)
  }
  try reopened.set(nil, for: "one")
  try reopened.set(nil, for: "two")
  _ = try reopened.migrate(["one"]) { _ in fatalError("Unexpected Keychain lookup") }
  precondition(reopened.token(for: "one") == nil)
  try fm.removeItem(at: folder)
  print("PASS private plaintext pairings, migration, replacement and forgetting")
}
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
var usbSnapshots = [CopyProgress]()
batch.update = { usbSnapshots.append($0) }
let mix = Memory()
let one = try local(nested.appendingPathComponent("test.bin"))
try upload([one, one, local(root)], to: .max, on: mix, batch: batch)
precondition(batch.copied == 3 && batch.skipped == 1 && batch.folders == 2)
precondition(usbSnapshots.first?.fraction == 0 && usbSnapshots.last?.fraction == 1)
precondition(usbSnapshots.last?.fileCount == 3 && usbSnapshots.last?.copied == 3)
precondition(usbSnapshots.last?.usbBytes == one.size * 2 && usbSnapshots.last?.wifiBytes == 0)
let prepared = try (0..<26).map { i -> UploadFile in
  let path = base.appendingPathComponent("usb-\(i)")
  try Data(repeating: UInt8(i), count: i).write(to: path)
  return UploadFile(item: try local(path), folder: 0)
}
var sent = 0
try withUSBInputs(prepared, CopyControl()) { file, input in
  let bytes = try input.readToEnd() ?? Data()
  precondition(bytes == Data(repeating: UInt8(sent), count: sent))
  sent += 1
}
precondition(sent == prepared.count)
let stopUSB = CopyControl()
var stoppedAt = 0
rejects {
  try withUSBInputs(prepared, stopUSB) { _, _ in
    stoppedAt += 1
    if stoppedAt == 3 { stopUSB.stop() }
  }
}
precondition(stoppedAt == 3)
rejects {
  try withUSBInputs(prepared, CopyControl()) { file, _ in
    if file.item.size == 0 { try Data().write(to: prepared[7].item.url!) }
  }
}
let combined = CopyControl()
var hybridSnapshot = CopyProgress()
combined.update = { hybridSnapshot = $0 }
let meter = SelectionProgress(prepared, "Mixed", combined, workers: 3)
let split = meter.worker(0)
split.update?(CopyProgress(transferred: 12, usbBytes: 7, wifiBytes: 5))
meter.finish(1, files: 12, usb: 0, wifi: 120)
meter.finish(2, files: 13, usb: 0, wifi: 180)
meter.finish(0, files: 1, usb: 15, wifi: 10)
precondition(hybridSnapshot.fraction == 1 && hybridSnapshot.transferred == 325)
precondition(hybridSnapshot.usbBytes == 15 && hybridSnapshot.wifiBytes == 310)
precondition(hybridSnapshot.segments.count == CopyProgress.segmentCount)
precondition(
  Set(hybridSnapshot.segments) == [SegmentState.usb.rawValue, SegmentState.wifi.rawValue])
precondition(ls_segment(24, 48, 0.5, 0) == SegmentState.active.rawValue)
precondition(ls_segment(25, 48, 0.5, 0) == SegmentState.empty.rawValue)
print("PASS USB read-ahead, stop, changed source, folder progress and hybrid byte totals")
do {
  let big = Entry(name: "video", directory: false, size: (600 << 20) + 173)
  let video = UploadFile(item: big, folder: 0)
  let videos = Array(repeating: video, count: 8)
  var plan = FileSchedule(videos, hybrid: true)
  precondition(plan.workers == 1)
  for i in videos.indices {
    precondition(plan.claim(worker: 1, packed: false) == nil)
    precondition(plan.claim(worker: 0, packed: false) == i..<(i + 1))
  }
  precondition(plan.claim(worker: 0, packed: false) == nil)
  var mixed = FileSchedule([video] + prepared + [video], hybrid: true)
  precondition(mixed.claim(worker: 2, packed: true) == 0..<prepared.count)
  precondition(mixed.claim(worker: 1, packed: false) == nil)
  precondition(mixed.claim(worker: 0, packed: true)?.count == 1)
  var wireless = FileSchedule(videos, hybrid: false)
  precondition(wireless.workers == 3 && wireless.claim(worker: 2, packed: false) == 0..<1)
  precondition(Wireless.extraStreams(size: big.size, hybrid: true, control: split) == 3)
  precondition(Wireless.extraStreams(size: big.size, hybrid: false, control: split) == 0)
  let chunks = Chunks()
  let lock = NSLock()
  var ranges = [Range<UInt64>]()
  try chunks.run(big, lanes: 5, control: nil) { _, range in
    lock.withLock { ranges.append(range) }
  }
  ranges.sort { $0.lowerBound < $1.lowerBound }
  precondition(ranges.first?.lowerBound == 0 && ranges.last?.upperBound == big.size)
  precondition(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
  precondition(ranges.first?.count == 8 << 20 && ranges.dropLast().last?.count == 1 << 20)
  precondition(chunks.chunksDone == chunks.chunksTotal && chunks.completed == big.size)
  let resumed = Chunks()
  resumed.reuse = Array(repeating: 1, count: 76)
  resumed.reuse[74] = 0
  try resumed.run(big, lanes: 5, control: nil) { _, range in
    precondition(range == (592 << 20)..<(600 << 20))
  }
  precondition(resumed.completed == big.size && resumed.chunksDone == 76)
  print("PASS hybrid batch scheduling, small files, Wi-Fi streams, final chunks and resume")
}
let back = CopyControl()
var inboundProgress = [CopyProgress]()
back.update = { inboundProgress.append($0) }
let selection = try mix.list(.max)
let target = base.appendingPathComponent("mixed")
try fm.createDirectory(at: target, withIntermediateDirectories: false)
try downloadSelection(selection + selection, to: target, exactURL: false, on: mix, batch: back)
precondition(inboundProgress.first?.fraction == 0 && inboundProgress.last?.fraction == 1)
precondition(inboundProgress.last?.copied == 3 && inboundProgress.last?.usbBytes == 2 * one.size)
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
precondition(AppUpdate.notesSummary(macNotes) == "• Faster bonding\n• Auto-update")
let alertNotes =
  "**Update both apps.**\n- Copy files. More detail.\n- Use **Auto-reconnect**.\n[Pull request #10](url)"
precondition(
  AppUpdate.notesSummary(alertNotes) == "• Update both apps.\n• Copy files.\n• Use Auto-reconnect.")
precondition(AppUpdate.notesSummary("[Pull request #10](url)").isEmpty)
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
let publisher = Curve25519.Signing.PrivateKey()
let signingKeys = [publisher.publicKey.rawRepresentation]
func signedFixture(_ input: Data) throws -> Data {
  var json = try JSONSerialization.jsonObject(with: input) as! [String: Any]
  var mac = json["macos"] as! [String: String]
  let version = mac["version"] ?? (json["version"] as! String)
  let notes = mac["notes"] ?? (json["notes"] as? String ?? "")
  let payload = ["Lightspeed macOS v1", version, mac["sha256"]!, mac["url"]!, notes].joined(
    separator: "\n")
  mac["signature"] = try publisher.signature(for: Data(payload.utf8)).base64EncodedString()
  json["macos"] = mac
  return try JSONSerialization.data(withJSONObject: json)
}
let signedManifest = try! signedFixture(goodManifest)
rejects { _ = try AppUpdate.parseManifest(goodManifest, installed: "1.0.0") }
rejects { _ = try AppUpdate.parseManifest(signedManifest, installed: "1.0.0") }
let parsed = try! AppUpdate.parseManifest(
  signedManifest, installed: "1.0.0", keys: AppUpdate.publisherKeys + signingKeys)
precondition(parsed?.version == "9.9.9" && parsed?.expectedSHA256 == fakeSum)
precondition(
  parsed?.releaseURL.absoluteString
    == "https://github.com/Swastikdan/lightspeed/releases/tag/v9.9.9")
precondition(parsed?.notes == "- itch.io updates")
precondition(try! AppUpdate.parseManifest(goodManifest, installed: "9.9.9") == nil)
let splitManifest = Data(
  """
  {"version":"9.9.9","macos":{"version":"2.0.0","notes":"Mac only","sha256":"\(fakeSum)","url":"https://flux.swastik.workers.dev/games/lightspeed/macos-arm64/v2.0.0-build.2"}}
  """.utf8)
precondition(try! AppUpdate.parseManifest(splitManifest, installed: "2.0.0") == nil)
let splitUpdate = try! AppUpdate.parseManifest(
  signedFixture(splitManifest), installed: "1.0.0", keys: signingKeys)
precondition(splitUpdate?.version == "2.0.0" && splitUpdate?.notes == "Mac only")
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
var movedPhone = dupes[0]
movedPhone.address = "192.168.1.30"
let unique = Browser.dedupeDevices([movedPhone] + dupes)
precondition(unique.count == 3 && unique.first?.address == movedPhone.address)
precondition(unique[0].displayName != unique[1].displayName)
var migrated = Browser.migrateDevices(dupes, lastPin: "old-pin", enabled: true)
precondition(migrated.map { $0.autoReconnect } == [false, true, false])
migrated[0].setNickname("  Work\n ")
migrated[1].setNickname("Personal")
migrated[1].autoReconnect = false
let savedPhones = try JSONDecoder().decode(
  [TargetDevice].self, from: JSONEncoder().encode(migrated))
precondition(savedPhones[0].displayName == "Work" && savedPhones[1].displayName == "Personal")
precondition(
  Browser.migrateDevices(savedPhones, lastPin: "old-pin", enabled: true)[1].autoReconnect == false)
migrated[0].setNickname("  ")
precondition(migrated[0].nickname == nil)
precondition([0, 1, 2, 3, 4, 5, 100].map(Browser.retryDelay) == [2, 5, 15, 30, 60, 120, 120])
print("PASS same-model phones, nickname persistence, opt-out migration and reconnect backoff")
let moved = PhoneDiscovery.candidates(
  ["192.168.1.6", "192.168.1.6", "8.8.8.8", "bad"], saved: "192.168.1.5")
precondition(moved == ["192.168.1.6", "192.168.1.5"])
precondition(PhoneDiscovery.candidates(["10.1.0.5"], saved: nil) == ["10.1.0.5"])
print("PASS rediscovered private addresses precede the last saved IP")

let discovered = NearbyDevice(
  ID: "other", Name: "Phone", IP: "192.168.1.7", Online: true, Known: false)
let paired = NearbyDevice(ID: "paired", Name: "Phone", IP: "192.168.1.6", Online: true, Known: true)
let offline = NearbyDevice(
  ID: "saved", Name: "Phone", IP: "192.168.1.8", Online: false, Known: true)
precondition(!Browser.directDrop(connected: false, address: nil, peers: [paired]))
precondition(Browser.directDrop(connected: true, address: nil, peers: [offline, discovered]))
precondition(Browser.directDrop(connected: true, address: paired.IP, peers: [paired, discovered]))
precondition(!Browser.directDrop(connected: true, address: discovered.IP, peers: [paired]))
print("PASS drop routing for USB, duplicate discovery, offline and multiple paired peers")

let appDelegate = MacAppDelegate()
precondition(!appDelegate.applicationShouldTerminateAfterLastWindowClosed(app))
var windowOpened = false
let shareBrowser = Browser(autoConnect: false)
shareBrowser.savedDevices = []
shareBrowser.onOpenWindow = { windowOpened = true }
let queuedFile = root.appendingPathComponent(".empty")
shareBrowser.shareFiles([queuedFile], dropped: true)
precondition(windowOpened && shareBrowser.pendingShareURLs == [queuedFile])
precondition(shareBrowser.showDevicePicker)
precondition(!Browser.requiresInteractiveApproval(trusted: true, savedMatches: true))
precondition(Browser.requiresInteractiveApproval(trusted: false, savedMatches: true))
precondition(Browser.requiresInteractiveApproval(trusted: true, savedMatches: false))
precondition(Browser.requiresInteractiveApproval(trusted: false, savedMatches: false))
print("PASS background lifecycle, offline share queueing, and interactive approval guard")

try testListing(base.appendingPathComponent("listing"))
try testNearbyBatch(base.appendingPathComponent("batch"))
try testNearby(base.appendingPathComponent("interop"), helper: CommandLine.arguments[1])

guard let qr = AndroidDownloadButton.code(),
  let reader = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil)
else { fatalError("QR code unavailable") }
let features = reader.features(in: CIImage(cgImage: qr))
precondition(
  (features.first as? CIQRCodeFeature)?.messageString
    == "https://lightspeedapp.vercel.app/downloads/#android")
print("PASS Android QR decodes to the Android downloads page")

private struct CoreVectors: Decodable {
  let sender, receipt: String
  let offer: NearbyOffer
  let paths: [String: Bool]
  let codes: [String: String]
  let versions: [[String]]
  let blocks: [String: UInt64]
}

private func checkCoreVectors() throws {
  let url = URL(fileURLWithPath: "../../tests/vectors/core.json")
  let v = try JSONDecoder().decode(CoreVectors.self, from: Data(contentsOf: url))
  let total = try v.offer.validate()
  let receipt = try v.offer.receipt(v.sender)
  precondition(total == 7 && receipt == v.receipt)
  for (name, expected) in v.paths {
    var offer = v.offer
    offer.Files[1] = NearbyEntry(Path: name, Hash: offer.Files[1].Hash, Size: 7, Directory: false)
    precondition(((try? offer.validate()) != nil) == expected, name)
  }
  for (number, expected) in v.codes {
    precondition(approvalCode(UInt32(number)!) == expected)
  }
  for row in v.versions {
    let newer = try AppUpdate.isNewer(row[0], than: row[1])
    precondition(newer == (row[2] == "true"))
  }
  for (size, expected) in v.blocks {
    precondition(ls_block_size(UInt64(size)!) == expected)
  }
}

try checkCoreVectors()
