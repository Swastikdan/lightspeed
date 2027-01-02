import Network
import Security
import SwiftUI
import UniformTypeIdentifiers

// Pairing tokens are plaintext. Keep the directory private even while replacing the file.
final class PairingStore {
  private let directory: URL
  private var file: URL { directory.appendingPathComponent("devices.json") }
  private let lock = NSLock()

  init(directory: URL) { self.directory = directory }

  private func read() throws -> [String: String] {
    do {
      return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))
    } catch CocoaError.fileReadNoSuchFile {
      return [:]
    }
  }

  private func write(_ tokens: [String: String]) throws {
    try fm.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    let staged = directory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: staged) }
    try JSONEncoder().encode(tokens).write(to: staged, options: .withoutOverwriting)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
    guard rename(staged.path, file.path) == 0 else { throw Failure("Couldn’t save pairings.") }
  }

  func token(for pin: String) -> String? {
    lock.withLock { try? read()[pin] }
  }

  func set(_ token: String?, for pin: String) throws {
    try lock.withLock {
      var tokens = try read()
      tokens[pin] = token
      try write(tokens)
    }
  }

  func migrate(_ pins: [String], lookup: (String) -> String?) throws -> Bool {
    try lock.withLock {
      // An empty file also marks migration complete, including after Forget All.
      guard !fm.fileExists(atPath: file.path), !pins.isEmpty else { return false }
      var tokens = [String: String]()
      for pin in Set(pins) { tokens[pin] = lookup(pin) }
      try write(tokens)
      return tokens.count < Set(pins).count
    }
  }
}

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
struct CopyDetails: Identifiable {
  var id = UUID()
  let title: String
  let destination: String
  let upload: Bool
  let urls: [URL]
}

struct QueuedCopy: Identifiable {
  let details: CopyDetails
  var id: UUID { details.id }
  let session: UUID
  let volume: UInt32
  let done: (Error?) -> Void
  let work: (Phone) throws -> Void
}

final class Browser: ObservableObject {
  let display = TransferDisplay()
  let nearby = Nearby()
  @Published var showWiFi = false
  @Published var wirelessAddress: String?
  @Published var testResult: String?
  private var streamServer: StreamServer?
  private var activeStreamURL: URL?
  private lazy var previewWindow: FilePreview = {
    let panel = FilePreview(
      contentRect: .zero, styleMask: [.titled, .closable, .resizable],
      backing: .buffered, defer: true)
    panel.isReleasedWhenClosed = false
    panel.onClose = { [weak self] in
      guard let self, let url = self.activeStreamURL else { return }
      self.activeStreamURL = nil
      self.streamServer?.unregister(url)
    }
    return panel
  }()

  private func makeUSBStreamReader(itemID: UInt32, expectedSession: UUID) -> StreamReader {
    final class USBStreamReader: StreamReader {
      private let owner: Browser
      private let itemID: UInt32
      private let expectedSession: UUID
      private let lock = NSLock()
      private var closed = false
      init(owner: Browser, itemID: UInt32, expectedSession: UUID) {
        self.owner = owner
        self.itemID = itemID
        self.expectedSession = expectedSession
      }
      func read(path: String, offset: UInt64, count: Int) throws -> Data {
        if lock.withLock({ closed }) { throw Failure("Stream closed.") }
        var result: Result<Data, Error>!
        owner.queue.sync {
          if lock.withLock({ closed }) {
            result = .failure(Failure("Stream closed."))
            return
          }
          guard owner.phone.session == expectedSession, owner.phone.wifi == nil, !owner.busy else {
            result = .failure(Failure("Stream interrupted."))
            return
          }
          result = Result { try owner.phone.readRange(itemID, offset: offset, count: count) }
        }
        return try result.get()
      }
      func close() { lock.withLock { closed = true } }
    }
    return USBStreamReader(owner: self, itemID: itemID, expectedSession: expectedSession)
  }

  func preview(_ item: Entry) {
    guard !item.directory else { return }
    let type = UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data
    let media = type.conforms(to: .movie) || type.conforms(to: .audio)
    if let url = item.url {
      previewWindow.show(url, name: item.name, media: media)
      return
    }
    guard online, !busy else { return }
    let downloadFallback = { [weak self] in
      guard let self else { return }
      let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      do {
        try validate(item.name)
        try fm.createDirectory(
          at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        self.promise([item])(dir) { [weak self] error in
          guard let self, error == nil else { try? fm.removeItem(at: dir); return }
          self.previewWindow.show(
            dir.appendingPathComponent(item.name), name: item.name, media: media, temporary: dir)
        }
      } catch { self.error = error.localizedDescription }
    }
    if !media {
      downloadFallback()
      return
    }
    if !wireless {
      guard let key = session else { return }
      queue.async { [weak self] in
        guard let self, self.phone.session == key, self.phone.wifi == nil else { return }
        let canStream = self.phone.supportsPartialRead
        DispatchQueue.main.async { [weak self] in
          guard let self, self.session == key, !self.busy, !self.wireless else { return }
          guard canStream else {
            downloadFallback()
            return
          }
          do {
            let server = StreamServer(chunkSize: 512 * 1024) { [weak self] in
              guard let self else {
                final class Closed: StreamReader {
                  func read(path: String, offset: UInt64, count: Int) throws -> Data {
                    throw Failure("Stream closed.")
                  }
                  func close() {}
                }
                return Closed()
              }
              return self.makeUSBStreamReader(itemID: item.id, expectedSession: key)
            }
            self.streamServer?.stop()
            self.streamServer = server
            let url = try server.register(
              remotePath: String(item.id), name: item.name, size: item.size)
            self.message = "Streaming \(item.name)…"
            self.previewWindow.show(url, name: item.name, media: true)
            self.activeStreamURL = url
          } catch {
            self.error = error.localizedDescription
          }
        }
      }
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
      activeStreamURL = url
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
  @Published private(set) var reconnectPaused = UserDefaults.standard.bool(forKey: "cablePaused")
  @Published private(set) var currentPin: String?

  static func dedupeDevices(_ list: [TargetDevice]) -> [TargetDevice] {
    var seen = Set<String>()
    return list.filter { seen.insert($0.pin ?? $0.id).inserted }
  }
  static func migrateDevices(_ list: [TargetDevice], lastPin: String?, enabled: Bool)
    -> [TargetDevice]
  {
    dedupeDevices(list).map { device in
      var device = device
      if device.autoReconnect == nil {
        device.autoReconnect = enabled && device.pin != nil && device.pin == lastPin
      }
      return device
    }
  }
  private static func loadSavedDevices() -> [TargetDevice] {
    guard let data = UserDefaults.standard.data(forKey: "lightspeedDevices"),
      let list = try? JSONDecoder().decode([TargetDevice].self, from: data)
    else { return [] }
    let cleaned = migrateDevices(
      list.filter { $0.pin != nil },
      lastPin: UserDefaults.standard.string(forKey: "lightspeedPin"),
      enabled: UserDefaults.standard.bool(forKey: "lightspeedAuto"))
    if cleaned != list, let encoded = try? JSONEncoder().encode(cleaned) {
      UserDefaults.standard.set(encoded, forKey: "lightspeedDevices")
    }
    return cleaned
  }
  private func saveDevices() {
    if let data = try? JSONEncoder().encode(savedDevices) {
      UserDefaults.standard.set(data, forKey: "lightspeedDevices")
    }
  }
  private func rememberDevice(name: String, ip: String, pin: String, mode: String) {
    let old = savedDevices.first { $0.pin == pin }
    let device = TargetDevice(
      id: pin, name: name, address: ip, pin: pin, mode: mode,
      nickname: old?.nickname, autoReconnect: old?.autoReconnect ?? true)
    savedDevices = Array(Self.dedupeDevices([device] + savedDevices).prefix(8))
    saveDevices()
  }
  func renameDevice(_ device: TargetDevice, to value: String) {
    guard let index = savedDevices.firstIndex(where: { $0.id == device.id }) else { return }
    savedDevices[index].setNickname(value)
    if currentPin == device.pin { title = savedDevices[index].displayName }
    saveDevices()
  }
  func setAutoReconnect(_ device: TargetDevice, enabled: Bool) {
    guard let index = savedDevices.firstIndex(where: { $0.id == device.id }) else { return }
    savedDevices[index].autoReconnect = enabled
    saveDevices()
    if enabled { resumeReconnection() } else { resetRetries() }
  }
  func resumeReconnection() {
    reconnectPaused = false
    UserDefaults.standard.set(false, forKey: "cablePaused")
    cableSuppressed = false
    cableFailures = 0
    nextCable = .distantPast
    resetRetries()
  }
  func forgetDevice(_ device: TargetDevice) {
    let defaults = UserDefaults.standard
    if let pin = device.pin {
      do { try Self.pairings.set(nil, for: pin) } catch {
        message = error.localizedDescription
        return
      }
    }
    if let pin = device.pin, pin == defaults.string(forKey: "lightspeedPin") {
      defaults.set(false, forKey: "lightspeedAuto")
      defaults.removeObject(forKey: "lightspeedIP")
      defaults.removeObject(forKey: "lightspeedPin")
      discovery.stop()
    }
    savedDevices.removeAll { $0.id == device.id }
    availableTargets.removeAll { $0.id == device.id }
    saveDevices()
    resetRetries()
    if availableTargets.isEmpty {
      pendingShareURLs.removeAll()
      showDevicePicker = false
    }
  }
  // Discovery is a hint, never authorization to send. Only the active storage
  // session can receive a drop without an explicit selection.
  static func directDrop(connected: Bool, address: String?, peers: [NearbyDevice]) -> Bool {
    connected && !peers.contains { $0.Online && $0.Known && $0.IP != address }
  }

  var canDropDirectly: Bool {
    canAcceptCopy && !showDevicePicker && pendingSharePin == nil
      && Self.directDrop(connected: online, address: wirelessAddress, peers: nearby.peers)
  }

  func shareFiles(_ urls: [URL], dropped: Bool = false) {
    let valid = urls.filter {
      $0.isFileURL && ($0.host ?? "").isEmpty && (try? local($0)) != nil
    }
    guard !valid.isEmpty else { return }
    if let onOpenWindow {
      onOpenWindow()
    } else {
      NSApp.activate(ignoringOtherApps: true)
    }
    guard pendingSharePin == nil else {
      message = "A send is waiting for a connection. Try again when it finishes."
      return
    }
    if showDevicePicker {
      pendingShareURLs.append(contentsOf: valid)
      return
    }
    if dropped && canDropDirectly {
      sendToDownloads(valid)
      return
    }
    var targets = [TargetDevice]()
    if online {
      let active = savedDevices.first { $0.pin == currentPin }
      targets.append(
        TargetDevice(
          id: currentPin ?? "usb", name: active?.name ?? title,
          address: wirelessAddress, pin: currentPin, mode: connection, nickname: active?.nickname))
    }
    targets = Self.dedupeDevices(targets + savedDevices)
    pendingShareURLs = valid
    availableTargets = targets
    showDevicePicker = true
  }
  private func flushPendingShareIfReady(connectedPin: String?, clearMismatch: Bool = false) {
    guard !pendingShareURLs.isEmpty, !showDevicePicker else { return }
    guard pendingSharePin != nil && pendingSharePin == connectedPin else {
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
    let isConnected = online && device.id == (currentPin ?? "usb")
    guard isConnected ? canAcceptCopy : !busy && !connecting else { return }
    let urls = override ?? pendingShareURLs
    pendingShareURLs.removeAll()
    showDevicePicker = false
    guard !urls.isEmpty else { return }
    if isConnected {
      sendToDownloads(urls)
      return
    }
    guard let ip = device.address, let pin = device.pin else { return }
    guard CableOffer.validIP(ip) else {
      message = "Reconnect the phone before sending."
      return
    }
    pendingShareURLs = urls
    pendingSharePin = pin
    useWiFi(ip, code: pin)
  }
  private func sendToDownloads(_ urls: [URL]) {
    guard canAcceptCopy, let key = session, !urls.isEmpty else {
      pendingShareURLs.removeAll()
      message = "Finish the current transfer, then retry sending."
      return
    }
    send(urls, key: key, destination: "Downloads") { device in
      if let folder = try device.list(.max).first(where: { $0.name == "Download" && $0.directory })
      {
        return folder.id
      }
      return try device.mkdir("Download", .max)
    }
  }
  private func send(
    _ urls: [URL], key: UUID, destination: String, parent: @escaping (Phone) throws -> UInt32
  ) {
    let details = CopyDetails(
      title: urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items",
      destination: destination, upload: true, urls: urls)
    transfer(key, volume, refreshPhone: true, details: details) { device in
      let folder = try parent(device)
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
      var listings = [String: [String: Entry]]()
      var reserved = Set<String>()
      var selected = [DownloadFile]()
      for rel in paths {
        try device.control?.checkpoint()
        let parts = rel.components(separatedBy: "/")
        try parts.forEach(validate)
        guard let fileName = parts.last else { continue }
        let parent = parts.dropLast().joined(separator: "/")
        if listings[parent] == nil {
          let id = parent.isEmpty ? UInt32.max : wifi.identifier(parent)
          var listing = [String: Entry]()
          for entry in try wifi.list(id) where !entry.directory { listing[entry.name] = entry }
          listings[parent] = listing
        }
        guard let entry = listings[parent]?[fileName] else {
          throw Failure("Shared file unavailable.")
        }
        let stem = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var target = downloads.appendingPathComponent(fileName)
        var i = 2
        while fm.fileExists(atPath: target.path)
          || !reserved.insert(target.path.lowercased()).inserted
        {
          let next = ext.isEmpty ? "\(stem)-\(i)" : "\(stem)-\(i).\(ext)"
          target = downloads.appendingPathComponent(next)
          i += 1
        }
        selected.append(DownloadFile(item: entry, target: target))
      }
      try downloadFiles(selected, on: device, batch: device.control)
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
  private static let pairings = PairingStore(
    directory: fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Lightspeed/Pairings", isDirectory: true))

  private static func legacyToken(_ pin: String) -> String? {
    // These entries used the legacy login keychain, which can ignore modern
    // per-query UI flags. Only read if interaction can be disabled and restored.
    var allowed = DarwinBoolean(false)
    guard SecKeychainGetUserInteractionAllowed(&allowed) == errSecSuccess,
      SecKeychainSetUserInteractionAllowed(false) == errSecSuccess
    else { return nil }
    defer { _ = SecKeychainSetUserInteractionAllowed(allowed.boolValue) }
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "Lightspeed device pairing",
      kSecAttrAccount as String: digest(Data(pin.utf8)),
      kSecReturnData as String: true,
    ]
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data, data.count == 64
    else { return nil }
    return String(data: data, encoding: .ascii)
  }

  private static func savedToken(_ pin: String) -> String? { pairings.token(for: pin) }

  private static func pairingToken(_ pin: String) throws -> String {
    if let saved = savedToken(pin) { return saved }
    var bytes = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
      throw Failure("Couldn’t create a pairing credential.")
    }
    return hexString(bytes)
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
    if link.trusted {
      try Self.pairings.set(wire.token, for: wire.pin)
    } else {
      try Self.pairings.set(nil, for: wire.pin)
    }
  }
  private var cableSuppressed = false
  @Published var cableStatus = ""
  func retryCable() {
    cableSuppressed = false
    cableFailures = 0
    nextCable = .distantPast
    tryCable(interactive: true)
  }
  private var nextCable = Date.distantPast
  private var cableFailures = 0
  @Published var confirmation = ""
  var wireless: Bool { wirelessAddress != nil }
  // Closing the setup sheet must never wait for the phone to answer.
  private final class ConnectAttempt: @unchecked Sendable {
    private let lock = NSLock()
    private var wire: Wire?
    private var stopped = false
    var cancelled: Bool { lock.withLock { stopped } }
    func use(_ next: Wire) throws {
      try lock.withLock {
        guard !stopped else { throw Failure("Connection cancelled.") }
        wire = next
      }
    }
    func cancel() {
      let current = lock.withLock { () -> Wire? in
        stopped = true
        return wire
      }
      current?.close()
    }
  }
  private var attempt: ConnectAttempt?
  // Typing in the sheet holds back automatic reconnection, which would close it.
  var setupEdited = false
  private var setupInUse: Bool { showWiFi && setupEdited }
  var awaitingSavedPhone: Bool { !online && !reconnectPaused && hasAutoDevices }
  func closeSetup() {
    // A finished attempt owns the live connection, so only a pending one is cancelled.
    if connecting { attempt?.cancel() }
    attempt = nil
    confirmation = ""
    setupMessage = ""
    showWiFi = false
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
    if known != nil { discovery.start() }
    let attempt = ConnectAttempt()
    self.attempt = attempt
    queue.async { [self] in
      do {
        let pin = try known ?? Wire.fingerprint(ip)
        let auth = try Self.pairingToken(pin)
        DispatchQueue.main.async {
          guard !attempt.cancelled else { return }
          self.confirmation = Wire.code(pin, auth)
          self.setupMessage = "Approve only if these four digits match on your phone."
        }
        var link = Wireless(Wire(ip, pin, auth))
        try attempt.use(link.wire)
        if known != nil {
          // Resolve the pinned phone before pairing. A failed approval must never
          // trigger another prompt on an alternate address.
          do {
            _ = try link.wire.start()
          } catch {
            try attempt.use(link.wire)
            DispatchQueue.main.async {
              if !attempt.cancelled { self.setupMessage = "Looking for your saved phone…" }
            }
            // Wake as soon as Bonjour supplies an alternative to a stale saved IP.
            let ready = DispatchSemaphore(value: 0)
            let deadline = DispatchTime.now() + 1.5
            DispatchQueue.main.sync { self.manualDiscovery = ready }
            defer { DispatchQueue.main.sync { self.manualDiscovery = nil } }
            var tried: Set<String> = [ip]
            var match: Wireless?
            repeat {
              let found = DispatchQueue.main.sync { self.discovery.addresses }
              for candidate in PhoneDiscovery.candidates(found, saved: nil)
              where tried.insert(candidate).inserted {
                let phone = Wireless(Wire(candidate, pin, auth))
                try attempt.use(phone.wire)
                if (try? phone.wire.start()) != nil {
                  match = phone
                  break
                }
              }
            } while match == nil && ready.wait(timeout: deadline) == .success
            guard let match else {
              throw Failure(
                "Couldn’t find the saved phone. Check Start sharing and enter the current address shown on Android."
              )
            }
            link = match
          }
        }
        let name = try link.connect()
        try attempt.use(link.wire)
        try attach(link, name: name, cable: false, interactive: true)
      } catch {
        DispatchQueue.main.async {
          self.connecting = false
          self.pendingShareURLs.removeAll()
          self.pendingSharePin = nil
          guard !attempt.cancelled else { return }
          self.confirmation = ""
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
    try? link.hello(timeout: 4)
    let label = link.usb.connected ? "USB + Wi-Fi" : "Wi-Fi"
    let key = phone.session
    let stores = phone.volumes
    DispatchQueue.main.async {
      self.streamServer?.stop()
      self.streamServer = nil
      self.activeStreamURL = nil
      self.discovery.stop()
      self.pollMisses = 0
      self.nextCheck = .distantPast
      self.browsingLink = link
      self.wirelessAddress = link.wire.ip
      self.session = key
      self.connection = label
      self.currentPin = link.wire.pin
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
      self.resumeReconnection()
      self.cableStatus = ""
      UserDefaults.standard.set(link.wire.ip, forKey: "lightspeedIP")
      UserDefaults.standard.set(link.wire.pin, forKey: "lightspeedPin")
      UserDefaults.standard.set(link.trusted, forKey: "lightspeedAuto")
      if link.trusted {
        self.rememberDevice(name: name, ip: link.wire.ip, pin: link.wire.pin, mode: label)
        self.title = self.savedDevices.first?.displayName ?? name
      }
      self.flushPendingShareIfReady(connectedPin: link.wire.pin, clearMismatch: true)
      if link.trusted, !self.busy, !self.testOnConnect,
        let job = self.waiting.first(where: {
          $0.automatic && $0.pin == self.currentPin
        })
      {
        self.retry(job)
      }
      if self.testOnConnect {
        self.testOnConnect = false
        self.runLinkTest(log: true)
      }
    }
  }
  private func tryCable(interactive: Bool = false) {
    guard !polling, !connecting, !busy, !probing, online, !wireless, !cableSuppressed,
      interactive || (!reconnectPaused && !showWiFi && !showDevicePicker && hasAutoDevices),
      Date() >= nextCable
    else { return }
    nextCable = Date().addingTimeInterval(15)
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
        case .failure(let error):
          if interactive { self.cableStatus = error.localizedDescription }
          return
        case .success(nil): self.cableStatus = ""; return
        case .success(let offer?): current = offer
        }
        let auth: String
        if interactive {
          guard let token = try? Self.pairingToken(current.fingerprint) else {
            self.cableStatus = "Couldn’t create pairing credential."
            return
          }
          auth = token
          self.showWiFi = true
          self.cableStatus =
            "Approve on Android only if this code matches: " + Wire.code(current.fingerprint, auth)
        } else {
          guard !self.showWiFi, !self.showDevicePicker, self.canResume(current.fingerprint),
            let token = Self.savedToken(current.fingerprint)
          else { return }
          auth = token
        }
        let savedAddress = self.savedDevices.first {
          $0.pin == current.fingerprint && $0.autoReconnect == true
        }?.address
        self.connecting = true
        self.queue.async {
          do {
            let link: Wireless
            let name: String
            if interactive {
              (link, name) = try self.phone.pairCable(current, token: auth)
            } else {
              // Automatic cable upgrades must never invoke Android's pairing dialog.
              // The USB marker can predate a Wi-Fi change. Prefer the last working
              // address for this pin and fall back before sending any credentials.
              if let savedAddress, savedAddress != current.address,
                CableOffer.validIP(savedAddress),
                let saved = try? current.openSavedLink(savedAddress, token: auth)
              {
                link = saved
              } else {
                link = Wireless(Wire(current.address, current.fingerprint, auth))
              }
              name = try link.connect(resume: true)
              if link.marker != current.marker {
                // Old sharing markers can survive a phone network change. Only
                // attach USB if it also carries this authenticated session.
                guard let active = try self.phone.offer(matching: link.marker),
                  active.fingerprint == current.fingerprint
                else { throw Failure("Phone sharing session changed.") }
              }
            }
            try self.attach(link, name: name, cable: true, interactive: interactive)
          } catch {
            DispatchQueue.main.async {
              self.connecting = false
              if interactive { self.cableStatus = error.localizedDescription }
              let delay = interactive ? 60 : min(60, Self.retryDelay(self.cableFailures))
              self.nextCable = Date().addingTimeInterval(delay)
              if !interactive { self.cableFailures += 1 }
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
            to: fm.temporaryDirectory.appendingPathComponent("Lightspeed-connection-result.txt"),
            atomically: true, encoding: .utf8)
        }
      }
    ) { device in
      guard let link = device.wifi else { throw CopyInterruption.disconnected }
      let report = try link.testLinks(device.control)
      if log {
        try? report.write(
          to: fm.temporaryDirectory.appendingPathComponent("Lightspeed-connection-result.txt"),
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
      reconnectPaused = true
      UserDefaults.standard.set(true, forKey: "cablePaused")
      UserDefaults.standard.set(false, forKey: "lightspeedAuto")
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
          try link.hello(timeout: 4)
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
          if !incoming.isEmpty {
            self.pullSharedFromPhone(incoming)
          } else if link?.trusted == true,
            let job = self.waiting.first(where: { $0.automatic && $0.pin == self.currentPin })
          {
            self.retry(job)
          }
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
  private var manualDiscovery: DispatchSemaphore?
  private let networkMonitor = NWPathMonitor()
  private var networkAvailable = false
  private var resuming = false
  private var retryCount = 0
  private var lastAttempt = Date.distantPast
  private var hasAutoDevices: Bool { savedDevices.contains { $0.autoReconnect == true } }
  private func canResume(_ pin: String) -> Bool {
    !reconnectPaused && savedDevices.contains { $0.pin == pin && $0.autoReconnect == true }
  }
  static func retryDelay(_ count: Int) -> TimeInterval {
    let delays: [TimeInterval] = [2, 5, 15, 30, 60, 120]
    return delays[min(count, delays.count - 1)]
  }
  private func resetRetries() {
    retryCount = 0
    if !online { nextCheck = max(Date(), lastAttempt.addingTimeInterval(1)) }
    if !hasAutoDevices || reconnectPaused { discovery.stop() }
  }
  private func watchNetwork() {
    discovery.onResolved = { [weak self] in
      self?.manualDiscovery?.signal()
      guard let self, !self.online, self.hasAutoDevices, !self.reconnectPaused else { return }
      self.resetRetries()
      self.reconnectAutomatically()
    }
    networkMonitor.pathUpdateHandler = { [weak self] path in
      guard let self else { return }
      self.networkAvailable =
        path.status == .satisfied
        || path.availableInterfaces.contains {
          $0.type == .wifi || $0.type == .wiredEthernet
        }
      if !self.online { self.discovery.stop() }
      self.resetRetries()
      if self.wireless { self.nextCheck = .distantPast }
      self.nextCable = .distantPast
    }
    networkMonitor.start(queue: .main)
  }

  func reconnectAutomatically() {
    guard !online, !busy, !connecting, !resuming, !polling, !probing, !setupInUse,
      !showDevicePicker, networkAvailable, !reconnectPaused, hasAutoDevices, Date() >= nextCheck
    else { return }
    let devices = savedDevices.filter { $0.autoReconnect == true && $0.pin != nil }
    let pins = Set(devices.compactMap(\.pin))
    discovery.start()
    let candidates = PhoneDiscovery.candidates(
      discovery.addresses + devices.compactMap(\.address), saved: nil)
    guard !candidates.isEmpty else { return }
    lastAttempt = Date()
    nextCheck = lastAttempt.addingTimeInterval(Self.retryDelay(retryCount))
    retryCount += 1
    resuming = true
    DispatchQueue.global(qos: .utility).async { [self] in
      // Probe only Bonjour announcements and addresses saved for enabled phones.
      // The authenticated connection pins the certificate again before sending the token.
      for address in candidates {
        guard
          let (link, name) = Wireless.resumeTrusted(
            at: address, pins: pins,
            credential: { pin in
              guard
                DispatchQueue.main.sync(execute: {
                  self.canResume(pin) && self.networkAvailable && !self.online && !self.busy
                    && !self.connecting && !self.setupInUse && !self.showDevicePicker
                })
              else { return nil }
              return Self.savedToken(pin)
            })
        else { continue }
        let pin = link.wire.pin
        DispatchQueue.main.async {
          self.resuming = false
          guard self.canResume(pin), self.networkAvailable, !self.busy, !self.online,
            !self.setupInUse,
            !self.showDevicePicker, !self.connecting, !self.probing,
            Self.savedToken(pin) == link.wire.token
          else { return }
          self.connecting = true
          self.queue.async {
            do {
              try self.attach(link, name: name, cable: false, interactive: false)
            } catch {
              DispatchQueue.main.async { self.connecting = false }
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
  private var browsingLink: Wireless?
  @Published private(set) var readingFolder = false
  var canBrowsePhone: Bool {
    online && !connecting && !readingFolder && (!busy || (copying && browsingLink != nil))
  }
  func refresh() {
    browse(folder)
    if copying {
      if canBrowsePhone { open(path) }
    } else {
      check(force: true)
    }
  }
  func canMove(_ remote: Bool, forward: Bool) -> Bool {
    if remote {
      return canBrowsePhone && !(forward ? phoneHistory.future : phoneHistory.past).isEmpty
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
  @Published var android = [Entry]() {
    didSet {
      partialFiles = android.filter {
        !$0.directory && $0.name.hasPrefix("Lightspeed-") && $0.name.hasSuffix(".part")
          && UUID(uuidString: String($0.name.dropFirst("Lightspeed-".count).dropLast(5))) != nil
      }
    }
  }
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
    activeStreamURL = nil
    browsingLink = nil
    currentPin = nil
    cableStatus = ""
    session = nil
    cancelQueue()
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
  private let phone: Phone
  private let queue = DispatchQueue(label: "usb.mtp", qos: .userInitiated)
  private var probing = false
  private var nextUSB = Date.distantPast
  private var usbFailures = 0
  private var timer: Timer?
  var online: Bool { session != nil }
  init(autoConnect: Bool = true, phone: Phone = Phone()) {
    self.phone = phone
    if let link = phone.wifi {
      session = phone.session
      browsingLink = link
      wirelessAddress = link.wire.ip
      currentPin = link.wire.pin
      volume = phone.volume
      volumes = phone.volumes
    }
    browse(folder)
    guard autoConnect else { return }
    do {
      if try Self.pairings.migrate(savedDevices.compactMap(\.pin), lookup: Self.legacyToken) {
        message = "Pair again with any saved phone that doesn’t reconnect automatically."
      }
    } catch {
      message = "Couldn’t import saved pairings. " + error.localizedDescription
    }
    watchNetwork()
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
      } else {
        self.check()
      }
    }
  }
  deinit { networkMonitor.cancel(); timer?.invalidate() }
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
    sortedEntries(items)
  }
  func check(force: Bool = false, keepMessage: Bool = false) {
    guard !probing, !busy, !connecting, !polling else { return }
    if let address = wirelessAddress {
      if force {
        if online {
          open(path)
        } else {
          showWiFi = true
          useWiFi(address, code: UserDefaults.standard.string(forKey: "lightspeedPin") ?? "")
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
          self.cableFailures = 0
          self.usbFailures = 0
          self.nextUSB = .distantPast
          self.presentDevice = probe
          self.session = key
          self.connection = "USB"
          self.currentPin = nil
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
            self.cableFailures = 0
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
  private var partialFiles = [Entry]()
  var staleTempFiles: [Entry] { online && !busy ? partialFiles : [] }
  func cleanTempFiles() {
    let items = staleTempFiles
    guard !items.isEmpty, !busy else { return }
    changePhone(session: session) { phone, parent in try phone.remove(items, parent: parent) }
  }
  func open(_ route: [Entry], volume requested: UInt32? = nil, move: Navigation = .visit) {
    guard canBrowsePhone, let key = session else { return }
    let reader = copying ? browsingLink : nil
    readingFolder = true
    if reader == nil {
      busy = true
      message = "Reading folder…"
    }
    let id = requested ?? volume
    let worker = reader == nil ? queue : DispatchQueue.global(qos: .userInitiated)
    worker.async { [self] in
      let result = Result { () throws -> [Entry] in
        let parent = route.last?.id ?? UInt32.max
        if let reader { return try sorted(reader.browse(parent)) }
        guard phone.session == key else { throw Failure("Device changed.") }
        phone.volume = id
        return try sorted(phone.list(parent))
      }
      DispatchQueue.main.async {
        self.readingFolder = false
        if reader == nil { self.busy = false; self.message = "" }
        guard self.session == key else { return }
        switch result {
        case .success(let files):
          self.activeRemote = true
          self.phoneHistory.commit(
            from: PhoneLocation(volume: self.volume, path: self.path),
            to: PhoneLocation(volume: id, path: route), move: move)
          self.android = files
          self.path = route
          self.volume = id
        case .failure(let error):
          if reader == nil && self.presentDevice?() == false {
            self.lostPhone()
            self.error = "Phone disconnected. Reconnect and unlock your phone."
          } else {
            self.error = error.localizedDescription
          }
        }
      }
    }
  }
  func push(_ urls: [URL]) {
    guard canAcceptCopy, let key = session, !urls.isEmpty else { return }
    let parent = path.last?.id ?? UInt32.max
    let storage = volumes.first { $0.id == volume }?.name ?? "Phone"
    send(urls, key: key, destination: ([storage] + path.map(\.name)).joined(separator: " / ")) {
      _ in parent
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
      guard !items.isEmpty, canAcceptCopy else { done(Failure("Phone is unavailable.")); return }
      let urls = items.map { exactURL ? destination : destination.appendingPathComponent($0.name) }
      let details = CopyDetails(
        title: items.count == 1 ? items[0].name : "\(items.count) items",
        destination: (exactURL ? destination.deletingLastPathComponent() : destination).path,
        upload: false, urls: urls)
      transfer(key, id, details: details, done) { device in
        guard let gate = device.control else { throw CopyInterruption.stopped }
        try downloadSelection(items, to: destination, exactURL: exactURL, on: device, batch: gate)
      }
    }
  }
  @Published var waiting = Recovery.load()
  @Published var completedTransfers = [CopyDetails]()
  @Published private(set) var queued = [QueuedCopy]()
  @Published private(set) var activeCopy: CopyDetails?
  var canAcceptCopy: Bool { online && !connecting && (!busy || copying) }

  func removeQueued(_ id: UUID) {
    guard let index = queued.firstIndex(where: { $0.id == id }) else { return }
    queued.remove(at: index).done(CopyInterruption.stopped)
  }

  private func cancelQueue() {
    let abandoned = queued
    queued.removeAll()
    if !abandoned.isEmpty {
      message = "Disconnected. Re-add queued copies after reconnecting."
    }
    for item in abandoned { item.done(CopyInterruption.disconnected) }
  }

  private func startNext() {
    guard !busy, !queued.isEmpty else { return }
    guard queued[0].session == session else { cancelQueue(); return }
    let next = queued.removeFirst()
    transfer(
      next.session, next.volume, refreshPhone: next.details.upload,
      details: next.details, next.done, work: next.work)
  }
  private func reportJournalError(_ problem: Error) {
    DispatchQueue.main.async {
      self.error = "Couldn’t update saved progress: " + problem.localizedDescription
    }
  }
  var interrupted: [Recovery] {
    waiting.filter { job in activeCopy?.id != job.id && !queued.contains { $0.id == job.id } }
  }
  func retry(_ job: Recovery) {
    guard canAcceptCopy, let key = session, currentPin == job.pin,
      interrupted.contains(where: { $0.id == job.id })
    else { return }
    let details = CopyDetails(
      id: job.id, title: job.title, destination: job.upload ? "Phone" : "Mac",
      upload: job.upload, urls: job.files.map(\.url))
    transfer(key, volume, refreshPhone: job.upload, details: details) { device in
      guard let link = device.wifi, let gate = device.control else {
        throw CopyInterruption.disconnected
      }
      try job.resume(link, gate)
    }
  }
  func discard(_ job: Recovery) {
    guard (!busy || !job.upload), interrupted.contains(where: { $0.id == job.id }) else { return }
    if job.upload {
      guard let key = session, currentPin == job.pin else { return }
      transfer(key, volume, refreshPhone: true) { device in
        guard let link = device.wifi, link.wire.pin == job.pin, let gate = device.control else {
          throw CopyInterruption.disconnected
        }
        try job.removePartials(link, gate)
        try fm.removeItem(at: job.path)
      }
    } else {
      do {
        for file in job.files where fm.fileExists(atPath: file.temp.path) {
          guard unlink(file.temp.path) == 0 else {
            throw Failure("Couldn’t discard partial file.")
          }
        }
        try fm.removeItem(at: job.path)
        waiting = Recovery.load()
      } catch { self.error = error.localizedDescription }
    }
  }
  private func transfer(
    _ key: UUID, _ id: UInt32, refreshPhone: Bool = false,
    details: CopyDetails? = nil, _ done: @escaping (Error?) -> Void = { _ in },
    work: @escaping (Phone) throws -> Void
  ) {
    if copying {
      guard let details, session == key else { done(Failure("Phone is busy.")); return }
      queued.append(QueuedCopy(details: details, session: key, volume: id, done: done, work: work))
      return
    }
    activeCopy = details
    let batch = CopyControl()
    display.progress = CopyProgress()
    batch.preparing = { [weak self, weak batch] phase in
      DispatchQueue.main.async {
        if let self, let batch, self.control === batch {
          self.message = phase
          self.display.progress = CopyProgress()
        }
      }
    }
    batch.update = { [weak self, weak batch] progress in
      DispatchQueue.main.async {
        if let self, let batch, self.control === batch { self.display.progress = progress }
      }
    }
    control = batch
    copying = true
    paused = false
    stopping = false
    let gate = batch
    busy = true
    message = "Preparing transfer…"
    let current = path.last?.id ?? UInt32.max
    let store = volume
    queue.async { [self] in
      phone.control = gate
      gate.recovery = nil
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
      let summary = gate.summary
      var finished: Recovery?
      var saved = false
      if var job = gate.recovery {
        switch result {
        case .success:
          do { try fm.removeItem(at: job.path) } catch { self.reportJournalError(error) }
          finished = job
        case .failure(let problem):
          job.automatic =
            gate.interruption != .stopped
            && ((problem as? WireError)?.stopped == false
              || problem as? CopyInterruption == .disconnected)
          job.reason = job.automatic ? "Waiting for phone" : problem.localizedDescription
          do { try job.save(); saved = job.automatic } catch { self.reportJournalError(error) }
        }
      }
      let successful = finished
      let waitingForPhone = saved
      DispatchQueue.main.async {
        self.waiting = Recovery.load()
        var failure: Error? = gate.interruption
        if failure == nil, case .failure(let e) = result { failure = e }
        if failure == nil {
          var record = details
          if let successful {
            record = CopyDetails(
              title: successful.title,
              destination: details?.destination ?? (successful.upload ? "Phone" : "Mac"),
              upload: successful.upload, urls: successful.files.map(\.url))
          }
          if let record, successful != nil || gate.copied > 0 || gate.folders > 0 {
            self.completedTransfers.insert(record, at: 0)
            self.completedTransfers = Array(self.completedTransfers.prefix(10))
          }
        }
        self.activeCopy = nil
        self.busy = false
        self.copying = false
        self.paused = false
        self.stopping = false
        self.control = nil
        if let problem = failure {
          if waitingForPhone {
            self.message = "Progress saved. Waiting for your phone…"
          } else if let reason = problem as? CopyInterruption, reason == .stopped {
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
            self.message += (last.fileCount > 0 ? "  ·  " : "  ·  Last file: ") + last.pathSummary
          }
        }
        if !refreshPhone { self.browse(self.folder) }
        done(failure)
        if !stillConnected || waitingForPhone {
          self.cancelQueue()
        }
        self.startNext()
        if !self.busy && self.timer != nil {
          self.check()
          if self.wireless {
            self.nextCheck = Date.distantPast
            self.pollWireless()
          }
        }
      }
      // Listing a large MTP directory can take seconds. Publish the transfer
      // result first, then refresh on the same serial device queue.
      if refreshPhone, phone.session == key, stillConnected,
        let files = try? sorted(phone.list(current))
      {
        DispatchQueue.main.async {
          guard self.session == key, self.volume == store,
            (self.path.last?.id ?? .max) == current
          else { return }
          self.android = files
        }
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
        .appendingPathComponent("Lightspeed/Edits/\(UUID())")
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
