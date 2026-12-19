import SwiftUI
import UniformTypeIdentifiers

enum Navigation { case visit, back, forward }
struct History<Location: Equatable> {
  private(set) var past = [Location]()
  private(set) var future = [Location]()
  mutating func commit(from current: Location, to target: Location, move: Navigation) {
    guard current != target else { return }
    switch move {
    case .visit:
      past.append(current)
      if past.count > 100 { past.removeFirst() }
      future.removeAll()
    case .back:
      past.removeLast()
      future.append(current)
    case .forward:
      future.removeLast()
      past.append(current)
    }
  }
}
struct PhoneLocation: Equatable {
  let volume: UInt32
  let path: [Entry]
}
final class TransferDisplay: ObservableObject {
  @Published var progress = CopyProgress()
}
final class Browser: ObservableObject {
  let display = TransferDisplay()
  @Published var showWiFi = false
  @Published var wirelessAddress: String?
  @Published var testResult: String?
  @Published var lastLink: URL?
  @Published var clipboardSyncEnabled: Bool = UserDefaults.standard.bool(forKey: "lightspeedClipSync")
  @Published var autoOpenLinks: Bool =
    UserDefaults.standard.object(forKey: "lightspeedAutoOpenLinks") == nil
    ? true : UserDefaults.standard.bool(forKey: "lightspeedAutoOpenLinks")
  private var streamServer: StreamServer?
  func toggleClipboardSync() {
    clipboardSyncEnabled.toggle()
    UserDefaults.standard.set(clipboardSyncEnabled, forKey: "lightspeedClipSync")
    message = clipboardSyncEnabled ? "Clipboard & link sync enabled" : "Clipboard & link sync turned off"
  }
  func toggleAutoOpenLinks() {
    autoOpenLinks.toggle()
    UserDefaults.standard.set(autoOpenLinks, forKey: "lightspeedAutoOpenLinks")
  }
  func sendClipboardToPhone() {
    guard wireless, online, !busy else {
      error = "Connect over Wi-Fi to send clipboard to your phone."
      return
    }
    guard let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
      !text.isEmpty
    else {
      message = "Mac clipboard is empty."
      return
    }
    let key = session
    queue.async { [self] in
      do {
        guard let link = phone.wifi else { throw Failure("Connect over Wi-Fi first.") }
        try link.pushClip(text)
        let isURL = text.hasPrefix("https://") || text.hasPrefix("http://")
        DispatchQueue.main.async {
          guard self.session == key else { return }
          self.message = isURL ? "Sent link to phone." : "Sent clipboard to phone."
        }
      } catch {
        DispatchQueue.main.async {
          guard self.session == key else { return }
          self.error = error.localizedDescription
        }
      }
    }
  }
  func streamOnMac(_ item: Entry) {
    guard !item.directory else { return }
    guard wireless, online, let link = phone.wifi else {
      error = "Connect over Wi-Fi to open files directly without downloading."
      return
    }
    guard let remotePath = try? link.path(item.id) else {
      error = "Folder changed. Refresh and try again."
      return
    }
    do {
      if streamServer == nil {
        streamServer = StreamServer(ip: link.wire.ip, pin: link.wire.pin, authToken: link.wire.token)
      }
      let url = try streamServer!.register(remotePath: remotePath, name: item.name, size: item.size)
      message = "Streaming \(item.name)…"
      NSWorkspace.shared.open(url)
    } catch {
      self.error = error.localizedDescription
    }
  }
  private func handleIncomingClips(_ clips: [String]) {
    guard clipboardSyncEnabled else { return }
    for raw in clips {
      let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { continue }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
      if let url = URL(string: text), let scheme = url.scheme?.lowercased(),
        scheme == "https" || scheme == "http"
      {
        lastLink = url
        message = "Received link from phone"
        if autoOpenLinks {
          NSWorkspace.shared.open(url)
        }
      } else {
        lastLink = nil
        message = "Copied text from phone"
      }
    }
  }
  @Published var pendingShareURLs = [URL]()
  @Published var showDevicePicker = false
  @Published var availableTargets = [TargetDevice]()
  @Published var savedDevices: [TargetDevice] = Browser.loadSavedDevices()
  static func dedupeDevices(_ list: [TargetDevice]) -> [TargetDevice] {
    var seenIDs = Set<String>()
    var seenKeys = Set<String>()
    var out = [TargetDevice]()
    for d in list {
      let normName = d.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let normAddr = (d.address ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let key = normAddr.isEmpty ? normName : "\(normName)|\(normAddr)"
      if seenIDs.contains(d.id) || (!normName.isEmpty && seenKeys.contains(key)) { continue }
      seenIDs.insert(d.id)
      if !normName.isEmpty { seenKeys.insert(key) }
      out.append(d)
    }
    return out
  }
  private static func loadSavedDevices() -> [TargetDevice] {
    guard let data = UserDefaults.standard.data(forKey: "twinportDevices"),
      let list = try? JSONDecoder().decode([TargetDevice].self, from: data)
    else { return [] }
    let cleaned = dedupeDevices(list)
    if cleaned != list, let encoded = try? JSONEncoder().encode(cleaned) {
      UserDefaults.standard.set(encoded, forKey: "twinportDevices")
    }
    return cleaned
  }
  private func rememberDevice(name: String, ip: String, pin: String, mode: String) {
    var list = [TargetDevice(id: pin, name: name, address: ip, pin: pin, mode: mode)]
    list.append(contentsOf: savedDevices)
    list = Self.dedupeDevices(list)
    if list.count > 8 { list = Array(list.prefix(8)) }
    savedDevices = list
    if let data = try? JSONEncoder().encode(list) {
      UserDefaults.standard.set(data, forKey: "twinportDevices")
    }
  }
  func forgetDevice(_ device: TargetDevice) {
    savedDevices.removeAll { $0.id == device.id }
    availableTargets.removeAll { $0.id == device.id }
    if let data = try? JSONEncoder().encode(savedDevices) {
      UserDefaults.standard.set(data, forKey: "twinportDevices")
    }
    if availableTargets.count == 1, !pendingShareURLs.isEmpty {
      let urls = pendingShareURLs
      let only = availableTargets[0]
      pendingShareURLs.removeAll()
      showDevicePicker = false
      confirmShare(to: only, urls: urls)
    } else if availableTargets.isEmpty {
      pendingShareURLs.removeAll()
      showDevicePicker = false
    }
  }
  func shareFiles(_ urls: [URL]) {
    let valid = urls.filter { $0.isFileURL }
    guard !valid.isEmpty else { return }
    NSApp.activate(ignoringOtherApps: true)
    var targets = [TargetDevice]()
    var currentPin: String? = nil
    let activeName = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if online {
      let pin = wireless ? UserDefaults.standard.string(forKey: "ferryPin") : nil
      currentPin = pin
      targets.append(
        TargetDevice(
          id: pin ?? "usb", name: title, address: wirelessAddress, pin: pin, mode: connection))
    }
    for saved in Self.dedupeDevices(savedDevices) {
      let samePin = currentPin != nil && saved.id == currentPin
      let savedName = saved.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let samePhone =
        online && !activeName.isEmpty && savedName == activeName
        && (!wireless || saved.address == wirelessAddress)
      if samePin || samePhone { continue }
      targets.append(saved)
    }
    targets = Self.dedupeDevices(targets)
    if targets.isEmpty {
      pendingShareURLs = valid
      message = "Connect your phone to send \(valid.count) \(valid.count == 1 ? "item" : "items")."
      return
    }
    if targets.count == 1 {
      sendToDownloads(valid)
      return
    }
    pendingShareURLs = valid
    availableTargets = targets
    showDevicePicker = true
  }
  func confirmShare(to device: TargetDevice, urls override: [URL]? = nil) {
    let urls = override ?? pendingShareURLs
    pendingShareURLs.removeAll()
    showDevicePicker = false
    guard !urls.isEmpty else { return }
    let activePin = wireless ? UserDefaults.standard.string(forKey: "ferryPin") : nil
    if online && (device.id == activePin || (device.id == "usb" && !wireless)) {
      sendToDownloads(urls)
      return
    }
    guard let ip = device.address, let pin = device.pin else { return }
    pendingShareURLs = urls
    useWiFi(ip, code: pin)
  }
  private func sendToDownloads(_ urls: [URL]) {
    guard !busy, !connecting, let key = session, !urls.isEmpty else {
      pendingShareURLs = urls
      message = "Finish the current transfer, then retry sending."
      return
    }
    transfer(key, volume, refreshPhone: true) { device in
      let folder = (try? device.folderID("Download")) ?? UInt32.max
      try upload(urls.map(local), to: folder, on: device, batch: device.control)
    }
  }
  @Published var checkingUpdate = false
  @Published var availableUpdate: AppUpdate?
  @Published var updateNotice: String?
  func pullSharedFromPhone(_ paths: [String]) {
    guard !busy, let key = session else { return }
    let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    transfer(
      key, volume,
      { [weak self] error in
        if error == nil {
          self?.message =
            "Received \(paths.count) shared \(paths.count == 1 ? "item" : "items") in Downloads."
        }
      }
    ) { device in
      guard let wifi = device.wifi else { return }
      for rel in paths {
        let parts = rel.split(separator: "/").map(String.init)
        guard let fileName = parts.last else { continue }
        var parentID: UInt32 = .max
        for part in parts.dropLast() {
          guard let folder = try wifi.list(parentID).first(where: { $0.directory && $0.name == part })
          else { continue }
          parentID = folder.id
        }
        guard let entry = try wifi.list(parentID).first(where: { !$0.directory && $0.name == fileName })
        else { continue }
        let stem = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var target = downloads.appendingPathComponent(fileName)
        var i = 2
        while fm.fileExists(atPath: target.path) {
          let next = ext.isEmpty ? "\(stem)-\(i)" : "\(stem)-\(i).\(ext)"
          target = downloads.appendingPathComponent(next)
          i += 1
        }
        try download(entry, to: target, on: device, batch: device.control)
      }
    }
  }
  func checkUpdates() {
    guard !checkingUpdate else { return }
    checkingUpdate = true
    DispatchQueue.global(qos: .userInitiated).async {
      let result = Result { try AppUpdate.latest() }
      DispatchQueue.main.async {
        self.checkingUpdate = false
        switch result {
        case .success(let update?):
          self.availableUpdate = update
        case .success(nil):
          self.updateNotice = "Lightspeed \(AppUpdate.currentVersion) is up to date."
        case .failure(let error):
          self.error = "Couldn’t check for updates.\n\n\(error.localizedDescription)"
        }
      }
    }
  }
  func downloadUpdate(_ update: AppUpdate) {
    availableUpdate = nil
    checkingUpdate = true
    message = "Updating to Lightspeed \(update.version)…"
    DispatchQueue.global(qos: .userInitiated).async {
      let result = Result { try update.installInPlace() }
      DispatchQueue.main.async {
        self.checkingUpdate = false
        if case .failure(let error) = result {
          self.message = ""
          self.error = "Couldn’t update.\n\n\(error.localizedDescription)"
        }
      }
    }
  }
  private var testOnConnect = CommandLine.arguments.contains("--test-links")
  @Published var connection = "USB"
  @Published var connecting = false
  @Published var setupMessage = ""
  private var nextCheck = Date.distantPast
  private var polling = false
  private var pollMisses = 0
  private static func loadDeviceToken() -> String {
    let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Twinport", isDirectory: true)
    let file = dir.appendingPathComponent("device.token")
    if let raw = try? String(contentsOf: file, encoding: .utf8) {
      let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if clean.count == 64, clean.allSatisfy({ $0.isHexDigit }) { return clean }
    }
    var bytes = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
      return (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "")
        .lowercased()
    }
    let created = bytes.map { String(format: "%02x", $0) }.joined()
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    fm.createFile(
      atPath: file.path, contents: Data(created.utf8),
      attributes: [.posixPermissions: NSNumber(value: 0o600)])
    return created
  }
  private var token = Browser.loadDeviceToken()
  private var cableSuppressed = false
  @Published var cableStatus = ""
  func retryCable() {
    cableSuppressed = false
    nextCable = .distantPast
    tryCable()
  }
  private var nextCable = Date.distantPast
  @Published var confirmation = ""
  var wireless: Bool { wirelessAddress != nil }
  var canInstall: Bool { online && !wireless && !busy && !connecting }
  func installer() {
    guard canInstall, let key = session,
      let apk = Bundle.main.url(forResource: "Lightspeed", withExtension: "apk")
    else { return }
    showWiFi = false
    transfer(
      key, volume, refreshPhone: true,
      { [weak self] error in
        if error == nil { self?.message = "Open Lightspeed.apk in Downloads on your phone." }
      }
    ) { device in
      let folder = try device.folderID("Download")
      var entry = try local(apk)
      entry.name = "Lightspeed.apk"
      if let existing = try device.list(folder).first(where: { $0.name == entry.name }),
        !existing.directory, existing.size == entry.size {
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        try device.receive(existing, temp)
        if fm.contentsEqual(atPath: temp.path, andPath: apk.path) { return }
      }
      try upload([entry], to: folder, on: device)
    }
  }
  func useWiFi(_ address: String, code: String = "") {
    guard !busy, !connecting else { return }
    let ip = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard CableOffer.validIP(ip) else {
      setupMessage = "Enter the Wi-Fi address shown in Lightspeed on your phone."
      return
    }
    confirmation = ""
    connecting = true
    setupMessage = "Connecting…"
    let known = code.count == 64 ? code : nil
    let auth = token
    queue.async { [self] in
      do {
        let pin = try known ?? Wire.fingerprint(ip)
        DispatchQueue.main.async {
          self.confirmation = Wire.code(pin, auth)
          self.setupMessage = "Approve only if these four digits match on your phone."
        }
        let link = Wireless(Wire(ip, pin, auth))
        let name = try link.connect()
        try attach(link, name: name, cable: false)
      } catch {
        DispatchQueue.main.async {
          self.connecting = false
          self.confirmation = ""
          self.setupMessage = error.localizedDescription
        }
      }
    }
  }
  private func attach(_ link: Wireless, name: String, cable: Bool) throws {
    let files = try sorted(link.list(.max))
    phone.openWireless(link, name: name, keepUSB: cable)
    link.checkCable()
    _ = try? link.wire.call("hello", to: link.readyInfo, timeout: 4)
    let label = link.usb.connected ? "USB + Wi-Fi" : "Wi-Fi"
    let key = phone.session
    let stores = phone.volumes
    DispatchQueue.main.async {
      self.token = link.wire.token
      self.wirelessAddress = link.wire.ip
      self.session = key
      self.connection = label
      self.title = name
      self.volumes = stores
      self.volume = 1
      self.presentDevice = nil
      self.android = files
      self.path = []
      self.phoneHistory = History()
      self.showWiFi = false
      self.connecting = false
      self.confirmation = ""
      self.message = ""
      self.setupMessage = ""
      self.cableSuppressed = false
      self.cableStatus = ""
      UserDefaults.standard.set(link.wire.ip, forKey: "ferryIP")
      UserDefaults.standard.set(link.wire.pin, forKey: "ferryPin")
      UserDefaults.standard.set(true, forKey: "ferryAuto")
      self.rememberDevice(name: name, ip: link.wire.ip, pin: link.wire.pin, mode: label)
      if !self.pendingShareURLs.isEmpty {
        let queued = self.pendingShareURLs
        self.pendingShareURLs.removeAll()
        self.sendToDownloads(queued)
      }
      if self.testOnConnect {
        self.testOnConnect = false
        self.runLinkTest(log: true)
      }
    }
  }
  private func tryCable() {
    guard !polling, !connecting, !busy, !probing, online, !wireless, !cableSuppressed,
      Date() >= nextCable
    else { return }
    nextCable = Date().addingTimeInterval(3)
    polling = true
    let key = session
    queue.async { [self] in
      let result = Result { try phone.offer() }
      DispatchQueue.main.async {
        self.polling = false
        guard self.session == key, !self.connecting, !self.busy, !self.wireless,
          !self.cableSuppressed
        else { return }
        let current: CableOffer
        switch result {
        case .failure(let error): self.cableStatus = error.localizedDescription; return
        case .success(nil): self.cableStatus = ""; return
        case .success(let offer?): current = offer
        }
        self.connecting = true
        self.cableStatus = "Pairing over USB…"
        let auth = self.token
        self.queue.async {
          do {
            let (link, name) = try self.phone.pairCable(current, token: auth)
            try self.attach(link, name: name, cable: true)
          } catch {
            DispatchQueue.main.async {
              self.connecting = false
              self.cableStatus = error.localizedDescription
              self.nextCable = Date().addingTimeInterval(12)
            }
          }
        }
      }
    }
  }
  func runLinkTest(log: Bool = false) {
    guard !busy, wireless, let key = session else { return }
    transfer(
      key, volume,
      { error in
        if let error, log {
          try? error.localizedDescription.write(
            to: fm.temporaryDirectory.appendingPathComponent("Ferry-connection-result.txt"),
            atomically: true, encoding: .utf8)
        }
      }
    ) { device in
      guard let link = device.wifi else { throw CopyInterruption.disconnected }
      let report = try link.testLinks(device.control)
      if log {
        try? report.write(
          to: fm.temporaryDirectory.appendingPathComponent("Ferry-connection-result.txt"),
          atomically: true, encoding: .utf8)
      }
      DispatchQueue.main.async { self.testResult = report }
    }
  }
  func useUSB(manual: Bool = true) {
    guard !busy, !connecting else { return }
    if manual {
      cableSuppressed = true
      UserDefaults.standard.set(false, forKey: "ferryAuto")
    }
    lostPhone()
    wirelessAddress = nil
    connection = "USB"
    message = ""
    check(force: true)
  }
  func pollWireless() {
    guard !connecting, !busy, !polling, Date() >= nextCheck else { return }
    nextCheck = Date().addingTimeInterval(4)
    polling = true
    let key = session
    queue.async { [self] in
      let link = phone.wifi
      link?.checkCable()
      let active =
        link?.alive == true
        && (try? link?.wire.call("hello", to: link?.readyInfo ?? "", timeout: 10)) != nil
      let label = link?.usb.connected == true ? "USB + Wi-Fi" : "Wi-Fi"
      let incoming: [String]
      if active, let data = try? link?.wire.call("inbox", timeout: 4), !data.isEmpty {
        incoming = String(decoding: data, as: UTF8.self)
          .split(separator: "\n")
          .compactMap { Data(base64Encoded: String($0)).flatMap { String(data: $0, encoding: .utf8) } }
      } else {
        incoming = []
      }
      let incomingClips: [String]
      if active, let clips = try? link?.pullClips(), !clips.isEmpty {
        incomingClips = clips
      } else {
        incomingClips = []
      }
      DispatchQueue.main.async {
        self.polling = false
        guard self.session == key, self.wireless, !self.busy else { return }
        if active {
          self.pollMisses = 0
          if self.connection != label { self.connection = label }
          if !incoming.isEmpty { self.pullSharedFromPhone(incoming) }
          if !incomingClips.isEmpty { self.handleIncomingClips(incomingClips) }
        } else {
          self.pollMisses += 1
          if self.pollMisses >= 2 {
            self.pollMisses = 0
            self.useUSB(manual: false)
          }
        }
      }
    }
  }
  func reconnectAutomatically() {
    let defaults = UserDefaults.standard
    guard !online, !busy, !connecting, !polling, !probing, !showWiFi, Date() >= nextCheck,
      defaults.bool(forKey: "ferryAuto"), let ip = defaults.string(forKey: "ferryIP"),
      let pin = defaults.string(forKey: "ferryPin")
    else { return }
    nextCheck = Date().addingTimeInterval(12)
    polling = true
    let auth = token
    DispatchQueue.global(qos: .utility).async {
      let wire = Wire(ip, pin, auth)
      let reachable = (try? wire.start()) != nil
      wire.close()
      DispatchQueue.main.async {
        self.polling = false
        if reachable && UserDefaults.standard.bool(forKey: "ferryAuto") && !self.busy
          && !self.wireless && !self.online && !self.showWiFi && !self.connecting
        {
          self.showWiFi = true
          self.useWiFi(ip, code: pin)
        }
      }
    }
  }
  @Published var macHistory = History<URL>()
  @Published var phoneHistory = History<PhoneLocation>()
  @Published var activeRemote = false
  func canMove(_ remote: Bool, forward: Bool) -> Bool {
    if remote {
      return online && !busy && !(forward ? phoneHistory.future : phoneHistory.past).isEmpty
    }
    return !(forward ? macHistory.future : macHistory.past).isEmpty
  }
  func navigate(_ remote: Bool, forward: Bool) {
    guard canMove(remote, forward: forward) else { return }
    let move: Navigation = forward ? .forward : .back
    if remote, let next = (forward ? phoneHistory.future : phoneHistory.past).last {
      open(next.path, volume: next.volume, move: move)
    } else if !remote, let next = (forward ? macHistory.future : macHistory.past).last {
      browse(next, move: move)
    }
  }
  func up(_ remote: Bool) {
    if remote { open(Array(path.dropLast())) } else { browse(folder.deletingLastPathComponent()) }
  }
  @Published var folder = fm.homeDirectoryForCurrentUser
  @Published var mac = [Entry]()
  @Published var android = [Entry]()
  @Published var path = [Entry]()
  @Published var volumes = [Volume]()
  @Published var volume: UInt32 = 0
  @Published var title = "Android"
  @Published var hint = "Waiting for Android"
  @Published var busy = false
  @Published var message = ""
  @Published var error: String?
  @Published var copying = false
  @Published var paused = false
  @Published var stopping = false
  @Published var editing: EditSession?
  private var control: CopyControl?
  private var presentDevice: (() -> Bool)?
  private var batchFailure: Error?
  func togglePause() {
    guard copying, !stopping else { return }
    paused.toggle()
    control?.pause(paused)
  }
  func stop() {
    stopping = true
    control?.stop()
  }
  func disconnectedDuringWork() {
    control?.stop(.disconnected)
    lostPhone()
    error =
      wireless
      ? "Phone disconnected. Reconnect USB or Wi-Fi."
      : copying
        ? CopyInterruption.disconnected.localizedDescription
        : "Phone disconnected. Reconnect and unlock your phone."
  }
  private func lostPhone() {
    streamServer?.stop()
    streamServer = nil
    lastLink = nil
    cableStatus = ""
    session = nil
    presentDevice = nil
    android = []
    activeRemote = false
    volumes = []
    path = []
    phoneHistory = History()
    title = "Android"
    hint = "Phone disconnected"
    message = "Phone disconnected"
  }
  private(set) var session: UUID?
  private let phone = Phone()
  private let queue = DispatchQueue(label: "usb.mtp", qos: .userInitiated)
  private var probing = false
  private var timer: Timer?
  var online: Bool { session != nil }
  init(autoConnect: Bool = true) {

    browse(folder)
    guard autoConnect else { return }
    check()
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      guard let self else { return }
      if self.wireless {
        self.pollWireless()
        return
      }
      self.tryCable()
      self.reconnectAutomatically()
      if self.busy, self.presentDevice?() == false {
        self.disconnectedDuringWork()
      } else {
        self.check()
      }
    }
  }
  func browse(_ url: URL, move: Navigation = .visit) {
    do {
      mac = sorted(try contents(url))
      if folder.path != url.path {
        activeRemote = false
        macHistory.commit(from: folder, to: url, move: move)
        folder = url
      }
    } catch { self.error = error.localizedDescription }
  }
  func sorted(_ items: [Entry]) -> [Entry] {
    items.sorted { a, b in
      a.directory != b.directory
        ? a.directory : a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
  }
  func check(force: Bool = false) {
    guard !probing, !busy, !connecting, !polling else { return }
    if let address = wirelessAddress {
      if force {
        if online {
          open(path)
        } else {
          showWiFi = true
          useWiFi(address, code: UserDefaults.standard.string(forKey: "ferryPin") ?? "")
        }
      }
      return
    }
    probing = true
    let previous = session
    queue.async { [self] in
      defer { DispatchQueue.main.async { self.probing = false } }
      if !force && previous != nil && phone.connected { return }
      phone.close()
      do {
        try phone.connect()
        let items = try sorted(phone.list(.max))
        let probe = phone.presenceCheck
        let (key, name, stores, id) = (phone.session, phone.model, phone.volumes, phone.volume)
        DispatchQueue.main.async {
          self.presentDevice = probe
          self.session = key
          self.title = name
          self.volumes = stores
          self.volume = id
          self.android = items
          self.phoneHistory = History()
          self.path = []
          self.message = ""
          self.nextCable = .distantPast
          self.tryCable()
        }
      } catch {
        phone.close()
        DispatchQueue.main.async {
          if previous != nil {
            self.cableSuppressed = false
            self.lostPhone()
          }
          self.session = nil
          self.activeRemote = false
          self.android = []
          self.volumes = []
          self.title = "Android"
          self.hint = error.localizedDescription
          self.phoneHistory = History()
          self.path = []
        }
      }
    }
  }
  var staleTempFiles: [Entry] {
    guard online, !busy else { return [] }
    return android.filter {
      !$0.directory && $0.name.hasPrefix("Ferry-") && $0.name.hasSuffix(".part")
        && UUID(uuidString: String($0.name.dropFirst(6).dropLast(5))) != nil
    }
  }
  func cleanTempFiles() {
    let items = staleTempFiles
    guard !items.isEmpty, !busy else { return }
    changePhone(session: session) { phone, parent in try phone.remove(items, parent: parent) }
  }
  func open(_ route: [Entry], volume requested: UInt32? = nil, move: Navigation = .visit) {
    guard !busy, !connecting, let key = session else { return }
    busy = true
    message = "Reading folder…"
    let id = requested ?? volume
    queue.async { [self] in
      do {
        guard phone.session == key else { throw Failure("Device changed.") }
        phone.volume = id
        let files = try sorted(phone.list(route.last?.id ?? .max))
        DispatchQueue.main.async {
          guard self.session == key else {
            self.busy = false
            return
          }
          self.activeRemote = true
          self.phoneHistory.commit(
            from: PhoneLocation(volume: self.volume, path: self.path),
            to: PhoneLocation(volume: id, path: route), move: move)
          self.android = files
          self.path = route
          self.volume = id
          self.busy = false
          self.message = ""
        }
      } catch {
        DispatchQueue.main.async {
          if self.presentDevice?() == false || self.session == nil {
            self.lostPhone()
            self.error = "Phone disconnected. Reconnect and unlock your phone."
          } else {
            self.error = error.localizedDescription
          }
          self.busy = false
          self.message = ""
        }
      }
    }
  }
  func push(_ urls: [URL]) {
    guard !busy, !connecting, let key = session, !urls.isEmpty else { return }
    let parent = path.last?.id ?? UInt32.max
    transfer(key, volume, refreshPhone: true) { device in
      try upload(urls.map(local), to: parent, on: device, batch: device.control)
    }
  }
  func promise(_ items: [Entry], exactURL: Bool = false) -> (URL, @escaping (Error?) -> Void) ->
    Void
  {
    let key = session
    let id = volume
    return { [self] destination, done in
      guard let key, key == session else {
        done(Failure("Device changed."))
        return
      }
      transfer(key, id, done) { device in
        guard let gate = device.control else { throw CopyInterruption.stopped }
        try downloadSelection(items, to: destination, exactURL: exactURL, on: device, batch: gate)
      }
    }
  }
  private var pending = 0
  private func transfer(
    _ key: UUID, _ id: UInt32, refreshPhone: Bool = false,
    _ done: @escaping (Error?) -> Void = { _ in }, work: @escaping (Phone) throws -> Void
  ) {
    if pending == 0 {
      let batch = CopyControl()
      display.progress = CopyProgress()
      batch.update = { [weak self, weak batch] progress in
        DispatchQueue.main.async {
          if let self, let batch, self.control === batch { self.display.progress = progress }
        }
      }
      control = batch
      batchFailure = nil
      copying = true
      paused = false
      stopping = false
    }
    guard let gate = control else { return }
    pending += 1
    busy = true
    message = "Preparing transfer…"
    let current = path.last?.id ?? UInt32.max
    let store = volume
    queue.async { [self] in
      phone.control = gate
      let result = Result {
        try gate.checkpoint()
        guard phone.session == key, phone.connected else { throw CopyInterruption.disconnected }
        phone.volume = id
        try work(phone)
      }
      phone.control = nil
      phone.volume = store
      let stillConnected = phone.connected
      if !stillConnected { gate.stop(.disconnected) }
      let files =
        refreshPhone && phone.session == key && stillConnected
        ? try? sorted(phone.list(current)) : nil
      let summary = gate.summary
      DispatchQueue.main.async {
        self.pending -= 1
        var failure: Error? = gate.interruption
        if failure == nil, case .failure(let e) = result { failure = e }
        if let failure { self.batchFailure = failure }
        if let files, self.session == key { self.android = files }
        if self.pending == 0 {
          self.busy = false
          self.copying = false
          self.paused = false
          self.stopping = false
          self.control = nil
          if let problem = self.batchFailure {
            if let reason = problem as? CopyInterruption, reason == .stopped {
              self.message = "Transfer stopped"
            } else {
              if problem as? CopyInterruption == .disconnected { self.lostPhone() }
              self.message = self.online ? "Transfer interrupted" : "Phone disconnected"
              self.error =
                self.wireless && !self.online
                ? "Both connections are unavailable. Reconnect USB or Wi-Fi."
                : problem.localizedDescription
            }
          } else {
            let last = self.display.progress
            self.message = summary.isEmpty ? "Done" : summary
            if last.usbBytes > 0 && last.wifiBytes > 0 {
              self.message += "  ·  Last file: " + last.pathSummary
            }
          }
          if !refreshPhone { self.browse(self.folder) }
          self.check()
          if self.wireless {
            self.nextCheck = Date.distantPast
            self.pollWireless()
          }
        }
        done(failure)
      }
    }
  }
}

extension Browser {
  func changePhone(session expected: UUID?, _ action: @escaping (Phone, UInt32) throws -> Void) {
    guard !busy, !connecting, let key = session, expected == key else { return }
    let parent = path.last?.id ?? .max
    transfer(key, volume, refreshPhone: true) { p in try action(p, parent) }
  }
  func edit(_ item: Entry) {
    guard !busy, editing == nil, let key = session else { return }
    do {
      try validate(item.name)
      let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Twinport/Edits/\(UUID())")
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
      let edit = EditSession(
        item: item, parent: path.last?.id ?? .max, volume: volume, session: key,
        url: dir.appendingPathComponent(item.name),
        original: dir.appendingPathComponent(".original-\(UUID())"))
      transfer(
        key, volume,
        { [weak self] error in
          guard error == nil else { return }
          self?.editing = edit
          let type = UTType(filenameExtension: edit.url.pathExtension) ?? .data
          if type.conforms(to: .text),
            let textEdit = NSWorkspace.shared.urlForApplication(
              withBundleIdentifier: "com.apple.TextEdit")
          {
            NSWorkspace.shared.open(
              [edit.url], withApplicationAt: textEdit,
              configuration: NSWorkspace.OpenConfiguration()
            ) { _, failure in
              if failure != nil {
                DispatchQueue.main.async {
                  NSWorkspace.shared.activateFileViewerSelecting([edit.url])
                }
              }
            }
            return
          }
          if type.conforms(to: .image) || type.conforms(to: .pdf)
            || type.conforms(to: .audiovisualContent)
          {
            if NSWorkspace.shared.open(edit.url) { return }
          }
          NSWorkspace.shared.activateFileViewerSelecting([edit.url])
        }
      ) { p in
        try download(item, to: edit.url, on: p)
        try fm.copyItem(at: edit.url, to: edit.original)
      }
    } catch { self.error = error.localizedDescription }
  }
  func saveEdit() {
    guard let edit = editing, !busy else { return }
    guard edit.session == session else {
      error = "Device session changed. Reveal the Mac copy and copy it manually after reconnecting."
      return
    }
    transfer(
      edit.session, edit.volume, refreshPhone: true,
      { [weak self] error in
        if error == nil {
          self?.editing = nil
          try? fm.removeItem(at: edit.original)
        }
      }
    ) { p in try p.replace(edit) }
  }
}
