import AppKit
import AVFoundation
import CoreImage.CIFilterBuiltins
import CryptoKit
import os
import SwiftUI

private let log = Logger(subsystem: "dev.overdive.Overdive", category: "remote")

/// Lets paired phones run tasks through the relay; see `RemoteWire` for why the relay can't read or forge them.
@MainActor
final class Remote {
    static let tools: Set = ["run_task", "run_audio", "task_status", "stop_task"]

    /// Handles a tool call from a phone; `run_audio` carries the command as base64 AAC in `audio`.
    var onTool: ((String, [String: Any]) -> String)?
    /// While a phone listens: its microphone level and whether it hears speech; nil level when it stops.
    var onHearing: ((Float?, Bool) -> Void)?
    var state: () -> [String: Any] = { [:] }
    private(set) var phones = 0

    private(set) var relay: URL?
    private(set) var pairing: RemotePairing?
    private var loop: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var seen: [Data: Date] = [:]
    private var wakeObserver: Any?

    init() {
        relay = UserDefaults.standard.string(forKey: "iphoneRelay").flatMap(RemotePairing.relayURL)
        if let relay, let saved = Keychain.read(Keychain.remote).flatMap(RemotePairing.parse), saved.relay == relay {
            pairing = saved
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.connect() }
        }
    }

    func setRelay(_ url: URL?) -> Bool {
        guard url != relay else { return true }
        if pairing != nil, !unpair() { return false }
        relay = url
        UserDefaults.standard.set(url?.absoluteString, forKey: "iphoneRelay")
        return true
    }

    func pair() -> Bool {
        guard let relay else { return false }
        let fresh = RemotePairing(relay: relay, key: SymmetricKey(size: .bits256))
        guard Keychain.save(fresh.link.absoluteString, service: Keychain.remote) else { return false }
        pairing = fresh
        connect()
        return true
    }

    func unpair() -> Bool {
        guard Keychain.save("", service: Keychain.remote) else { return false }
        pairing = nil
        connect()
        return true
    }

    func connect() {
        loop?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        phones = 0
        guard let pairing else { return }
        let url = pairing.socket(role: "mac")
        loop = Task { [weak self] in
            var delay = 1.0
            while !Task.isCancelled, let self {
                let started = Date()
                await self.session(url)
                if Date().timeIntervalSince(started) > 30 { delay = 1 }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 60)
            }
        }
    }

    func publish() {
        guard phones > 0 else { return }
        send(state())
    }

    /// The menu's status without its symbols; the phone's ring already shows that a command was heard.
    static func status(_ line: String) -> String {
        if line == "🎙 Heard you" { return "" }
        guard let first = line.unicodeScalars.first, !CharacterSet.alphanumerics.contains(first) else { return line }
        return line.drop { !$0.isLetter && !$0.isNumber }.trimmingCharacters(in: .whitespaces)
    }

    /// Phones send AAC to keep uploads small on mobile data; the model takes WAV.
    static func wav(fromAudio data: Data) -> Data? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        guard (try? data.write(to: url)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: url) }
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil,
              let converter = MonoConverter(from: file.processingFormat, rate: Double(SpeechGate.rate)) else { return nil }
        let samples = converter.convert(buffer)
        return samples.isEmpty ? nil : SpeechGate.wav(samples)
    }

    private func session(_ url: URL) async {
        let socket = URLSession.shared.webSocketTask(with: url)
        self.socket = socket
        socket.resume()
        // A sleeping Mac or a changed network leaves a dead socket that receive() would wait on forever.
        let pinger = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                socket.sendPing { error in if error != nil { socket.cancel() } }
            }
        }
        defer {
            pinger.cancel()
            if self.socket === socket { phones = 0 }
        }
        while !Task.isCancelled, let message = try? await socket.receive(), self.socket === socket {
            receive(message)
        }
        socket.cancel()
    }

    private func receive(_ message: URLSessionWebSocketTask.Message) {
        switch message {
        case let .string(text):
            guard let presence = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let count = presence["phones"] as? Int else { return }
            let joined = count > phones
            phones = count
            if joined { publish() }
        case let .data(frame):
            guard let pairing, let request = RemoteWire.open(frame, key: pairing.key, from: "phone") else {
                return log.error("dropped a remote frame that failed to authenticate")
            }
            let now = Date()
            seen = seen.filter { now.timeIntervalSince($0.value) < RemoteWire.window * 2 }
            let nonce = Data(frame.prefix(12))
            guard seen[nonce] == nil else { return log.error("dropped a replayed remote frame") }
            seen[nonce] = now
            guard let tool = request["tool"] as? String else { return }
            if tool == "hearing" {
                onHearing?((request["level"] as? Double).map(Float.init), request["speaking"] as? Bool ?? false)
                return
            }
            guard Self.tools.contains(tool) else { return }
            log.info("remote \(tool, privacy: .public)")
            let reply = onTool?(tool, request) ?? "potato is not available"
            send(["re": request["id"] ?? "", "reply": reply])
            publish()
        @unknown default:
            break
        }
    }

    private func send(_ message: [String: Any]) {
        guard let pairing, let socket, let frame = RemoteWire.seal(message, key: pairing.key, from: "mac") else { return }
        socket.send(.data(frame)) { error in
            if let error { log.debug("remote send failed: \(error.localizedDescription, privacy: .public)") }
        }
    }
}

@MainActor
final class RemotePairingWindow {
    private var window: NSWindow?

    func close() {
        window?.close()
        window = nil
    }

    func show(_ link: URL) {
        let content = NSHostingController(rootView: RemotePairingView(link: link))
        if let window {
            window.contentViewController = content
        } else {
            let window = NSWindow(contentViewController: content)
            window.styleMask = [.titled, .closable]
            window.title = "Pair iPhone"
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }
}

private struct RemotePairingView: View {
    let link: URL

    var body: some View {
        VStack(spacing: 14) {
            Text("Scan with the potato iPhone app")
                .font(.headline)
            if let image = qr {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 220, height: 220)
                    .accessibilityLabel("Pairing QR code")
            }
            Text("Or scan it with the Camera app to use the web page. Anyone with this code can run tasks on this Mac, so don’t share it. Unpair in the menu to revoke it.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(width: 340)
    }

    private var qr: NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cg, size: output.extent.size)
    }
}
