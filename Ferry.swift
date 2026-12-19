import SwiftUI

@main struct TwinportApp: App {
  @StateObject private var model = Browser()
  var body: some Scene {
    Window("Twinport", id: "main") {
      Home(model: model).frame(minWidth: 800, minHeight: 520)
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
              model.activeRemote ? model.busy || model.path.isEmpty : model.folder.path == "/")
        }
        CommandGroup(after: .newItem) {
          Button("Refresh") {
            model.browse(model.folder)
            model.check(force: true)
          }.keyboardShortcut("r").disabled(model.busy)
        }
      }
  }
}
struct Home: View {
  @ObservedObject var model: Browser
  @State var search = ""
  @Environment(\.accessibilityReduceMotion) var reduced
  @Environment(\.colorScheme) var scheme
  let blue = Color(red: 0.012, green: 0.537, blue: 1)
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Image(nsImage: NSApp.applicationIconImage)
          .resizable().interpolation(.high).frame(width: 32, height: 32)
        Text("Twinport").font(.system(size: 20, weight: .bold, design: .rounded))
        Divider().frame(height: 18).padding(.horizontal, 2)
        HStack(spacing: 7) {
          Circle().fill(model.online ? Color.green : Color.secondary).frame(width: 7, height: 7)
          Text(
            model.online
              ? (model.connection == "USB + Wi-Fi" ? "USB + Wi-Fi · 2 connected" : model.connection)
              : "Offline"
          ).font(.system(size: 12, weight: .medium))
        }.foregroundStyle(.secondary)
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
          model.browse(model.folder)
          model.check(force: true)
        } label: {
          Image(systemName: "arrow.clockwise").font(.system(size: 14, weight: .medium)).frame(
            width: 30, height: 30)
        }.help("Refresh (⌘R)").disabled(model.busy || model.connecting)
        Button {
          model.setupMessage = ""
          model.showWiFi = true
        } label: {
          Label(model.online || model.wireless ? "Connection" : "Connect Wi-Fi", systemImage: "wifi")
            .font(.system(size: 12, weight: .semibold)).padding(.horizontal, 14).frame(height: 32)
            .foregroundStyle(Color(nsColor: .labelColor))
        }.buttonStyle(FerryButton(glass: true)).disabled(model.busy || model.connecting)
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
          Button("Save to Phone") { model.saveEdit() }.buttonStyle(FerryButton()).disabled(
            model.busy || !model.online)
          Button("Close") {
            model.editing = nil
            try? fm.removeItem(at: edit.original)
          }.disabled(model.busy).help("Keep the edited Mac copy and close")
        }.buttonStyle(FerryButton()).padding(10).glassEffect(in: .rect(cornerRadius: 16))
      }
      if model.copying {
        TransferBar(display: model.display, model: model).padding(8)
          .transition(reduced ? .opacity : .move(edge: .bottom).combined(with: .opacity))
      } else {
        HStack(spacing: 8) {
          if model.busy || model.connecting { ProgressView().controlSize(.small) }
          Image(systemName: model.online ? "arrow.left.arrow.right" : "cable.connector")
          Text(
            model.message.isEmpty
              ? model.online ? (model.cableStatus.isEmpty ? "Drag files between panes to copy" : model.cableStatus) : model.hint : model.message
          )
          .lineLimit(1).truncationMode(.middle)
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
          } else if model.canInstall {
            Button {
              model.installer()
            } label: {
              Label("Send Android installer", systemImage: "arrow.down.to.line").padding(
                .horizontal, 6
              ).frame(height: 26)
            }
            .help("Copy Twinport.apk to the phone’s Download folder")
          }
        }.font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 18).frame(
          height: 36)
      }
    }.buttonStyle(FerryButton()).tint(blue)
      .animation(reduced ? nil : .snappy(duration: 0.28), value: model.copying)
      .animation(reduced ? nil : .snappy(duration: 0.27), value: model.online)
      .animation(reduced ? nil : .snappy(duration: 0.23), value: model.wireless)
      .sheet(isPresented: $model.showWiFi) { WiFiSetup(model: model) }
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
        "Twinport \(model.availableUpdate?.version ?? "") is available",
        isPresented: Binding(
          get: { model.availableUpdate != nil }, set: { if !$0 { model.availableUpdate = nil } })
      ) {
        Button("Download") {
          if let update = model.availableUpdate { model.downloadUpdate(update) }
        }
        Button("Release Notes") {
          if let url = model.availableUpdate?.releaseURL { NSWorkspace.shared.open(url) }
          model.availableUpdate = nil
        }
        Button("Later", role: .cancel) { model.availableUpdate = nil }
      } message: {
        Text("Saves Twinport-macOS.zip from GitHub Releases to your Downloads folder.")
      }
      .alert(
        "Twinport",
        isPresented: Binding(
          get: { model.updateNotice != nil }, set: { if !$0 { model.updateNotice = nil } })
      ) {
        Button("OK") { model.updateNotice = nil }
      } message: {
        Text(model.updateNotice ?? "")
      }
      .alert(
        "Twinport",
        isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })
      ) {
        Button("OK") { model.error = nil }
      } message: {
        Text(model.error ?? "")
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
          .menuStyle(.borderlessButton).fixedSize().disabled(model.busy).pointerStyle(.link)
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
            enabled: remote ? !model.path.isEmpty && !model.busy : model.folder.path != "/"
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
          VStack(alignment: .leading, spacing: 12) {
            step(1, "Plug in a USB data cable.")
            step(2, "Unlock your phone and tap the USB notification.")
            step(3, "Select File transfer / Android Auto.")
          }.frame(maxWidth: 310)
          Button {
            model.check(force: true)
          } label: {
            Text("Try again").fontWeight(.medium).padding(.horizontal, 19).padding(.vertical, 9)
              .foregroundStyle(.white).background(blue.gradient, in: Capsule())
          }
        }.padding(18)
        Spacer()
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .foregroundStyle(Color(nsColor: .labelColor))
  }
  func step(_ number: Int, _ text: String) -> some View {
    HStack(spacing: 10) {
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
    }.disabled(!enabled).accessibilityLabel(help).help(help)
      .onHover { hover = $0 }

  }
}
struct TransferBar: View {
  @Environment(\.accessibilityReduceMotion) var reduced
  @ObservedObject var display: TransferDisplay
  @ObservedObject var model: Browser
  var body: some View {
    let p = display.progress
    HStack(spacing: 16) {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 10) {
          Text(
            model.stopping
              ? "Stopping…" : model.paused ? "Paused" : p.name.isEmpty ? "Preparing…" : p.name
          )
          .fontWeight(.medium).lineLimit(1).truncationMode(.middle)
          Spacer()
          if p.copied > 0 { Text("\(p.copied) copied") }
          if p.skipped > 0 { Text("\(p.skipped) skipped") }
          if p.rate > 0 && !model.paused && !p.verifying { Text(String(format: "%.1f MB/s", p.rate)) }
          if !p.name.isEmpty {
            Text(p.fraction, format: .percent.precision(.fractionLength(0))).fontWeight(.medium)
          }
        }.font(.callout).monospacedDigit()
        ProgressView(value: p.fraction).progressViewStyle(.linear).controlSize(.small)
          .tint(model.paused ? .orange : .blue).accessibilityLabel("Current file").animation(
            reduced ? nil : .linear(duration: 0.13), value: p.fraction)
        HStack(spacing: 10) {
          if !p.pathSummary.isEmpty {
            Text(p.pathSummary)
              .foregroundStyle(
                p.usbBytes > 0 && p.wifiBytes > 0 ? Color.accentColor : Color.secondary)
          }
          Spacer()
          if !p.timingSummary.isEmpty {
            Text(p.timingSummary).foregroundStyle(.secondary)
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
        }.buttonStyle(FerryButton(glass: false)).disabled(model.stopping)
      }.fixedSize()
    }.foregroundStyle(Color(nsColor: .labelColor)).padding(.horizontal, 14).padding(.vertical, 9)
      .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
      .glassEffect(in: .rect(cornerRadius: 16))
      .animation(reduced ? nil : .snappy(duration: 0.22), value: model.paused)
  }
}
