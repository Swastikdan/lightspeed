import SwiftUI

struct LightspeedButton: ButtonStyle {
  var glass = false
  func makeBody(configuration: Configuration) -> some View {
    Face(configuration: configuration, glass: glass)
  }
  struct Face: View {
    let configuration: ButtonStyle.Configuration
    let glass: Bool
    @Environment(\.isEnabled) var enabled
    @Environment(\.accessibilityReduceMotion) var reduced
    @State var hovering = false
    var body: some View {
      Group {
        if glass {
          configuration.label
            .background(
              Color.primary.opacity(
                !enabled ? 0.03 : configuration.isPressed ? 0.14 : hovering ? 0.095 : 0.05),
              in: Capsule()
            )
            .glassEffect(.regular.interactive(), in: .capsule)
        } else {
          configuration.label.background(
            Color(nsColor: .labelColor).opacity(
              !enabled ? 0 : configuration.isPressed ? 0.12 : hovering ? 0.065 : 0),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
      }
      .focusEffectDisabled()
      .contentShape(Rectangle())
      .pointerStyle(enabled ? .link : .default)
      .onHover { hovering = $0 }
      .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.86 : 1.0)
      .scaleEffect(reduced || !enabled ? 1 : configuration.isPressed ? 0.97 : 1.0)
      .animation(reduced ? nil : .easeOut(duration: 0.12), value: hovering)
      .animation(reduced ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
    }
  }
}

struct WiFiSetup: View {
  @ObservedObject var model: Browser
  @State var address = UserDefaults.standard.string(forKey: "lightspeedIP") ?? ""

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      if model.online && !model.wireless {
        Label("USB connected", systemImage: "cable.connector").font(.title2.bold())
        Text(
          "You can transfer files now. To also use Wi-Fi, keep both devices on the same network and tap Start sharing in Lightspeed on Android. Match the code on both devices the first time."
        )
        .fixedSize(horizontal: false, vertical: true)
        if !model.cableStatus.isEmpty { Text(model.cableStatus).fontWeight(.medium) }
        HStack {
          Button("Send installer") { model.installer() }.disabled(!model.canInstall)
          Button("Pair over USB") { model.retryCable() }.disabled(!model.canInstall)
          Spacer()
          Button("Check updates") {
            model.showWiFi = false
            model.checkUpdates()
          }.disabled(model.checkingUpdate)
          Button("Done") { model.showWiFi = false }.keyboardShortcut(.defaultAction).disabled(
            model.connecting)
        }.pointerStyle(.link)
      } else if model.online && model.wireless {
        Label(model.connection, systemImage: "wifi").font(.title2.bold())
        Text(model.title)
        HStack {
          Button("Test links") {
            model.showWiFi = false
            model.runLinkTest()
          }
          Button("Check updates") {
            model.showWiFi = false
            model.checkUpdates()
          }.disabled(model.checkingUpdate)
          Spacer()
          Button("Done") { model.showWiFi = false }.keyboardShortcut(.defaultAction).disabled(
            model.connecting)
        }.pointerStyle(.link)
      } else {
        Label("Connect your Android", systemImage: "wifi").font(.title2.bold())
        Text(
          "Tap Start sharing in Lightspeed on Android. USB File transfer starts pairing. Check the code on both devices. For Wi-Fi alone, enter the phone’s address."
        ).fixedSize(horizontal: false, vertical: true)
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
          GridRow {
            Text("Wi-Fi address")
            TextField("192.168.1.8", text: $address)
          }
        }.textFieldStyle(.roundedBorder).controlSize(.large).disabled(model.connecting)
        Label(
          "Keep USB in File transfer mode to use both links for large files.",
          systemImage: "cable.connector"
        ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if !model.confirmation.isEmpty {
          Text(model.confirmation).font(.system(size: 36, weight: .semibold, design: .rounded))
            .monospacedDigit().tracking(7).frame(maxWidth: .infinity)
        }
        if !model.setupMessage.isEmpty {
          Text(model.setupMessage).fontWeight(.medium).textSelection(.enabled).fixedSize(
            horizontal: false, vertical: true)
        }
        HStack {
          if model.connecting { ProgressView().controlSize(.small) }
          Button("Check updates") {
            model.showWiFi = false
            model.checkUpdates()
          }.disabled(model.checkingUpdate)
          Spacer()
          Button("Cancel") { model.showWiFi = false }.keyboardShortcut(.cancelAction)
          Button("Connect") { model.useWiFi(address) }.keyboardShortcut(.defaultAction)
        }.disabled(model.connecting).pointerStyle(.link)
      }
      if !model.savedDevices.isEmpty {
        Divider()
        HStack {
          Text("Trusted phones").font(.headline)
          Spacer()
          if model.reconnectPaused
            && model.savedDevices.contains(where: { $0.autoReconnect == true })
          {
            Button("Resume auto-reconnect") {
              model.resumeReconnection()
              model.showWiFi = false
            }
            .disabled(model.connecting)
          }
        }
        Text(
          model.reconnectPaused
            ? "Auto-reconnect is paused after disconnecting."
            : "Lightspeed reconnects quietly while it’s in the menu bar and sharing is on. Nicknames stay on this Mac."
        )
        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
        ScrollView {
          VStack(spacing: 10) {
            ForEach(model.savedDevices) { device in
              SavedPhoneRow(model: model, device: device)
            }
          }.padding(.horizontal, 2)
        }.frame(height: min(230, CGFloat(model.savedDevices.count) * 106))
          .disabled(model.connecting || model.busy)
      }
    }.padding(24).frame(width: 490).interactiveDismissDisabled(model.connecting)
  }
}

private struct SavedPhoneRow: View {
  @ObservedObject var model: Browser
  let device: TargetDevice
  @State private var nickname = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(device.name).fontWeight(.semibold).lineLimit(1)
        Text(device.shortID).monospaced().foregroundStyle(.secondary)
        Spacer()
        if model.currentPin == device.pin {
          Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else if let ip = device.address, let pin = device.pin {
          Button("Reconnect") { model.useWiFi(ip, code: pin) }
            .help("Reconnect to \(device.displayName)")
        }
      }
      HStack(spacing: 8) {
        TextField("Nickname on this Mac", text: $nickname)
          .textFieldStyle(.roundedBorder)
          .onSubmit { save() }
        Button("Save") { save() }.disabled(nickname == (device.nickname ?? ""))
        Toggle(
          "Auto-reconnect",
          isOn: Binding(
            get: { device.autoReconnect == true },
            set: { model.setAutoReconnect(device, enabled: $0) }
          )
        ).toggleStyle(.switch).controlSize(.small)
      }
    }
    .padding(12)
    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
    .onAppear { nickname = device.nickname ?? "" }
  }

  private func save() {
    model.renameDevice(device, to: nickname)
    nickname = model.savedDevices.first { $0.id == device.id }?.nickname ?? ""
  }
}
