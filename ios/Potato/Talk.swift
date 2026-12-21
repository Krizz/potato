import Foundation
import Observation
import Security
import UIKit

@MainActor
@Observable
final class Talk {
    static let shared = Talk()

    enum Phase { case pairing, idle, listening }

    var phase = Phase.idle
    var level: Float = 0
    var speaking = false
    var macOnline = false
    var note = ""
    var status = ""
    var question: String?
    var options: [String] = []
    var running = false
    /// From sending a command until the Mac reports it running, so the ring doesn't go quiet in between.
    var sentAt = Date.distantPast
    var isWorking: Bool { running || Date().timeIntervalSince(sentAt) < 3 }

    @ObservationIgnored private let relay = Relay()
    @ObservationIgnored private let recorder = Recorder()
    @ObservationIgnored private var pairing = Pairing.load()
    /// Held until the Mac is online, so commands spoken while the socket is still connecting aren't lost.
    @ObservationIgnored private var pending: [(at: Date, message: [String: Any])] = []
    @ObservationIgnored private var levelSentAt = Date.distantPast
    @ObservationIgnored private var sentSpeaking = false
    @ObservationIgnored private var startedAt = Date.distantPast
    @ObservationIgnored private var noteClear: Task<Void, Never>?

    private init() {
        relay.onPresence = { [weak self] online in
            self?.macOnline = online
            if online { self?.flush() }
        }
        relay.onMessage = { [weak self] in self?.received($0) }
        recorder.onLevel = { [weak self] level, speaking in self?.heard(level, speaking: speaking) }
        recorder.onClip = { [weak self] in self?.queue(["tool": "run_audio", "audio": $0.base64EncodedString()]) }
        recorder.onFailure = { [weak self] in self?.failed($0) }
    }

    /// Opening the app, from the Action button or the Home Screen, starts listening.
    func activate() {
        guard let pairing else { return phase = .pairing }
        relay.connect(pairing)
        start()
    }

    func deactivate() {
        stop()
        relay.disconnect()
        macOnline = false
    }

    func pair(_ link: String) {
        guard phase == .pairing, let pairing = RemotePairing.parse(link), Pairing.save(pairing) else { return }
        self.pairing = pairing
        phase = .idle
        activate()
    }

    func unpair() {
        deactivate()
        Pairing.save(nil)
        pairing = nil
        pending.removeAll()
        phase = .pairing
    }

    func toggle() {
        if phase == .listening { stop() } else { start() }
    }

    /// The press that opened the app also runs the shortcut, and must not stop what the launch just started.
    func toggleFromShortcut() {
        if phase == .listening, Date().timeIntervalSince(startedAt) > 1 { stop() } else { start() }
    }

    func start() {
        guard pairing != nil, phase == .idle else { return }
        phase = .listening
        startedAt = Date()
        note = ""
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            do {
                try await recorder.start()
                heard(0, speaking: false)
            } catch {
                failed(error)
            }
        }
    }

    /// Stops listening; anything already said is sent.
    func stop() { finish(discard: false) }

    /// Stops listening and drops what is being said.
    func cancel() { finish(discard: true) }

    func answer(_ option: String) {
        queue(["tool": "run_task", "task": option])
    }

    func stopTask() {
        _ = relay.send(["tool": "stop_task"])
    }

    private func finish(discard: Bool) {
        guard phase == .listening else { return }
        recorder.stop(discard: discard)
        ended()
        if macOnline { _ = relay.send(["tool": "hearing"]) }
    }

    private func failed(_ error: Error) {
        recorder.stop(discard: true)
        ended()
        note = error.localizedDescription
    }

    private func ended() {
        phase = .idle
        level = 0
        speaking = false
        sentSpeaking = false
        levelSentAt = .distantPast
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Ten updates a second while speech is heard drive the Mac's glow; one a second otherwise keeps its microphone muted.
    private func heard(_ level: Float, speaking: Bool) {
        self.level = level
        self.speaking = speaking
        let now = Date()
        guard macOnline, speaking != sentSpeaking || now.timeIntervalSince(levelSentAt) >= (speaking ? 0.1 : 1) else { return }
        levelSentAt = now
        sentSpeaking = speaking
        _ = relay.send(["tool": "hearing", "level": Double(level), "speaking": speaking])
    }

    private func queue(_ message: [String: Any]) {
        pending.append((Date(), message))
        flush()
    }

    private func flush() {
        // A command that waited this long for the Mac is probably no longer wanted.
        pending.removeAll { Date().timeIntervalSince($0.at) > 30 }
        guard !pending.isEmpty else { return }
        guard macOnline else { return note = "Waiting for your Mac…" }
        while let next = pending.first, relay.send(next.message) {
            pending.removeFirst()
            sentAt = Date()
        }
        if pending.isEmpty { note = "" }
    }

    private func show(_ text: String) {
        note = text
        noteClear?.cancel()
        noteClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, self?.note == text else { return }
            self?.note = ""
        }
    }

    private func received(_ message: [String: Any]) {
        if let reply = message["reply"] as? String, !reply.isEmpty { show(reply) }
        if let status = message["status"] as? String {
            self.status = status
            running = message["running"] as? Bool ?? false
            if running { sentAt = .distantPast }
            question = message["question"] as? String
            options = question == nil ? [] : message["options"] as? [String] ?? []
        }
    }
}

/// The relay and pairing key stay together in the device Keychain.
enum Pairing {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "dev.overdive.potato.pairing",
    ]

    static func load() -> RemotePairing? {
        var query = query
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return RemotePairing.parse(String(decoding: data, as: UTF8.self))
    }

    @discardableResult
    static func save(_ pairing: RemotePairing?) -> Bool {
        SecItemDelete(query as CFDictionary)
        guard let pairing else { return true }
        var item = query
        item[kSecValueData as String] = Data(pairing.link.absoluteString.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
