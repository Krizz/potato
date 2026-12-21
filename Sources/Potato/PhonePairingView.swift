import CoreImage.CIFilterBuiltins
import SwiftUI

struct PhonePairingView: View {
    private enum Mode: String, CaseIterable {
        case qr = "QR Code", code = "Pairing Code", connect = "Already Paired"
    }

    private enum Status: Equatable {
        case ready, working, paired, offline, failed(String)
    }

    let phone: Phone
    @Environment(\.dismiss) private var dismiss
    @State private var mode = Mode.qr
    @State private var status = Status.ready
    @State private var qr = WirelessADB.QR()
    @State private var expires = Date()
    @State private var address = ""
    @State private var code = ""
    @State private var attempt = 0
    @State private var target: (endpoint: WirelessADB.Endpoint, guid: String?)?
    @State private var existing = Set<String>()

    private var connected: PhoneDevice? {
        if let target {
            return phone.listing.devices.first { target.endpoint.matches($0, guid: target.guid) }
        }
        guard mode == .qr, status == .ready else { return nil }
        return phone.listing.devices.first { $0.transport == .wifi && !existing.contains($0.serial) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Connect Android over Wi-Fi").font(.title2.bold())
            if let device = connected {
                Label("\(device.model) connected over Wi-Fi", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Keep Wireless debugging on to reconnect automatically.")
                HStack {
                    Button("Pair Another Phone…") {
                        existing = Set(phone.listing.devices.map(\.serial))
                        mode = .qr
                        reset()
                    }
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            } else {
                Text("Connect your Mac and phone to the same Wi-Fi network.")
                    .fixedSize(horizontal: false, vertical: true)
                Picker("Connection method", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .disabled(status == .working)
                .onChange(of: mode) { reset() }
                if status == .paired || status == .offline {
                    Label("Paired with this Mac", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    if status == .offline {
                        Text("Wi-Fi isn’t connected yet. Enter the IP address and port from the main Wireless debugging screen.")
                        Button("Enter Connection Address…") { mode = .connect }
                    }
                } else {
                    instructions
                }
                if case let .failed(message) = status {
                    Text(message).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                DisclosureGroup("Can’t find Developer options?") {
                    Text("Open Settings → About phone and tap Build number seven times. On some phones it’s under Software information. Then search Settings for Wireless debugging. Requires Android 11 or later.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if status == .ready && mode == .qr {
                        ProgressView().controlSize(.small)
                        Text("Looking for your phone…")
                        Text(expires, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                    } else if status == .working || status == .paired {
                        ProgressView().controlSize(.small)
                        Text(mode == .connect || status == .paired ? "Connecting over Wi-Fi…" : "Pairing…")
                    }
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    if mode == .qr {
                        if case .failed = status {
                            Button("New QR Code") { reset() }
                            Button("Use Pairing Code") { mode = .code }.keyboardShortcut(.defaultAction)
                        }
                    } else if status != .paired && status != .offline {
                        Button(mode == .code ? "Pair" : "Connect") {
                            target = nil
                            status = .working
                            attempt += 1
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(status == .working || WirelessADB.Endpoint(address) == nil ||
                                  (mode == .code && !WirelessADB.validCode(code)))
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 440)
        .task(id: connected == nil ? attempt : nil) {
            if connected == nil { await run() }
        }
        .onChange(of: connected) { previous, current in
            if let previous, current == nil, !existing.contains(previous.serial) {
                status = .failed("Wi-Fi disconnected. Check Wireless debugging, then choose Already Paired to reconnect.")
            }
        }
    }

    @ViewBuilder private var instructions: some View {
        if mode == .qr {
            if case .failed = status {
                EmptyView()
            } else if let image = qr.image {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. On Android, open **Settings → Developer options**.")
                    Text("2. Turn on **Wireless debugging**, then tap the **Wireless debugging** row to open it.")
                    Text("3. Tap **Pair device with QR code**. Use the scanner that opens to scan the code below.")
                    Text("The regular Camera app can’t pair your phone.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 168, height: 168)
                    .padding(12)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Wireless debugging QR code")
                Button("Scanned but still waiting? Use a six-digit code") { mode = .code }
                    .buttonStyle(.link)
            } else {
                Text("QR code unavailable. Choose Pairing Code instead.")
            }
        } else {
            Text("On Android, open **Settings → Developer options**. Turn on **Wireless debugging**, then tap the row to open it.")
                .fixedSize(horizontal: false, vertical: true)
            Text(mode == .code
                 ? "On your phone, tap Pair device with pairing code. Enter the IP address, port and six-digit code from that pop-up. This also works without automatic discovery."
                 : "Use the IP address and port on the main Wireless debugging screen. The pairing pop-up uses a different port.")
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, verticalSpacing: 10) {
                GridRow {
                    Text("IP address and port")
                    TextField("192.168.1.10:37123", text: $address)
                }
                if mode == .code {
                    GridRow {
                        Text("Pairing code")
                        SecureField("6 digits", text: $code)
                    }
                }
            }
            .disabled(status == .working)
        }
    }

    private func reset() {
        target = nil
        status = .ready
        qr = WirelessADB.QR()
        address = ""
        code = ""
        attempt += 1
    }

    private func run() async {
        guard status == .ready || status == .working else { return }
        guard phone.enabled, let path = ADB.path else {
            status = .failed("Enable Android phone and install Android Platform Tools first.")
            return
        }
        let adb = WirelessADB(path: path)
        do {
            if status == .ready {
                guard mode != .connect else { return }
                if mode == .code {
                    for _ in 0..<30 {
                        guard address.isEmpty else { return }
                        if let endpoint = try await adb.discover(name: nil) {
                            try Task.checkCancellation()
                            if address.isEmpty { address = endpoint.address }
                            return
                        }
                        try await Task.sleep(for: .seconds(1))
                    }
                    return
                }
                expires = Date().addingTimeInterval(45)
                let discovered = try await adb.waitForService(name: qr.name, type: "_adb-tls-pairing._tcp", until: expires)
                try Task.checkCancellation()
                guard let discovered else {
                    status = .failed("Couldn’t find your phone on Wi-Fi. Allow potato in System Settings → Privacy & Security → Local Network, or use a six-digit pairing code. If this Mac is already paired, choose Already Paired.")
                    return
                }
                address = discovered.address
                status = .working
            }
            guard let endpoint = WirelessADB.Endpoint(address) else { return }
            let guid: String?
            if mode == .connect {
                try await adb.connect(endpoint)
                guid = nil
            } else {
                guid = try await adb.pair(endpoint, password: mode == .qr ? qr.password : code)
                try Task.checkCancellation()
                code = ""
                status = .paired
            }
            try Task.checkCancellation()
            target = (endpoint, guid)
            try await Task.sleep(for: .seconds(2))
            if let guid, connected == nil {
                try? await adb.connectPairedDevice(guid: guid)
            }
            try await Task.sleep(for: .seconds(13))
            guard connected == nil else { return }
            status = mode == .connect
                ? .failed("Phone offline. Check Wireless debugging and try its current address.")
                : .offline
        } catch {
            guard !Task.isCancelled else { return }
            code = ""
            if let failure = error as? WirelessADB.Failure {
                status = .failed(message(for: failure))
            } else if status == .working {
                status = .failed("Couldn’t run Android Platform Tools. Check your adb installation.")
            } else if mode == .qr {
                status = .failed("Discovery unavailable. Choose Pairing Code to enter your phone’s address.")
            }
        }
    }

    private func message(for failure: WirelessADB.Failure) -> String {
        switch failure {
        case .unreachable:
            "This Mac couldn’t reach your phone. Check the IP address. Guest and office Wi-Fi may block connections between devices. Try a private network or USB."
        case .refused:
            mode == .connect
                ? "Connection refused. Check the current port on the main Wireless debugging screen."
                : "Pairing port closed. Reopen Pair device with pairing code and enter the new address and code, or scan a new QR code."
        case .denied:
            "Network access denied. Check System Settings → Privacy & Security → Local Network on your Mac."
        case .pairing:
            "Pairing failed. Check the current pairing address and code. If guest Wi-Fi blocks device connections, use a private network or USB."
        case .connection:
            "Couldn’t connect. Check the address on the main Wireless debugging screen and make sure this Mac is listed under Paired devices."
        }
    }
}

private extension WirelessADB.QR {
    var image: NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        guard let output = filter.outputImage,
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cg, size: output.extent.size)
    }
}
