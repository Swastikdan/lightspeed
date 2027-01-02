import Foundation
import Network

enum NearbyEvent {
  case peers([NearbyDevice], Bool, String, Set<String>)
  case status(String, Double?)
  case job(String, String?)
  case sync(String, String?)
}

final class NearbyService {
  static let port: NWEndpoint.Port = 48372
  let peerPort: NWEndpoint.Port
  let state = DispatchQueue(label: "Lightspeed.Nearby.state")
  let dir, downloads: URL
  let identity: NearbyIdentity
  let name: String
  let emit: (NearbyEvent) -> Void
  let approve: (String) -> Bool
  var devices = [String: NearbyDevice]()
  private(set) var automaticReceivers = Set<String>()
  var seen = [String: Date]()
  var hidden = false
  var listener: NWListener?
  var discovery: DispatchSourceRead?
  var timer: DispatchSourceTimer?
  var receiving = false
  private var active: (id: String, channel: NearbyChannel)?
  private var attempted = [String: Date]()
  private var scanning = Set<String>()
  private var lastScan = Date.distantPast
  private let preparation = DispatchQueue(label: "Lightspeed.Nearby.prepare", qos: .utility)
  private var jobs = [String: (stamp: [Int], job: NearbyJob)]()

  init(
    dir: URL, downloads: URL, name: String, peerPort: NWEndpoint.Port = NearbyService.port,
    emit: @escaping (NearbyEvent) -> Void, approve: @escaping (String) -> Bool
  ) throws {
    self.peerPort = peerPort
    self.dir = dir
    self.downloads = downloads
    self.name = Self.label(name)
    self.emit = emit
    self.approve = approve
    try fm.createDirectory(
      at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    identity = try NearbyIdentity(at: dir.appendingPathComponent("identity.json"))
    if fm.fileExists(atPath: path("devices.json").path) {
      devices = try load([String: NearbyDevice].self, "devices.json")
    }
    hidden = (try? load(Bool.self, "hidden.json")) ?? false
    for (id, peer) in devices where peer.Known && validNearbyID(id) {
      if (try? load(String.self, "receive-" + id + ".grant")) == id {
        automaticReceivers.insert(id)
      }
    }
  }
  static func label(_ text: String) -> String {
    String(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(64))
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
  func path(_ name: String) -> URL { dir.appendingPathComponent(name) }
  func store<T: Encodable>(_ value: T, _ name: String) throws {
    try JSONEncoder().encode(value).write(to: path(name), options: .atomic)
  }
  func load<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(contentsOf: path(name)))
  }
  func files(_ suffix: String) -> [String] {
    ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(suffix) }
  }
  func status(_ text: String) { emit(.status(text, nil)) }
  func remember(_ peer: NearbyDevice) {
    state.sync {
      devices[peer.ID] = NearbyDevice(
        ID: peer.ID, Name: peer.Name, IP: peer.IP, Online: true, Known: true)
      seen[peer.ID] = Date()
      do { try store(devices.filter { $0.value.Known }, "devices.json") } catch {
        status("Couldn’t save paired devices")
      }
      list()
    }
  }

  func start() throws {
    try state.sync {
      try listen()
      discover()
      let source = DispatchSource.makeTimerSource(queue: state)
      source.schedule(deadline: .now(), repeating: 3)
      source.setEventHandler { [weak self] in
        guard let self else { return }
        self.broadcast()
        self.list()
        self.work()
        if Date().timeIntervalSince(self.lastScan) >= 60 {
          self.lastScan = Date()
          self.scan()
        }
      }
      timer = source
      source.resume()
    }
  }

  func command(_ op: String, id: String, ip: String, paths: [URL]) {
    state.async { [self] in
      do {
        switch op {
        case "hide", "show":
          hidden = op == "hide"
          try store(hidden, "hidden.json")
          list()
          broadcast()
        case "probe":
          guard Self.localIP(ip) else { throw NearbyFailure("Enter a private IPv4 address") }
          announce(ip, query: true)
        default:
          guard validNearbyID(id) else { throw NearbyFailure("Invalid device or transfer") }
          switch op {
          case "send":
            guard let peer = devices[id] else { throw NearbyFailure("Select a nearby device") }
            prepare(paths, peer: peer)
          case "retry":
            var job = try load(NearbyJob.self, id + ".job")
            job.Hold = ""
            try store(job, id + ".job")
            attempted[id] = nil
            work()
          case "discard":
            let job = try load(NearbyJob.self, id + ".job")
            if let rule = job.Offer.Sync { try stopSync(rule) } else { try discard(id) }
          case "sync":
            guard let peer = devices[id], peer.Known, paths.count == 1 else {
              throw NearbyFailure("Choose a paired device and folder")
            }
            try startSync(paths[0], peer)
          case "unsync": try stopSync(id)
          case "receive-auto", "receive-ask":
            guard devices[id]?.Known == true else { throw NearbyFailure("Pair the device first") }
            let grant = "receive-" + id + ".grant"
            if op == "receive-auto" {
              try store(id, grant)
              automaticReceivers.insert(id)
            } else {
              if fm.fileExists(atPath: path(grant).path) { try fm.removeItem(at: path(grant)) }
              automaticReceivers.remove(id)
            }
            list()
          case "forget":
            automaticReceivers.remove(id)
            for file in files(".grant") where (try? load(String.self, file)) == id {
              try fm.removeItem(at: path(file))
            }
            devices[id] = nil
            seen[id] = nil
            try store(devices.filter { $0.value.Known }, "devices.json")
            list()
            scan()
          default: break
          }
        }
      } catch { status(error.localizedDescription) }
    }
  }

  private func discard(_ id: String) throws {
    guard validNearbyID(id) else { return }
    if active?.id == id { active?.channel.connection.cancel() }
    if fm.fileExists(atPath: path(id + ".job").path) { try fm.removeItem(at: path(id + ".job")) }
    attempted[id] = nil
    emit(.job(id, nil))
    status("Removed from queue")
  }

  private func prepare(_ urls: [URL], peer: NearbyDevice, rule: NearbyRule? = nil) {
    if rule == nil { status("Preparing files for " + peer.displayName) }
    // Someone is waiting for a selection they sent. Background sync can take its time.
    preparation.async(qos: rule == nil ? .userInitiated : .utility, flags: .enforceQoS) {
      [self] in
      let result = Result { try NearbyJob.prepare(urls, for: peer, rule: rule) }
      state.async { [self] in
        if let rule { scanning.remove(rule.ID) }
        do {
          guard let job = try result.get() else { return }
          let id = job.Offer.ID
          if rule != nil && devices[peer.ID]?.Known != true { return }
          try store(job, id + ".job")
          if rule != nil {
            do {
              guard try updateRule(job, confirmed: false) else {
                try fm.removeItem(at: path(id + ".job"))
                return
              }
            } catch {
              try? fm.removeItem(at: path(id + ".job"))
              throw error
            }
          }
          emit(.job(id, "Queued for " + peer.displayName))
          work()
        } catch { status("Couldn’t queue: " + error.localizedDescription) }
      }
    }
  }

  // The queue is checked every few seconds. A large selection is megabytes of JSON, so
  // decode a job again only after its file has been replaced.
  private func queued(_ file: String) -> NearbyJob? {
    var info = stat()
    guard lstat(path(file).path, &info) == 0 else { return nil }
    let stamp = [
      Int(truncatingIfNeeded: info.st_ino), Int(info.st_size), info.st_mtimespec.tv_sec,
      info.st_mtimespec.tv_nsec,
    ]
    if let saved = jobs[file], saved.stamp == stamp { return saved.job }
    guard let job = try? load(NearbyJob.self, file) else { return nil }
    jobs[file] = (stamp, job)
    return job
  }

  func work(returned: String? = nil) {
    guard active == nil else { return }
    let waiting = files(".job").sorted()
    if jobs.count > waiting.count { jobs = jobs.filter { waiting.contains($0.key) } }
    for file in waiting {
      guard let job = queued(file), validNearbyID(job.Offer.ID),
        job.Offer.ID + ".job" == file
      else {
        status("Can’t read saved transfer"); continue
      }
      let id = job.Offer.ID
      let peer = devices[job.Target.ID] ?? job.Target
      if !job.Hold.isEmpty {
        emit(.job(id, peer.displayName + " · " + job.Hold)); continue
      }
      guard Self.localIP(peer.IP), validNearbyID(peer.ID), peer.ID == job.Target.ID else {
        continue
      }
      let known = devices[peer.ID]?.Known == true
      var matches = false
      if let rule = job.Offer.Sync, validNearbyID(rule),
        let saved = try? load(NearbyRule.self, rule + ".sync")
      {
        matches = saved.ID == rule && saved.Pending == id && saved.PeerID == peer.ID
      }
      var elapsed = UInt64.max
      if returned != peer.ID, let when = attempted[id] {
        elapsed = UInt64(max(0, Date().timeIntervalSince(when) * 1000))
      }
      guard
        ls_queue_delay(job.Offer.Sync == nil ? 0 : 1, known ? 1 : 0, matches ? 1 : 0, elapsed) == 0
      else { continue }
      let conn = NWConnection(
        host: NWEndpoint.Host(peer.IP), port: peerPort, using: identity.parameters())
      guard let channel = try? NearbyChannel(conn, identity: identity, pin: peer.ID) else {
        status("Can’t initialize Nearby identity")
        return
      }
      active = (id, channel)
      emit(.job(id, "Sending to " + peer.displayName))
      DispatchQueue.global(qos: .userInitiated).async { [self] in
        let result = Result { try transmit(job, peer: peer, channel: channel) }
        conn.cancel()
        state.async { [self] in
          active = nil
          defer { work() }
          guard fm.fileExists(atPath: path(file).path) else { return }
          do {
            attempted[id] = Date()
            switch result {
            case .success:
              if job.Offer.Sync != nil { _ = try updateRule(job, confirmed: true) }
              try fm.removeItem(at: path(file))
              attempted[id] = nil
              emit(.job(id, nil))
              status("Sent to " + peer.displayName)
            case .failure(let error as NearbyFailure):
              var held = job
              held.Hold = error.localizedDescription
              try store(held, file)
              emit(.job(id, peer.displayName + " · " + held.Hold))
            case .failure:
              emit(.job(id, "Waiting for " + peer.displayName + " · will retry"))
            }
          } catch { status(error.localizedDescription) }
        }
      }
      return
    }
  }

  // Called on the state queue, serialized with forget, stop and discard.
  private func updateRule(_ job: NearbyJob, confirmed: Bool) throws -> Bool {
    guard let id = job.Offer.Sync, validNearbyID(id), validNearbyID(job.Target.ID) else {
      throw NearbyFailure("Invalid sync peer or rule")
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    let data = try encoder.encode(job.Offer)
    let result = data.withUnsafeBytes { raw in
      ls_sync_update(
        path(id + ".sync").path, Array(job.Target.ID.utf8),
        raw.bindMemory(to: UInt8.self).baseAddress, raw.count, confirmed ? 1 : 0)
    }
    guard result >= 0 else { throw NearbyFailure("Can’t persist sync rule") }
    return result == 1
  }

  private func startSync(_ url: URL, _ peer: NearbyDevice) throws {
    let folder = url.resolvingSymlinksInPath().standardizedFileURL
    let lower = folder.path.lowercased() + "/"
    let statePath = dir.resolvingSymlinksInPath().path.lowercased() + "/"
    guard try local(folder).directory, !lower.contains("/lightspeed-sync-"),
      !lower.contains("/.lightspeed-"), !lower.hasPrefix(statePath), !statePath.hasPrefix(lower),
      !(downloads.resolvingSymlinksInPath().path.lowercased() + "/").hasPrefix(lower)
    else {
      throw NearbyFailure(
        "Choose a folder that Lightspeed doesn’t use for settings or received files")
    }
    let id = nearbyHash(Data((peer.ID + "\n" + folder.path).utf8))
    guard !fm.fileExists(atPath: path(id + ".sync").path) else {
      throw NearbyFailure("Already syncing this folder")
    }
    try store(NearbyRule(ID: id, PeerID: peer.ID, Folder: folder.path), id + ".sync")
    scan()
  }
  private func stopSync(_ id: String) throws {
    guard validNearbyID(id) else { return }
    let rule = try load(NearbyRule.self, id + ".sync")
    try fm.removeItem(at: path(id + ".sync"))
    if !rule.Pending.isEmpty { try discard(rule.Pending) }
    emit(.sync(id, nil))
  }
  private func scan() {
    for file in files(".sync") {
      do {
        let rule = try load(NearbyRule.self, file)
        guard validNearbyID(rule.ID), file == rule.ID + ".sync" else { continue }
        guard let peer = devices[rule.PeerID], peer.Known else { try stopSync(rule.ID); continue }
        emit(.sync(rule.ID, rule.Folder + " → " + peer.displayName))
        if rule.Pending.isEmpty && scanning.insert(rule.ID).inserted {
          prepare([URL(fileURLWithPath: rule.Folder)], peer: peer, rule: rule)
        }
      } catch { status(error.localizedDescription) }
    }
  }
}
