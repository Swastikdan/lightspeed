import SwiftUI

struct NearbyDevice: Decodable {
  let ID, Name, IP: String
  let Online, Known: Bool
}

final class Nearby: ObservableObject {
  @Published var peers = [NearbyDevice]()
  @Published var syncs = [String: String]()
  @Published var jobs = [String: String]()
  @Published var status = ""
  @Published var fraction: Double?
  @Published var hidden = false
  @Published var local = ""
  private var process: Process?
  private let input = Pipe()
  private let commands = DispatchQueue(label: "Lightspeed.Nearby.commands")

  func start() {
    guard process == nil else { return }
    let task = Process()
    task.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/nearby")
    let state = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Lightspeed/Nearby")
    task.arguments = [
      state.path, fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0].path,
      Host.current().localizedName ?? "Mac",
    ]
    let output = Pipe()
    task.standardInput = input
    task.standardOutput = output
    do { try task.run() } catch {
      status = "Nearby unavailable · " + error.localizedDescription; return
    }
    process = task
    DispatchQueue.global(qos: .utility).async { [weak self] in
      var pending = Data()
      while true {
        let data = output.fileHandleForReading.availableData
        if data.isEmpty { break }
        pending.append(data)
        while let end = pending.firstIndex(of: 10) {
          let line = Data(pending[..<end])
          pending.removeSubrange(...end)
          DispatchQueue.main.async { [weak self] in self?.event(line) }
        }
      }
      DispatchQueue.main.async { [weak self] in
        self?.status = "Nearby stopped. Reopen Lightspeed to reconnect."
      }
    }
  }

  func command(_ op: String, id: String = "", ip: String = "", paths: [URL] = []) {
    guard process?.isRunning == true else { status = "Nearby is unavailable"; return }
    let message: [String: Any] = ["Op": op, "ID": id, "IP": ip, "Paths": paths.map(\.path)]
    guard var data = try? JSONSerialization.data(withJSONObject: message) else { return }
    data.append(10)
    commands.async { [input, data] in try? input.fileHandleForWriting.write(contentsOf: data) }
  }

  private struct Event: Decodable {
    let `Type`: String
    let ID, Text: String?
    let Peers: [NearbyDevice]?
    let Done, Total: Int64
    let Hidden: Bool
    let Local: String
  }

  private func event(_ data: Data) {
    guard let event = try? JSONDecoder().decode(Event.self, from: data) else { return }
    let text = event.Text ?? ""
    switch event.Type {
    case "peers": peers = event.Peers ?? []; hidden = event.Hidden; local = event.Local; return
    case "ask":
      let prompt = NSAlert()
      prompt.messageText = "Lightspeed Nearby"
      prompt.informativeText = text
      prompt.addButton(withTitle: "Accept")
      prompt.addButton(withTitle: "Decline")
      prompt.buttons.first?.keyEquivalent = ""
      prompt.buttons.last?.keyEquivalent = "\r"
      NSApp.activate(ignoringOtherApps: true)
      command(prompt.runModal() == .alertFirstButtonReturn ? "accept" : "deny", id: event.ID ?? "")
      return
    case "sync": if let id = event.ID { syncs[id] = text }; return
    case "unsync": if let id = event.ID { syncs.removeValue(forKey: id) }; return
    case "job": if let id = event.ID { jobs[id] = text }
    case "complete": if let id = event.ID { jobs.removeValue(forKey: id) }
    default: break
    }
    fraction = event.Type == "progress" ? Double(event.Done) / Double(max(1, event.Total)) : nil
    status = text
  }
}

struct NearbyList: View {
  @ObservedObject var nearby: Nearby
  var send: ((String) -> Void)?
  @State private var address = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if send == nil {
        Toggle(
          "Discoverable and accepting requests",
          isOn: Binding(get: { !nearby.hidden }, set: { nearby.command($0 ? "show" : "hide") }))
        if !nearby.local.isEmpty { Text(nearby.local).font(.caption).textSelection(.enabled) }
      }
      if nearby.peers.isEmpty {
        Text("Looking for devices on your network…").foregroundStyle(.secondary)
      }
      ForEach(nearby.peers, id: \.ID) { device in
        HStack {
          Image(systemName: "laptopcomputer.and.iphone")
          VStack(alignment: .leading) {
            Text("\(device.Name) · \(device.ID.prefix(6))").bold()
            Text(
              (device.Known ? "Paired · " : "Nearby · ") + (device.Online ? device.IP : "Offline")
            )
            .font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          if let send {
            Button(device.Online ? "Send" : "Queue") { send(device.ID) }
          } else if device.Known {
            Button("Sync folder…") {
              let panel = NSOpenPanel()
              panel.canChooseFiles = false
              panel.canChooseDirectories = true
              panel.message =
                "Send this folder and future changes to " + device.Name
                + " while Lightspeed is running. Deletions stay local."
              panel.prompt = "Start one-way sync"
              if panel.runModal() == .OK {
                nearby.command("sync", id: device.ID, paths: panel.urls)
              }
            }
            Button("Forget") { nearby.command("forget", id: device.ID) }
          }
        }
      }
      HStack {
        TextField("Device IP address", text: $address)
        Button("Find by IP") { nearby.command("probe", ip: address) }.disabled(address.isEmpty)
      }
      if send == nil {
        ForEach(nearby.syncs.keys.sorted(), id: \.self) { id in
          Divider()
          Text(nearby.syncs[id] ?? "")
          Button("Stop sync") { nearby.command("unsync", id: id) }
        }
        ForEach(nearby.jobs.keys.sorted(), id: \.self) { id in
          Divider()
          Text(nearby.jobs[id] ?? "")
          HStack {
            Button("Retry") { nearby.command("retry", id: id) }
            Button("Remove from queue") { nearby.command("discard", id: id) }
          }
        }
      }
    }
  }
}
