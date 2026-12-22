import SwiftUI

@main @MainActor enum Launcher {
  // A mounted installer is read-only. Never replace an existing installation
  // from here — Finder can handle conflicts and authorization interactively.
  static func main() {
    let source = Bundle.main.bundleURL
    guard let volume = try? source.resourceValues(forKeys: [.volumeIsReadOnlyKey, .volumeNameKey]),
      volume.volumeIsReadOnly == true, volume.volumeName == "Lightspeed"
    else { return LightspeedApp.main() }

    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.activate(ignoringOtherApps: true)
    let destination = URL(fileURLWithPath: "/Applications/Lightspeed.app")
    let canCopy =
      !FileManager.default.fileExists(atPath: destination.path)
      && FileManager.default.isWritableFile(atPath: "/Applications")
    let alert = NSAlert()
    alert.messageText = "Install Lightspeed?"
    alert.informativeText =
      canCopy
      ? "Copy Lightspeed to Applications and open it from there."
      : "Drag Lightspeed to Applications in the installer window, then open it from Applications."
    alert.addButton(withTitle: canCopy ? "Install and Open" : "Show Installer")
    alert.addButton(withTitle: "Quit")
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    if canCopy {
      do {
        try FileManager.default.copyItem(at: source, to: destination)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: destination, configuration: configuration) {
          _, error in
          if let error { NSAlert(error: error).runModal() }
          NSApp.terminate(nil)
        }
        app.run()
        return
      } catch {
        NSAlert(error: error).runModal()
      }
    }
    NSWorkspace.shared.activateFileViewerSelecting([source])
  }
}

struct LightspeedApp: App {
  @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var delegate
  @StateObject private var model = Browser()
  var body: some Scene {
    Window("Lightspeed", id: "main") {
      Home(model: model, delegate: delegate).frame(minWidth: 800, minHeight: 520)
    }.defaultSize(width: 1050, height: 680).windowStyle(.hiddenTitleBar)
      .commands {
        CommandGroup(after: .appInfo) {
          Button(model.checkingUpdate ? "Checking for Updates…" : "Check for Updates…") {
            model.checkUpdates()
          }.disabled(model.checkingUpdate)
        }
        CommandMenu("Transfer") {
          Button(model.paused ? "Resume" : "Pause") { model.togglePause() }
            .keyboardShortcut("p", modifiers: .command).disabled(!model.copying || model.stopping)
          Button("Stop") { model.stop() }.keyboardShortcut(".", modifiers: .command).disabled(
            !model.copying || model.stopping)
          Divider()
          Button("Save Edit to Phone") { model.saveEdit() }.keyboardShortcut(
            "s", modifiers: .command
          ).disabled(model.editing == nil || model.busy || !model.online)
        }
        CommandMenu("Go") {
          Button("Back") { model.navigate(model.activeRemote, forward: false) }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(!model.canMove(model.activeRemote, forward: false))
          Button("Forward") { model.navigate(model.activeRemote, forward: true) }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(!model.canMove(model.activeRemote, forward: true))
          Button("Enclosing Folder") { model.up(model.activeRemote) }
            .keyboardShortcut(.upArrow, modifiers: .command)
            .disabled(
              model.activeRemote
                ? !model.canBrowsePhone || model.path.isEmpty : model.folder.path == "/")
        }
        CommandGroup(after: .newItem) {
          Button("Refresh") {
            model.refresh()
          }.keyboardShortcut("r")
        }
      }
  }
}
struct Home: View {
  @ObservedObject var model: Browser
  var delegate: MacAppDelegate
  @State var search = ""
  @State private var transfers = false
  @State private var devices = false
  @Environment(\.accessibilityReduceMotion) var reduced
  @Environment(\.colorScheme) var scheme
  @Environment(\.openWindow) private var openWindow
  let blue = Color(red: 0.012, green: 0.537, blue: 1)
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Image(nsImage: NSApp.applicationIconImage)
          .resizable().interpolation(.high).frame(width: 32, height: 32)
        Text("Lightspeed").font(.system(size: 20, weight: .bold, design: .rounded))
        ConnectionBadge(online: model.online, connection: model.connection)
        Button {
          transfers.toggle()
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "arrow.up.arrow.down.circle")
            if !model.queued.isEmpty { Text("\(model.queued.count)").monospacedDigit() }
          }.frame(minWidth: 30, minHeight: 30)
        }.help("Transfers and queue").accessibilityLabel("Transfers").popover(
          isPresented: $transfers
        ) { TransferCenter(model: model, display: model.display) }
        Button {
          devices.toggle()
        } label: {
          Image(systemName: "antenna.radiowaves.left.and.right").frame(width: 30, height: 30)
        }.help("Nearby devices and transfers").popover(isPresented: $devices) {
          NearbyPanel(model: model) { devices = false }
        }
        Spacer()
        HStack(spacing: 7) {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("Filter files", text: $search).textFieldStyle(.plain)
          if !search.isEmpty {
            Button {
              search = ""
            } label: {
              Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
          }
        }.padding(.horizontal, 10).frame(width: 195, height: 31)
          .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
        Button {
          model.checkUpdates()
        } label: {
          Group {
            if model.checkingUpdate {
              ProgressView().controlSize(.small)
            } else {
              Image(systemName: "arrow.down.circle").font(.system(size: 14.5, weight: .medium))
            }
          }.frame(width: 30, height: 30)
        }.help("Check for Updates").disabled(model.checkingUpdate).focusEffectDisabled()
        Button {
          model.refresh()
        } label: {
          Image(systemName: "arrow.clockwise").font(.system(size: 14, weight: .medium)).frame(
            width: 30, height: 30)
        }.help(model.copying && !model.canBrowsePhone ? "Refresh Mac files (⌘R)" : "Refresh (⌘R)")
          .focusEffectDisabled()
        Button {
          model.setupMessage = ""
          model.showWiFi = true
        } label: {
          Label(
            model.online || model.wireless ? "Connection" : "Connect Wi-Fi",
            systemImage: model.online && !model.wireless ? "cable.connector" : "wifi"
          )
          .font(.system(size: 12, weight: .semibold)).padding(.horizontal, 14).frame(height: 32)
          .foregroundStyle(Color(nsColor: .labelColor))
        }.buttonStyle(LightspeedButton(glass: true)).disabled(model.connecting)
          .focusEffectDisabled()
      }.padding(.horizontal, 20).frame(height: 60)
      Divider()
      HStack(spacing: 0) {
        pane(false).frame(maxWidth: .infinity)
        Divider()
        pane(true).frame(maxWidth: .infinity)
      }.background(Color(nsColor: .textBackgroundColor))
      Divider()
      if let edit = model.editing {
        HStack {
          Image(systemName: "pencil")
          Text(edit.item.name).lineLimit(1).truncationMode(.middle)
          Spacer()
          Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([edit.url]) }
          Button("Save to Phone") { model.saveEdit() }.buttonStyle(LightspeedButton()).disabled(
            model.busy || !model.online)
          Button("Close") {
            model.editing = nil
            try? fm.removeItem(at: edit.original)
          }.disabled(model.busy).help("Keep the edited Mac copy and close")
        }.buttonStyle(LightspeedButton()).padding(10).glassEffect(in: .rect(cornerRadius: 16))
      }
      NearbyProgress(nearby: model.nearby)
      if model.copying {
        TransferBar(display: model.display, model: model).padding(8)
          .transition(reduced ? .opacity : .move(edge: .bottom).combined(with: .opacity))
      } else {
        HStack(spacing: 8) {
          if model.busy || model.connecting || model.checkingUpdate {
            ProgressView().controlSize(.small)
          }
          Image(systemName: model.online ? "arrow.left.arrow.right" : "cable.connector")
          Text(
            model.message.isEmpty
              ? model.online
                ? (model.cableStatus.isEmpty
                  ? "Drag files between panes to copy" : model.cableStatus) : model.hint
              : model.message
          )
          .lineLimit(1).truncationMode(.middle)
          if case .downloading(let pct?) = model.updateStatus {
            ProgressView(value: Double(pct), total: 100)
              .progressViewStyle(.linear)
              .frame(width: 90)
          }
          Spacer()
          let temps = model.staleTempFiles
          if !temps.isEmpty {
            let total = ByteCountFormatter.string(
              fromByteCount: Int64(clamping: temps.reduce(0) { $0 + $1.size }), countStyle: .file)
            Button("Clean \(temps.count) temp (\(total))") { model.cleanTempFiles() }
              .foregroundStyle(Color(nsColor: .systemOrange))
              .help("Remove leftover partial transfer files from this folder")
            Divider().frame(height: 12)
          }
          if model.wireless {
            Button("Test links") { model.runLinkTest() }.disabled(model.busy || model.connecting)
              .help("Send and read back a temporary 48 MiB file, then delete it")
            Divider().frame(height: 12)
            Button("Disconnect Wi-Fi") { model.useUSB() }.disabled(model.busy || model.connecting)
          } else {
            AndroidDownloadButton()
          }
        }.font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 18).frame(
          height: 36)
      }
    }.buttonStyle(LightspeedButton()).tint(blue)
      .animation(reduced ? nil : .snappy(duration: 0.28), value: model.copying)
      .animation(reduced ? nil : .snappy(duration: 0.27), value: model.online)
      .animation(reduced ? nil : .snappy(duration: 0.23), value: model.wireless)
      .sheet(isPresented: $model.showWiFi) { WiFiSetup(model: model) }
      .sheet(isPresented: $model.showDevicePicker) { DevicePickerSheet(model: model) }
      .background(.regularMaterial)
      .alert(
        "Transfer test passed",
        isPresented: Binding(
          get: { model.testResult != nil }, set: { if !$0 { model.testResult = nil } })
      ) {
        Button("OK") { model.testResult = nil }
      } message: {
        Text(model.testResult ?? "")
      }
      .alert(
        "Lightspeed \(model.availableUpdate?.version ?? "") is available",
        isPresented: Binding(
          get: { model.availableUpdate != nil }, set: { if !$0 { model.availableUpdate = nil } })
      ) {
        Button("Update Now") {
          if let update = model.availableUpdate { model.downloadUpdate(update) }
        }
        Button("Release Notes") {
          if let url = model.availableUpdate?.releaseURL { NSWorkspace.shared.open(url) }
          model.availableUpdate = nil
        }
        Button("Later", role: .cancel) { model.availableUpdate = nil }
      } message: {
        let summary = AppUpdate.notesSummary(model.availableUpdate?.notes ?? "")
        if !summary.isEmpty {
          Text(verbatim: "What’s new\n\n" + summary)
        }
      }
      .alert(
        "Lightspeed",
        isPresented: Binding(
          get: { model.updateNotice != nil }, set: { if !$0 { model.updateNotice = nil } })
      ) {
        Button("OK") { model.updateNotice = nil }
      } message: {
        Text(model.updateNotice ?? "")
      }
      .alert(
        "Lightspeed",
        isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })
      ) {
        Button("OK") { model.error = nil }
      } message: {
        Text(model.error ?? "")
      }
      .onAppear {
        delegate.openMainWindow = { openWindow(id: "main") }
        delegate.attach(model)
      }
  }
  func pane(_ remote: Bool) -> some View {
    let files = (remote ? model.android : model.mac).filter {
      search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
    }
    let storage = model.volumes.first { $0.id == model.volume }?.name ?? "Storage"
    return VStack(spacing: 0) {
      HStack(spacing: 9) {
        Image(systemName: remote ? "iphone" : "laptopcomputer").font(
          .system(size: 17, weight: .medium)
        ).foregroundStyle(blue).frame(width: 22)
        Text(remote ? model.title : "On My Mac").font(.system(size: 15, weight: .semibold))
          .lineLimit(1)
        Spacer()
        if !remote {
          Button {
            let p = NSOpenPanel()
            p.canChooseDirectories = true
            p.canChooseFiles = false
            p.directoryURL = model.folder
            if p.runModal() == .OK, let url = p.url { model.browse(url) }
          } label: {
            Label("Choose folder", systemImage: "folder").font(.callout).padding(.horizontal, 6)
              .frame(height: 27)
          }
        } else if model.volumes.count > 1 {
          Menu("Storage") {
            ForEach(model.volumes) { v in Button(v.name) { model.open([], volume: v.id) } }
          }
          .menuStyle(.borderlessButton).fixedSize().disabled(!model.canBrowsePhone).pointerStyle(
            .link)
        }
      }.padding(.horizontal, 18).frame(height: 50)
      if !remote || model.online {
        HStack(spacing: 2) {
          let back = model.canMove(remote, forward: false)
          let forward = model.canMove(remote, forward: true)
          Arrow(symbol: "chevron.left", help: "Back (⌘[)", enabled: back) {
            model.navigate(remote, forward: false)
          }
          Arrow(symbol: "chevron.right", help: "Forward (⌘])", enabled: forward) {
            model.navigate(remote, forward: true)
          }
          Arrow(
            symbol: "arrow.up", help: "Enclosing folder (⌘↑)",
            enabled: remote ? !model.path.isEmpty && model.canBrowsePhone : model.folder.path != "/"
          ) { model.up(remote) }
          Divider().frame(height: 18).padding(.horizontal, 3)
          let localPath = model.folder.path(percentEncoded: false)
          let home = fm.homeDirectoryForCurrentUser.path
          let displayPath =
            localPath.hasPrefix(home + "/") || localPath == home
            ? "~" + String(localPath.dropFirst(home.count)) : localPath
          let crumb =
            remote ? ([storage] + model.path.map(\.name)).joined(separator: "  ›  ") : displayPath
          Text(crumb).lineLimit(1).truncationMode(.head).help(crumb).padding(.leading, 5)
          Spacer()
          Text("\(files.count) \(files.count==1 ? "item":"items")").monospacedDigit().fixedSize()
        }.font(.system(size: 12)).foregroundStyle(.secondary).padding(.leading, 12).padding(
          .trailing, 18
        ).padding(.bottom, 9)
        Divider()
        Files(model: model, remote: remote, rows: files).padding(.vertical, 5).overlay {
          if files.isEmpty {
            Text(search.isEmpty ? "Empty folder" : "No matches").foregroundStyle(.secondary)
              .allowsHitTesting(false)
          }
        }
      } else if model.wireless {
        Spacer()
        Image(systemName: "wifi.exclamationmark").font(.largeTitle).foregroundStyle(blue)
        Text("Phone disconnected").font(.title2.bold()).padding(12)
        Button {
          model.setupMessage = ""

          model.showWiFi = true
        } label: {
          Text("Reconnect").padding(.horizontal, 16).frame(height: 34)
        }
        Spacer()
      } else {
        Spacer()
        VStack(spacing: 18) {
          ZStack {
            Circle().fill(blue.opacity(0.06)).frame(width: 118, height: 118)
            Circle().stroke(blue.opacity(0.12)).frame(width: 96, height: 96)
            Image(systemName: "iphone").font(.system(size: 54, weight: .light)).foregroundStyle(
              blue)
            Image(systemName: "arrow.left.arrow.right.circle.fill").font(.system(size: 26))
              .symbolRenderingMode(.palette).foregroundStyle(.white, blue).offset(x: 19, y: 19)
          }
          Text("Connect your Android").font(.system(size: 22, weight: .semibold, design: .rounded))
          Text("Share wirelessly on Wi-Fi, or plug in USB anytime to bond both links.")
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 320)
          VStack(alignment: .leading, spacing: 12) {
            step(1, "Tap Start sharing in Lightspeed on Android using the same Wi-Fi.")
            step(2, "Match the 4-digit code once to trust this Mac.")
            step(3, "Optional: plug in USB and select File transfer to double transfer speed.")
          }.frame(maxWidth: 340, alignment: .leading)
          HStack(spacing: 10) {
            Button {
              model.setupMessage = ""
              model.showWiFi = true
            } label: {
              Label("Connect Wi-Fi", systemImage: "wifi")
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 18)
                .frame(height: 36)
                .foregroundStyle(.white)
                .background(blue.gradient, in: Capsule())
            }
            Button {
              model.check(force: true)
            } label: {
              Text("Try again")
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 16)
                .frame(height: 36)
                .foregroundStyle(Color(nsColor: .labelColor))
            }.buttonStyle(LightspeedButton(glass: true))
          }.padding(.top, 2)
        }.padding(18)
        Spacer()
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .foregroundStyle(Color(nsColor: .labelColor))
  }
  func step(_ number: Int, _ text: String) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Text("\(number)").font(.caption.bold()).foregroundStyle(blue).frame(width: 21, height: 21)
        .background(blue.opacity(0.1), in: Circle())
      Text(text).foregroundStyle(Color(nsColor: .secondaryLabelColor)).fixedSize(
        horizontal: false, vertical: true)
    }
  }
}

struct Arrow: View {
  let symbol: String
  let help: String
  let enabled: Bool
  let action: () -> Void
  @State private var hover = false
  var body: some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
        .frame(width: 28, height: 26)
        .foregroundStyle(
          enabled ? Color(nsColor: .labelColor) : Color(nsColor: .tertiaryLabelColor)
        )
        .background(
          Color.clear,
          in: RoundedRectangle(cornerRadius: 6)
        )
        .contentShape(Rectangle())
    }.disabled(!enabled).accessibilityLabel(help).help(help).focusEffectDisabled()
      .onHover { hover = $0 }

  }
}
struct ConnectionBadge: View {
  let online: Bool
  let connection: String
  private let usbColor = Color(red: 0.043, green: 0.357, blue: 0.941)
  private let wifiColor = Color(red: 0.055, green: 0.682, blue: 0.882)
  var body: some View {
    if !online {
      HStack(spacing: 6) {
        Circle().fill(Color.secondary.opacity(0.65)).frame(width: 6.5, height: 6.5)
        Text("Offline").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary)
      }
      .padding(.horizontal, 10).frame(height: 25)
      .background(Color.primary.opacity(0.05), in: Capsule())
    } else {
      let hasUSB = connection.contains("USB")
      let hasWiFi = connection.contains("Wi-Fi")
      HStack(spacing: 6) {
        if hasUSB {
          chip("cable.connector", "USB", usbColor)
        }
        if hasUSB && hasWiFi {
          Image(systemName: "plus").font(.system(size: 8.5, weight: .bold))
            .foregroundStyle(.secondary.opacity(0.75))
        }
        if hasWiFi {
          chip("wifi", "Wi-Fi", wifiColor)
        }
      }
    }
  }
  private func chip(_ symbol: String, _ label: String, _ tint: Color) -> some View {
    HStack(spacing: 4) {
      Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
      Text(label).font(.system(size: 11, weight: .semibold))
    }
    .foregroundStyle(.primary)
    .padding(.horizontal, 9).frame(height: 24)
    .background(tint.opacity(0.14), in: Capsule())
  }
}

struct SegmentGrid: View {
  let segments: [UInt8]
  let paused: Bool
  private let usbColor = Color(red: 0.043, green: 0.357, blue: 0.941)
  private let wifiColor = Color(red: 0.078, green: 0.718, blue: 0.910)
  var body: some View {
    HStack(spacing: 2.5) {
      ForEach(0..<segments.count, id: \.self) { index in
        let state = segments[index]
        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
          .fill(color(for: state))
          .frame(maxWidth: .infinity)
          .frame(height: 10)
      }
    }
    .accessibilityLabel("Transfer segments")
  }
  private func color(for state: UInt8) -> Color {
    switch state {
    case SegmentState.usb.rawValue:
      return paused ? Color.orange.opacity(0.85) : usbColor
    case SegmentState.wifi.rawValue:
      return paused ? Color.orange.opacity(0.55) : wifiColor
    case SegmentState.active.rawValue:
      return paused ? Color.orange.opacity(0.35) : usbColor.opacity(0.38)
    default:
      return Color.primary.opacity(0.085)
    }
  }
}

struct TransferBar: View {
  @Environment(\.accessibilityReduceMotion) var reduced
  @ObservedObject var display: TransferDisplay
  @ObservedObject var model: Browser
  private let usbColor = Color(red: 0.043, green: 0.357, blue: 0.941)
  private let wifiColor = Color(red: 0.078, green: 0.718, blue: 0.910)
  var body: some View {
    let p = display.progress
    HStack(spacing: 16) {
      VStack(alignment: .leading, spacing: 7) {
        let name = p.name.isEmpty ? model.activeCopy?.title ?? model.message : p.name
        Text(name).font(.callout.bold()).fixedSize(horizontal: false, vertical: true)
          .help(name)
        HStack(spacing: 10) {
          if model.stopping {
            Text("Stopping…")
          } else if model.paused {
            Text("Paused")
          } else if p.name.isEmpty && name != model.message {
            Text(model.message)
          }
          if !model.queued.isEmpty { Text("\(model.queued.count) queued").fontWeight(.semibold) }
          Spacer(minLength: 0)
          if p.fileCount > 0 {
            Text("\(p.copied) of \(p.fileCount) files").foregroundStyle(.secondary)
          } else if p.copied > 0 {
            Text("\(p.copied) done").foregroundStyle(.secondary)
          }
          if p.skipped > 0 { Text("\(p.skipped) skipped").foregroundStyle(.secondary) }
          if p.rate > 0 && !model.paused && !p.verifying {
            Text(String(format: "%.1f MB/s", p.rate)).fontWeight(.semibold)
          }
          if !p.etaText.isEmpty && !model.paused {
            Text(p.etaText).foregroundStyle(.secondary)
          }
          if !p.name.isEmpty {
            Text(p.fraction, format: .percent.precision(.fractionLength(0)))
              .fontWeight(.semibold).foregroundStyle(model.paused ? .orange : .primary)
              .frame(minWidth: 34, alignment: .trailing)
          }
        }.font(.callout).monospacedDigit()
        SegmentGrid(segments: p.segments, paused: model.paused)
          .animation(reduced ? nil : .easeOut(duration: 0.16), value: p.segments)
        HStack(spacing: 12) {
          if p.usbBytes > 0 {
            legend(usbColor, "USB", formatBytes(p.usbBytes))
          }
          if p.wifiBytes > 0 {
            legend(wifiColor, "Wi-Fi", formatBytes(p.wifiBytes))
          }
          Spacer()
          if !p.sizeSummary.isEmpty {
            Text(p.sizeSummary).foregroundStyle(.secondary)
          }
        }.font(.system(size: 11, weight: .medium)).monospacedDigit()
      }
      GlassEffectContainer(spacing: 6) {
        HStack(spacing: 8) {
          Button {
            model.togglePause()
          } label: {
            Label(
              model.paused ? "Resume" : "Pause",
              systemImage: model.paused ? "play.fill" : "pause.fill"
            )
            .foregroundStyle(Color(nsColor: .labelColor))
            .frame(width: 100, height: 34)
            .background(Color.primary.opacity(0.065), in: Capsule())
            .glassEffect(.regular.interactive(), in: .capsule)
            .contentShape(Capsule())
          }.help(model.paused ? "Resume (⌘P)" : "Pause (⌘P)")
          Button {
            model.stop()
          } label: {
            Image(systemName: "stop.fill").foregroundStyle(Color(nsColor: .systemRed))
              .frame(width: 34, height: 34)
              .background(Color.red.opacity(0.10), in: Circle())
              .glassEffect(.regular.interactive(), in: .circle)
              .contentShape(Circle())
          }.buttonBorderShape(.circle).accessibilityLabel("Stop transfer").help("Stop (⌘.)")
        }.buttonStyle(LightspeedButton(glass: false)).disabled(model.stopping)
      }.fixedSize()
    }.foregroundStyle(Color(nsColor: .labelColor)).padding(.horizontal, 14).padding(.vertical, 10)
      .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
      .glassEffect(in: .rect(cornerRadius: 16))
      .animation(reduced ? nil : .snappy(duration: 0.22), value: model.paused)
  }
  private func legend(_ dot: Color, _ label: String, _ amount: String) -> some View {
    HStack(spacing: 5) {
      RoundedRectangle(cornerRadius: 2, style: .continuous).fill(dot).frame(width: 8, height: 8)
      Text(label).foregroundStyle(.secondary)
      Text(amount).foregroundStyle(.primary)
    }
  }
}

private struct TransferCenter: View {
  @ObservedObject var model: Browser
  @ObservedObject var display: TransferDisplay
  @State private var discard: Recovery?
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Transfers").font(.headline)
      PanelScroll(limit: 440) {
        if model.copying {
          let p = display.progress
          VStack(alignment: .leading, spacing: 7) {
            HStack {
              Text(
                model.stopping
                  ? "Stopping" : model.paused ? "Paused" : p.verifying ? "Verifying" : "In progress"
              ).fontWeight(.semibold)
              Spacer()
              if !p.name.isEmpty {
                Text(p.fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
              }
            }
            Text(p.name.isEmpty ? model.activeCopy?.title ?? model.message : p.name)
            if let copy = model.activeCopy {
              Text("To " + copy.destination).font(.callout).foregroundStyle(.secondary)
            }
            if p.name.isEmpty {
              if model.activeCopy != nil { Text(model.message).foregroundStyle(.secondary) }
            } else {
              ProgressView(value: min(1, max(0, p.fraction))).tint(.secondary)
              Text(
                [
                  p.sizeSummary,
                  model.paused || p.verifying || p.rate == 0
                    ? "" : String(format: "%.1f MB/s", p.rate),
                  model.paused || p.verifying ? "" : p.etaText,
                ]
                .filter { !$0.isEmpty }.joined(separator: " · ")
              ).font(.callout).monospacedDigit()
            }
            HStack {
              Button(model.paused ? "Resume" : "Pause") { model.togglePause() }
              Button("Stop") { model.stop() }
            }.disabled(model.stopping)
          }.fixedSize(horizontal: false, vertical: true)
        }
        if model.interrupted.isEmpty && model.queued.isEmpty && !model.copying
          && model.completedTransfers.isEmpty
        {
          Text("No transfers yet").foregroundStyle(.secondary)
        }
        if !model.queued.isEmpty { Text("Queued (\(model.queued.count))").font(.headline) }
        ForEach(model.queued) { item in
          HStack {
            copyLabel(item.details)
            Button("Remove") { model.removeQueued(item.id) }.fixedSize()
          }
        }
        if !model.interrupted.isEmpty { Text("Interrupted").font(.headline) }
        ForEach(model.interrupted) { job in
          let reason = job.pin == model.currentPin ? job.reason : "Reconnect the original phone"
          let resumeDisabled = model.currentPin != job.pin || !model.canAcceptCopy
          let discardDisabled = job.upload && (model.currentPin != job.pin || model.busy)
          HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
              Text(job.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
              Text(reason).font(.callout).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
              Button(model.copying ? "Queue" : "Resume") { model.retry(job) }
                .buttonStyle(.borderedProminent).tint(Color(red: 0.012, green: 0.537, blue: 1))
                .disabled(resumeDisabled)
              Button("Discard…") { discard = job }.disabled(discardDisabled)
            }.fixedSize()
          }.padding(.vertical, 2)
        }
        if !model.completedTransfers.isEmpty { Text("Completed").font(.headline) }
        ForEach(model.completedTransfers) { job in
          HStack {
            copyLabel(job)
            Button {
              NSWorkspace.shared.activateFileViewerSelecting(job.urls)
            } label: {
              Image(systemName: "magnifyingglass").frame(width: 22, height: 22)
            }.buttonStyle(.plain).help("Show in Finder").accessibilityLabel("Show in Finder")
          }
        }
      }
    }.padding(16).frame(width: 464).buttonStyle(.bordered).tint(.primary)
      .confirmationDialog(
        "Discard saved progress and partial files?",
        isPresented: Binding(
          get: { discard != nil }, set: { if !$0 { discard = nil } }), presenting: discard
      ) { job in
        Button("Discard", role: .destructive) { model.discard(job) }
      }
  }
  private func copyLabel(_ copy: CopyDetails) -> some View {
    HStack(alignment: .top, spacing: 9) {
      Image(systemName: copy.upload ? "arrow.up.circle" : "arrow.down.circle").foregroundStyle(
        .secondary)
      VStack(alignment: .leading, spacing: 4) {
        Text(copy.title).fontWeight(.medium).textSelection(.enabled)
        Text("To " + copy.destination).font(.callout).foregroundStyle(.secondary)
      }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
  }

}

struct NearbyProgress: View {
  @ObservedObject var nearby: Nearby
  var body: some View {
    if !nearby.status.isEmpty {
      HStack {
        Text(nearby.status).fixedSize(horizontal: false, vertical: true)
        Spacer()
        if let fraction = nearby.fraction {
          SegmentGrid(
            segments: (0..<48).map { Double($0) < fraction * 48 ? SegmentState.wifi.rawValue : 0 },
            paused: false
          ).frame(width: 260)
          Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
        } else {
          Button("Dismiss") { nearby.status = "" }
        }
      }.padding(.horizontal, 18).padding(.vertical, 6)
    }
  }
}

struct NearbyPanel: View {
  @ObservedObject var model: Browser
  let dismiss: () -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Nearby devices").font(.headline)
      PanelScroll(limit: 340) { NearbyList(nearby: model.nearby) }
      Divider()
      Button {
        dismiss()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { model.shareFiles(panel.urls) }
      } label: {
        Label("Send files or folders", systemImage: "paperplane")
          .labelStyle(.titleAndIcon).fontWeight(.semibold).fixedSize()
          .frame(maxWidth: .infinity, minHeight: 30).foregroundStyle(.primary)
      }.buttonStyle(.bordered).controlSize(.large).tint(.primary).frame(maxWidth: .infinity)
    }.padding(16).frame(width: 464)
  }
}
