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
  private var streamServer: StreamServer?
  private lazy var previewWindow: FilePreview = {
    let panel = FilePreview(
      contentRect: .zero, styleMask: [.titled, .closable, .resizable],
      backing: .buffered, defer: true)
    panel.isReleasedWhenClosed = false
    return panel
  }()

  func preview(_ item: Entry) {
    guard !item.directory else { return }
    let type = UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data
    let media = type.conforms(to: .movie) || type.conforms(to: .audio)
    if let url = item.url {
      previewWindow.show(url, name: item.name, media: media)
      return
    }
    guard online, !busy else { return }
    if !wireless || !media {
      let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      do {
        try validate(item.name)
        try fm.createDirectory(
          at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        promise([item])(dir) { [weak self] error in
          guard let self, error == nil else { try? fm.removeItem(at: dir); return }
          self.previewWindow.show(
            dir.appendingPathComponent(item.name), name: item.name, media: media, temporary: dir)
        }
      } catch { self.error = error.localizedDescription }
      return
    }
    guard let link = phone.wifi else {
      error = "Connect over Wi-Fi to open files directly without downloading."
      return
    }
    guard let remotePath = try? link.path(item.id) else {
      error = "Folder changed. Refresh and try again."
      return
    }
    do {
      if streamServer == nil {
        streamServer = StreamServer(
          ip: link.wire.ip, pin: link.wire.pin, authToken: link.wire.token)
      }
      let url = try streamServer!.register(remotePath: remotePath, name: item.name, size: item.size)
      message = "Streaming \(item.name)…"
      previewWindow.show(url, name: item.name, media: true)
    } catch {
      self.error = error.localizedDescription
    }
  }
  var onOpenWindow: (() -> Void)?
  private var pendingSharePin: String?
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
    let cleaned = dedupeDevices(list.filter { $0.pin.flatMap(savedToken) != nil })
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
    let defaults = UserDefaults.standard
    if let pin = device.pin { try? fm.removeItem(at: Self.credentialFile(pin)) }
    if let pin = device.pin, pin == defaults.string(forKey: "ferryPin") {
      defaults.set(false, forKey: "ferryAuto")
      defaults.removeObject(forKey: "ferryIP")
      defaults.removeObject(forKey: "ferryPin")
      discovery.stop()
    }
    savedDevices.removeAll { $0.id == device.id }
    availableTargets.removeAll { $0.id == device.id }
    if let data = try? JSONEncoder().encode(savedDevices) {
      UserDefaults.standard.set(data, forKey: "twinportDevices")
    }
    if availableTargets.isEmpty {
      pendingShareURLs.removeAll()
      showDevicePicker = false
    }
  }
  func shareFiles(_ urls: [URL]) {
    pendingSharePin = nil
    let valid = urls.filter { $0.isFileURL }
    guard !valid.isEmpty else { return }
    if let onOpenWindow {
      onOpenWindow()
    } else {
      NSApp.activate(ignoringOtherApps: true)
    }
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
      let label = valid.count == 1 ? "item" : "items"
      message = "Waiting for your phone to connect to send \(valid.count) \(label)…"
      return
    }
    if targets.count == 1 {
      confirmShare(to: targets[0], urls: valid)
      return
    }
    pendingShareURLs = valid
    availableTargets = targets
    showDevicePicker = true
  }
  private func flushPendingShareIfReady(connectedPin: String?, clearMismatch: Bool = false) {
    guard !pendingShareURLs.isEmpty, !showDevicePicker else { return }
    guard pendingSharePin == nil || pendingSharePin == connectedPin else {
      if clearMismatch {
        pendingShareURLs.removeAll()
        pendingSharePin = nil
      }
      return
    }
    let queued = pendingShareURLs
    pendingShareURLs.removeAll()
    pendingSharePin = nil
    sendToDownloads(queued)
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
    guard !busy, !connecting else {
      message = "Finish the current transfer, then retry sending."; return
    }
    pendingShareURLs = urls
    pendingSharePin = pin
    useWiFi(ip, code: pin)
  }
  private func sendToDownloads(_ urls: [URL]) {
    guard !busy, !connecting, let key = session, !urls.isEmpty else {
      pendingShareURLs.removeAll()
      message = "Finish the current transfer, then retry sending."
      return
    }
    transfer(key, volume, refreshPhone: true) { device in
      let folder = (try? device.folderID("Download")) ?? UInt32.max
      try upload(urls.map(local), to: folder, on: device, batch: device.control)
    }
  }
  @Published var checkingUpdate = false
  @Published var updateStatus: UpdateStatus = .idle
  @Published var availableUpdate: AppUpdate?
  @Published var updateNotice: String?
  private var autoUpdateStarted = false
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
          guard
            let folder = try wifi.list(parentID).first(where: { $0.directory && $0.name == part })
          else { continue }
          parentID = folder.id
        }
        guard
          let entry = try wifi.list(parentID).first(where: { !$0.directory && $0.name == fileName })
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
  func startAutoUpdate() {
    guard !autoUpdateStarted, !checkingUpdate else { return }
    guard ProcessInfo.processInfo.environment["LIGHTSPEED_AUTO_UPDATE"] != "0" else { return }
    guard AppUpdate.appBundle() != nil else { return }
    autoUpdateStarted = true
    checkingUpdate = true
    updateStatus = .checking
    DispatchQueue.global(qos: .utility).async {
      let result = Result { try AppUpdate.latest() }
      DispatchQueue.main.async {
        self.checkingUpdate = false
        switch result {
        case .success(let update?):
          if !self.busy && !self.copying && self.editing == nil && self.pendingShareURLs.isEmpty {
            self.downloadUpdate(update)
          } else {
            self.updateStatus = .available(update)
            self.availableUpdate = update
          }
        case .success(nil):
          self.updateStatus = .current
        case .failure:
          // Stay silent on background launch checks when offline or rate-limited.
          self.updateStatus = .idle
        }
      }
    }
  }
  func checkUpdates() {
    guard !checkingUpdate else { return }
    checkingUpdate = true
    updateStatus = .checking
    DispatchQueue.global(qos: .userInitiated).async {
      let result = Result { try AppUpdate.latest() }
      DispatchQueue.main.async {
        self.checkingUpdate = false
        switch result {
        case .success(let update?):
          self.updateStatus = .available(update)
          self.availableUpdate = update
        case .success(nil):
          self.updateStatus = .current
          self.updateNotice = "Lightspeed \(AppUpdate.currentVersion) is up to date."
        case .failure(let error):
          self.updateStatus = .failed(error.localizedDescription)
          self.error = "Couldn’t check for updates.\n\n\(error.localizedDescription)"
        }
      }
    }
  }
  func downloadUpdate(_ update: AppUpdate) {
    if case .downloading = updateStatus { return }
    if case .installing = updateStatus { return }
    availableUpdate = nil
    checkingUpdate = true
    updateStatus = .downloading(percent: nil)
    message = "Downloading Lightspeed \(update.version)…"
    DispatchQueue.global(qos: .userInitiated).async {
      var lastPercent = -1
      let result = Result {
        try update.installInPlace { progress in
          DispatchQueue.main.async {
            switch progress {
            case .downloading(let downloaded, let total):
              let pct = UpdateProgress.downloadPercent(downloaded: downloaded, total: total)
              if let pct {
                guard pct != lastPercent else { return }
                lastPercent = pct
                self.updateStatus = .downloading(percent: pct)
                self.message = "Downloading Lightspeed \(update.version)… \(pct)%"
              } else {
                self.updateStatus = .downloading(percent: nil)
                self.message = "Downloading Lightspeed \(update.version)…"
              }
            case .installing:
              self.updateStatus = .installing
              self.message = "Installing Lightspeed \(update.version)…"
            }
          }
        }
      }
      DispatchQueue.main.async {
        self.checkingUpdate = false
        switch result {
        case .success:
          self.updateStatus = .installing
        case .failure(let error):
          self.updateStatus = .failed(error.localizedDescription)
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
  // Persist a separate random credential only after both devices approve trust.
  private static func credentialFile(_ pin: String) -> URL {
    fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Twinport", isDirectory: true)
      .appendingPathComponent(digest(Data(pin.utf8)) + ".token")
  }
  private static func savedToken(_ pin: String) -> String? {
    guard let raw = try? String(contentsOf: credentialFile(pin), encoding: .utf8),
      raw.utf8.count == 64, raw.allSatisfy({ $0.isHexDigit })
    else { return nil }
    return raw
  }
  private static func pairingToken(_ pin: String) throws -> String {
    if let saved = savedToken(pin) { return saved }
    var bytes = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
      throw Failure("Could not create a pairing credential.")
    }
    return bytes.map { String(format: "%02x", $0) }.joined()
  }
  static func requiresInteractiveApproval(trusted: Bool, savedMatches: Bool) -> Bool {
    !(trusted && savedMatches)
  }
  private func approvePairing(_ link: Wireless, interactive: Bool) throws {
    let wire = link.wire
    if !Self.requiresInteractiveApproval(
      trusted: link.trusted, savedMatches: Self.savedToken(wire.pin) == wire.token)
    {
      return
    }
    guard interactive else { throw Failure("Trust required.") }
    let accepted = DispatchQueue.main.sync {
      let alert = NSAlert()
      alert.messageText = "Connect to this phone?"
      alert.informativeText =
        "Continue only if you just approved code "
        + Wire.code(wire.pin, wire.token) + " on your Android phone."
      alert.addButton(withTitle: "Cancel")
      alert.addButton(withTitle: link.trusted ? "Trust and Connect" : "Connect Once")
      return alert.runModal() == .alertSecondButtonReturn
    }
    guard accepted else { throw Failure("Pairing cancelled.") }
    let file = Self.credentialFile(wire.pin)
    if link.trusted {
      try fm.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      guard
        fm.createFile(
          atPath: file.path, contents: Data(wire.token.utf8),
          attributes: [.posixPermissions: 0o600])
      else { throw Failure("Could not save pairing.") }
    } else {
      try? fm.removeItem(at: file)
    }
  }
  private var cableSuppressed = false
  @Published var cableStatus = ""
  func retryCable() {
    cableSuppressed = false
    UserDefaults.standard.set(false, forKey: "cablePaused")
    nextCable = .distantPast
    tryCable(interactive: true)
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
        !existing.directory, existing.size == entry.size
      {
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
    queue.async { [self] in
      do {
        let pin = try known ?? Wire.fingerprint(ip)
        let auth = try Self.pairingToken(pin)
        DispatchQueue.main.async {
          self.confirmation = Wire.code(pin, auth)
          self.setupMessage = "Approve only if these four digits match on your phone."
        }
        let link = Wireless(Wire(ip, pin, auth))
        let name = try link.connect()
        try attach(link, name: name, cable: false, interactive: true)
      } catch {
        DispatchQueue.main.async {
          self.connecting = false
          self.confirmation = ""
          self.pendingShareURLs.removeAll()
          self.pendingSharePin = nil
          self.setupMessage = error.localizedDescription
          if !self.showWiFi { self.message = error.localizedDescription }
        }
      }
    }
  }
  private func attach(_ link: Wireless, name: String, cable: Bool, interactive: Bool) throws {
    try approvePairing(link, interactive: interactive)
    let files = try sorted(link.list(.max))
    phone.openWireless(link, name: name, keepUSB: cable)
    link.checkCable()
    _ = try? link.wire.call("hello", to: link.readyInfo, timeout: 4)
    let label = link.usb.connected ? "USB + Wi-Fi" : "Wi-Fi"
    let key = phone.session
    let stores = phone.volumes
    DispatchQueue.main.async {
      self.discovery.stop()
      self.pollMisses = 0
      self.nextCheck = .distantPast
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
      UserDefaults.standard.set(false, forKey: "cablePaused")
      self.cableStatus = ""
      UserDefaults.standard.set(link.wire.ip, forKey: "ferryIP")
      UserDefaults.standard.set(link.wire.pin, forKey: "ferryPin")
      UserDefaults.standard.set(link.trusted, forKey: "ferryAuto")
      if link.trusted {
        self.rememberDevice(name: name, ip: link.wire.ip, pin: link.wire.pin, mode: label)
      }
      self.flushPendingShareIfReady(connectedPin: link.wire.pin, clearMismatch: true)
      if self.testOnConnect {
        self.testOnConnect = false
        self.runLinkTest(log: true)
      }
    }
  }
  private func tryCable(interactive: Bool = false) {
    guard !polling, !connecting, !busy, !probing, online, !wireless, !cableSuppressed,
      !UserDefaults.standard.bool(forKey: "cablePaused"), Date() >= nextCable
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
        guard let auth = try? Self.pairingToken(current.fingerprint) else {
          self.cableSuppressed = true
          self.cableStatus = "Could not create pairing credential."
          return
        }
        if Self.savedToken(current.fingerprint) == nil {
          guard interactive else {
            self.cableSuppressed = true
            self.cableStatus = "Wi-Fi pairing available — open Connection to pair."
            return
          }
          self.connecting = true
          self.showWiFi = true
          self.cableStatus =
            "Approve on Android only if this code matches: "
            + Wire.code(current.fingerprint, auth)
        } else {
          self.connecting = true
          self.cableStatus =
            "Connecting over USB + Wi-Fi… Code " + Wire.code(current.fingerprint, auth)
        }
        self.queue.async {
          do {
            let (link, name) = try self.phone.pairCable(current, token: auth)
            try self.attach(link, name: name, cable: true, interactive: interactive)
          } catch {
            DispatchQueue.main.async {
              self.connecting = false
              self.cableSuppressed = true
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
  func useUSB(manual: Bool = true, notice: String? = nil) {
    guard !busy, !connecting else { return }
    if manual {
      discovery.stop()
      cableSuppressed = true
      UserDefaults.standard.set(true, forKey: "cablePaused")
      UserDefaults.standard.set(false, forKey: "ferryAuto")
    }
    lostPhone()
    wirelessAddress = nil
    connection = "USB"
    message = notice ?? ""
    if let notice { hint = notice }
    check(force: true, keepMessage: notice != nil)
  }
  func pollWireless() {
    guard !connecting, !busy, !polling, Date() >= nextCheck else { return }
    nextCheck = Date().addingTimeInterval(4)
    polling = true
    let key = session
    queue.async { [self] in
      let link = phone.wifi
      link?.checkCable()
      var active = false
      if let link, link.alive {
        do {
          try link.wire.call("hello", to: link.readyInfo, timeout: 10)
          active = true
        } catch let error as WireError where error.stopped {
          link.alive = false
        } catch {
          active = false
        }
      }
      let stoppedByHost = link?.stoppedByHost == true
      let hasUSB = link?.usb.connected == true
      let label = hasUSB ? "USB + Wi-Fi" : "Wi-Fi"
      let incoming: [String]
      if active, let data = try? link?.wire.call("inbox", timeout: 4), !data.isEmpty {
        incoming = String(decoding: data, as: UTF8.self)
          .split(separator: "\n")
          .compactMap {
            Data(base64Encoded: String($0)).flatMap { String(data: $0, encoding: .utf8) }
          }
      } else {
        incoming = []
      }
      DispatchQueue.main.async {
        self.polling = false
        guard self.session == key, self.wireless, !self.busy else { return }
        if active {
          self.pollMisses = 0
          if self.connection != label { self.connection = label }
          if !incoming.isEmpty { self.pullSharedFromPhone(incoming) }
        } else if stoppedByHost || link?.alive == false {
          self.pollMisses = 0
          let note =
            stoppedByHost
            ? (hasUSB
              ? "Android stopped sharing over Wi-Fi. Using USB."
              : "Android stopped sharing over Wi-Fi.")
            : nil
          if stoppedByHost {
            // Pause auto-reconnect briefly after an explicit stop on Android.
            self.nextCheck = Date().addingTimeInterval(15)
          }
          self.useUSB(manual: false, notice: note)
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
  private let discovery = PhoneDiscovery()
  private var resuming = false
  func reconnectAutomatically() {
    let defaults = UserDefaults.standard
    guard !online, !busy, !connecting, !resuming, !polling, !probing, !showWiFi,
      Date() >= nextCheck, defaults.bool(forKey: "ferryAuto"),
      let ip = defaults.string(forKey: "ferryIP"), CableOffer.validIP(ip),
      let pin = defaults.string(forKey: "ferryPin"), pin.count == 64,
      let auth = Self.savedToken(pin)
    else { return }
    discovery.start()
    var candidates = discovery.addresses
    if !candidates.contains(ip) { candidates.append(ip) }
    nextCheck = Date().addingTimeInterval(3)
    resuming = true
    DispatchQueue.global(qos: .utility).async { [self, candidates] in
      for address in candidates {
        let link = Wireless(Wire(address, pin, auth))
        guard let name = try? link.connect(resume: true) else { continue }
        DispatchQueue.main.async {
          self.resuming = false
          guard defaults.bool(forKey: "ferryAuto"), defaults.string(forKey: "ferryPin") == pin,
            !self.busy, !self.online, !self.showWiFi, !self.connecting, !self.probing
          else { return }
          self.connecting = true
          self.queue.async {
            do {
              try self.attach(link, name: name, cable: false, interactive: false)
            } catch {
              DispatchQueue.main.async {
                self.connecting = false
                if !link.trusted || Self.savedToken(link.wire.pin) != link.wire.token {
                  defaults.set(false, forKey: "ferryAuto")
                }
              }
            }
          }
        }
        return
      }
      DispatchQueue.main.async { self.resuming = false }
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
  private var nextUSB = Date.distantPast
  private var usbFailures = 0
  private var timer: Timer?
  var online: Bool { session != nil }
  init(autoConnect: Bool = true) {

    browse(folder)
    guard autoConnect else { return }
    check()
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
      self?.startAutoUpdate()
    }
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      guard let self else { return }
      if self.wireless && !self.online && !self.busy { self.useUSB(manual: false); return }
      if self.wireless {
        self.pollWireless()
        return
      }
      self.tryCable()
      let wasResuming = self.resuming
      self.reconnectAutomatically()
      // Give a newly started reconnect one timer tick before probing USB.
      if !wasResuming && self.resuming { return }
      if self.busy, self.presentDevice?() == false {
        self.disconnectedDuringWork()
      } else if !self.resuming {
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
  func check(force: Bool = false, keepMessage: Bool = false) {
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
    if force {
      nextUSB = .distantPast
      usbFailures = 0
    } else if !online && Date() < nextUSB {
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
          self.usbFailures = 0
          self.nextUSB = .distantPast
          self.presentDevice = probe
          self.session = key
          self.connection = "USB"
          self.title = name
          self.volumes = stores
          self.volume = id
          self.android = items
          self.phoneHistory = History()
          self.path = []
          if !keepMessage { self.message = "" }
          self.nextCable = .distantPast
          self.flushPendingShareIfReady(connectedPin: nil)
          self.tryCable()
        }
      } catch {
        phone.close()
        let waiting = error.localizedDescription == "Waiting for Android"
        DispatchQueue.main.async {
          if previous != nil {
            self.cableSuppressed = false
            self.lostPhone()
          }
          if waiting {
            self.usbFailures = 0
            self.nextUSB = Date().addingTimeInterval(1.5)
          } else {
            self.usbFailures += 1
            self.nextUSB = Date().addingTimeInterval(min(12, Double(self.usbFailures * 2)))
          }
          self.session = nil
          self.activeRemote = false
          self.android = []
          self.volumes = []
          self.title = "Android"
          if !keepMessage { self.hint = error.localizedDescription }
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
