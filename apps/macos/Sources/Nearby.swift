import SwiftUI

struct NearbyDevice: Codable {
  let ID, Name, IP: String
  let Online, Known: Bool
  var displayName: String {
    let clean = Name.trimmingCharacters(in: .whitespacesAndNewlines)
    return clean.isEmpty ? "Device " + String(ID.prefix(6)) : clean
  }
}

final class Nearby: ObservableObject {
  @Published var peers = [NearbyDevice]()
  @Published var automaticReceivers = Set<String>()
  @Published var syncs = [String: String]()
  @Published var jobs = [String: String]()
  @Published var status = ""
  @Published var fraction: Double?
  @Published var hidden = false
  @Published var local = ""
  private var service: NearbyService?

  func start() {
    guard service == nil else { return }
    let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Lightspeed/Nearby")
    do {
      let node = try NearbyService(
        dir: dir, downloads: fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0],
        name: Host.current().localizedName ?? "Mac",
        emit: { [weak self] event in DispatchQueue.main.async { self?.event(event) } },
        approve: Self.prompt)
      try node.start()
      service = node
    } catch { status = "Nearby unavailable · " + error.localizedDescription }
  }

  private static func prompt(_ text: String) -> Bool {
    DispatchQueue.main.sync {
      let prompt = NSAlert()
      prompt.messageText = "Lightspeed Nearby"
      prompt.informativeText = text
      prompt.addButton(withTitle: "Accept")
      prompt.addButton(withTitle: "Decline")
      prompt.buttons.first?.keyEquivalent = ""
      prompt.buttons.last?.keyEquivalent = "\r"
      NSApp.activate(ignoringOtherApps: true)
      let timeout = Timer(timeInterval: 80, repeats: false) { [weak prompt] _ in
        if let prompt, NSApp.modalWindow === prompt.window { NSApp.abortModal() }
      }
      RunLoop.main.add(timeout, forMode: .modalPanel)
      defer { timeout.invalidate() }
      return prompt.runModal() == .alertFirstButtonReturn
    }
  }

  func command(_ op: String, id: String = "", ip: String = "", paths: [URL] = []) {
    guard let service else { status = "Nearby is unavailable"; return }
    service.command(op, id: id, ip: ip, paths: paths)
  }

  private func event(_ event: NearbyEvent) {
    switch event {
    case .peers(let list, let invisible, let addresses, let automatic):
      automaticReceivers = automatic
      peers = list; hidden = invisible; local = addresses
    case .sync(let id, let text): syncs[id] = text
    case .job(let id, let text):
      if jobs[id] != text { jobs[id] = text; if let text { status = text; fraction = nil } }
    case .status(let text, let progress): status = text; fraction = progress
    }
  }
}

struct PanelScroll<Content: View>: View {
  let limit: CGFloat
  @ViewBuilder var content: () -> Content
  @State private var height: CGFloat = 180

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) { content() }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(6)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          height = $0
        }
    }
    .scrollBounceBehavior(.basedOnSize)
    .frame(height: min(height, limit))
  }
}

struct NearbyList: View {
  @ObservedObject var nearby: Nearby
  var send: ((String) -> Void)?
  @State private var address = ""
  private var ip: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }
  private func find() {
    if !ip.isEmpty { nearby.command("probe", ip: ip) }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if send == nil {
        Toggle(
          "Discoverable on Wi-Fi",
          isOn: Binding(get: { !nearby.hidden }, set: { nearby.command($0 ? "show" : "hide") })
        )
        .toggleStyle(.switch).controlSize(.small).tint(Color(red: 0.012, green: 0.537, blue: 1))
        if !nearby.local.isEmpty {
          Text("This Mac · " + nearby.local).font(.callout).foregroundStyle(.secondary)
            .textSelection(.enabled)
        }
        Divider()
      }
      if nearby.peers.isEmpty {
        Text("Looking for nearby devices…").foregroundStyle(.secondary)
      }
      ForEach(nearby.peers, id: \.ID) { device in
        VStack(alignment: .leading, spacing: 9) {
          HStack(alignment: .top, spacing: 10) {
            Image(systemName: "laptopcomputer.and.iphone").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
              Text(device.displayName).fontWeight(.semibold)
              Text(
                [
                  device.Known ? "Paired" : "Nearby", device.Online ? device.IP : "Offline",
                  String(device.ID.prefix(6)),
                ]
                .filter { !$0.isEmpty }.joined(separator: " · ")
              )
              .font(.callout).foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true).frame(
              maxWidth: .infinity, alignment: .leading)
            if let send {
              Button(device.Online ? "Send" : "Queue") { send(device.ID) }.fixedSize()
            }
          }
          if send == nil && device.Known {
            Toggle(
              "Automatically receive files",
              isOn: Binding(
                get: { nearby.automaticReceivers.contains(device.ID) },
                set: { nearby.command($0 ? "receive-auto" : "receive-ask", id: device.ID) })
            )
            .toggleStyle(.switch).controlSize(.small)
            .help("Save files from this device in Downloads without asking. Folder sync still requires approval.")
            HStack {
              Button("Sync folder") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.message =
                  "Send this folder and future changes to " + device.displayName
                  + " while Lightspeed is running. Deletions stay local."
                panel.prompt = "Start one-way sync"
                if panel.runModal() == .OK {
                  nearby.command("sync", id: device.ID, paths: panel.urls)
                }
              }
              Button("Forget") { nearby.command("forget", id: device.ID) }
            }
          }
        }.padding(10).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
      }
      HStack {
        Text("Device IP address").font(.callout).fixedSize()
        TextField("192.168.1.6", text: $address)
          .labelsHidden().accessibilityLabel("Device IP address")
          .textFieldStyle(.plain).foregroundStyle(.primary).tint(.primary)
          .focusEffectDisabled().padding(.horizontal, 12).frame(height: 32)
          .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
          .overlay(RoundedRectangle(cornerRadius: 8).stroke(.secondary.opacity(0.3)))
          .onSubmit(find)
        Button("Find", action: find).controlSize(.large).disabled(ip.isEmpty).fixedSize()
      }
      if !nearby.status.isEmpty {
        Text(nearby.status).font(.callout).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      if send == nil {
        ForEach(nearby.syncs.keys.sorted(), id: \.self) { id in
          Divider()
          let title = nearby.syncs[id] ?? ""
          Text(title.isEmpty ? "Folder sync" : title)
          Button("Stop sync") { nearby.command("unsync", id: id) }
        }
        ForEach(nearby.jobs.keys.sorted(), id: \.self) { id in
          Divider()
          let title = nearby.jobs[id] ?? ""
          Text(title.isEmpty ? "Queued transfer" : title)
          HStack {
            Button("Retry") { nearby.command("retry", id: id) }
            Button("Remove from queue") { nearby.command("discard", id: id) }
          }
        }
      }
    }.buttonStyle(.bordered)
  }
}
