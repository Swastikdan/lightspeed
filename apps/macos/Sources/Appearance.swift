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
        if #available(macOS 26, *), glass {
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

  @State private var contentHeight: CGFloat = 360
  var body: some View {
    ScrollView {
      content.padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          contentHeight = $0
        }
    }
    .scrollBounceBehavior(.basedOnSize)
    .frame(width: 540, height: min(contentHeight, 540))
    .overlay(alignment: .topTrailing) {
      Button {
        model.closeSetup()
      } label: {
        Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.secondary).frame(width: 28, height: 28)
          .background(.quaternary.opacity(0.6), in: Circle())
      }.buttonStyle(LightspeedButton()).padding(16)
        .accessibilityLabel("Close").help("Close (Esc)")
    }
    .onAppear { model.setupEdited = false }
    .onChange(of: address) { model.setupEdited = true }
    .onExitCommand { model.closeSetup() }
  }

  private var content: some View {
    VStack(alignment: .leading, spacing: 16) {
      if model.online && !model.wireless {
        Label("USB connected", systemImage: "cable.connector").font(.app(17, .bold))
        Text(
          "You can transfer files now. To also use Wi-Fi, keep both devices on the same network and tap Start sharing in Lightspeed on Android. Match the code on both devices the first time."
        )
        .fixedSize(horizontal: false, vertical: true)
        if !model.cableStatus.isEmpty { Text(model.cableStatus).fontWeight(.medium) }
        HStack {
          AndroidDownloadButton()
          Button("Pair over USB") { model.retryCable() }.disabled(model.busy || model.connecting)
          Spacer()
          Button("Check for updates") {
            model.showWiFi = false
            model.checkUpdates()
          }.disabled(model.checkingUpdate)
          Button("Done") { model.closeSetup() }.keyboardShortcut(.defaultAction)
        }.pointerStyle(.link)
      } else if model.online && model.wireless {
        Label(model.connection, systemImage: "wifi").font(.app(17, .bold))
        Text(model.title)
        HStack {
          Button("Test links") {
            model.showWiFi = false
            model.runLinkTest()
          }.disabled(model.busy)
          Button("Check for updates") {
            model.showWiFi = false
            model.checkUpdates()
          }.disabled(model.checkingUpdate)
          Spacer()
          Button("Done") { model.closeSetup() }.keyboardShortcut(.defaultAction)
        }.pointerStyle(.link)
      } else {
        AndroidDownloadButton()
        Label("Connect your Android", systemImage: "wifi").font(.app(17, .bold))
        Text(
          "Tap Start sharing in Lightspeed on Android. USB File transfer starts pairing. Check the code on both devices. For Wi-Fi alone, enter the phone’s address."
        ).fixedSize(horizontal: false, vertical: true)
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
          GridRow {
            Text("Wi-Fi address")
            TextField("192.168.1.8", text: $address).accessibilityLabel("Wi-Fi address")
          }
        }.textFieldStyle(.roundedBorder).controlSize(.large).disabled(model.connecting)
        Label(
          "Keep USB in File transfer mode to use both links for large files.",
          systemImage: "cable.connector"
        ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if !model.confirmation.isEmpty {
          Text(model.confirmation).font(.app(36, .semibold))
            .monospacedDigit().tracking(7).frame(maxWidth: .infinity)
        }
        if !model.setupMessage.isEmpty {
          Text(model.setupMessage).fontWeight(.medium).textSelection(.enabled).fixedSize(
            horizontal: false, vertical: true)
        }
        if model.awaitingSavedPhone && !model.connecting && model.setupMessage.isEmpty {
          HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Looking for your saved phone. It connects as soon as sharing is on.")
          }.foregroundStyle(.secondary)
        }
        HStack {
          if model.connecting { ProgressView().controlSize(.small) }
          Button("Check for updates") {
            model.showWiFi = false
            model.checkUpdates()
          }.disabled(model.checkingUpdate || model.connecting)
          Spacer()
          Button("Cancel") { model.closeSetup() }.keyboardShortcut(.cancelAction)
          Button("Connect") {
            model.useWiFi(address.trimmingCharacters(in: .whitespacesAndNewlines))
          }.keyboardShortcut(.defaultAction).disabled(
            model.connecting || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.pointerStyle(.link)
      }
      if !model.savedDevices.isEmpty {
        Divider()
        HStack {
          Text("Trusted phones").font(.app(13, .semibold))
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
        .foregroundStyle(.secondary).font(.app(12)).fixedSize(horizontal: false, vertical: true)
        ForEach(model.savedDevices) { device in
          SavedPhoneRow(model: model, device: device)
            .disabled(model.connecting)
        }
      }
    }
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
          Button("Reconnect") { model.useWiFi(ip, code: pin) }.disabled(model.busy)
            .help("Reconnect to \(device.displayName)")
        }
      }
      HStack(spacing: 8) {
        TextField("Nickname on this Mac", text: $nickname)
          .textFieldStyle(.roundedBorder)
          .accessibilityLabel("Nickname for " + device.name)
          .onSubmit { save() }
        Button("Save") { save() }.disabled(nickname == (device.nickname ?? ""))
      }
      Toggle(
        "Auto-reconnect",
        isOn: Binding(
          get: { device.autoReconnect == true },
          set: { model.setAutoReconnect(device, enabled: $0) }
        )
      ).toggleStyle(.switch).controlSize(.small).tint(.accent)
    }
    .padding(12)
    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
    .onAppear { nickname = device.nickname ?? "" }
    .onChange(of: nickname) {
      if nickname != (device.nickname ?? "") { model.setupEdited = true }
    }
  }

  private func save() {
    model.renameDevice(device, to: nickname)
    nickname = model.savedDevices.first { $0.id == device.id }?.nickname ?? ""
  }
}

struct AndroidDownloadButton: View {
  static let address = "https://lightspeedapp.vercel.app/downloads/#android"
  @State private var showing = false

  static func code() -> CGImage? {
    guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
    filter.setValue(Data(address.utf8), forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    guard let image = filter.outputImage?.transformed(by: .init(scaleX: 10, y: 10)) else {
      return nil
    }
    return CIContext().createCGImage(image, from: image.extent)
  }

  var body: some View {
    Button {
      showing.toggle()
    } label: {
      Label("Get Android app", systemImage: "qrcode").padding(.horizontal, 5).frame(minHeight: 24)
    }.popover(isPresented: $showing) {
      VStack(spacing: 12) {
        Text("Lightspeed for Android").font(.app(13, .semibold))
        if let image = Self.code() {
          Image(decorative: image, scale: 2).interpolation(.none).padding(24).background(
            .white, in: RoundedRectangle(cornerRadius: 12))
        }
        Text(
          "Scan with your phone’s camera to download Lightspeed for Android 12 or newer."
        )
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        Text(Self.address).font(.app(12)).foregroundStyle(.secondary).textSelection(.enabled)
        Button("Copy download link") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(Self.address, forType: .string)
        }.buttonStyle(.bordered)
      }.padding(20).frame(width: 340)
    }
  }
}
