import Foundation

@MainActor
final class PhoneMotion {
    private let process = Process()
    private let output = Pipe()
    private var lastUpdate: ContinuousClock.Instant?
    private(set) var unsupported = false

    // Encoded output is only a motion signal. The final still supplies the exact pixels and orientation.
    init(path: String, serial: String) throws {
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["-s", serial, "exec-out", "screenrecord", "--output-format=h264",
                             "--size", "192x320", "--bit-rate", "300000", "--time-limit", "2", "-"]
        process.standardError = FileHandle.nullDevice
        process.standardOutput = output
        try process.run()
        let decoder = FrameDetector()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let bytes = handle.availableData
            if bytes.isEmpty { handle.readabilityHandler = nil }
            let time = ContinuousClock.now
            let hasFrame = decoder.feed(bytes)
            let ended = bytes.isEmpty
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if hasFrame { self.lastUpdate = time }
                if ended, self.lastUpdate == nil { self.unsupported = true }
            }
        }
    }

    // The serial pipe reader can split an Annex B start code across callbacks.
    final class FrameDetector: @unchecked Sendable {
        private var prefix = UInt32.max

        func feed(_ data: Data) -> Bool {
            var found = false
            for byte in data {
                if prefix & 0x00ff_ffff == 1 {
                    let type = byte & 31
                    if type == 1 || type == 5 { found = true }
                }
                prefix = (prefix << 8) | UInt32(byte)
            }
            return found
        }
    }

    func wait(after action: ContinuousClock.Instant, limit: Duration) async throws {
        try await Self.wait(after: action, limit: limit) { self.lastUpdate }
    }

    static func settled(after action: ContinuousClock.Instant, frame: ContinuousClock.Instant?,
                        event: ContinuousClock.Instant?, now: ContinuousClock.Instant) -> Bool {
        if let event, event >= action {
            return now - max(frame ?? event, event) >= .milliseconds(50)
        }
        guard let frame, frame >= action else { return false }
        return now - frame >= .milliseconds(90)
    }

    static func wait(after action: ContinuousClock.Instant, limit: Duration, controls: PhoneControls? = nil,
                     lastUpdate: () -> ContinuousClock.Instant?) async throws {
        let deadline = action + limit
        while ContinuousClock.now < deadline {
            let event = controls?.current == nil ? nil : controls?.changedAt
            if settled(after: action, frame: lastUpdate(), event: event, now: .now) { break }
            try await Task.sleep(until: min(deadline, .now + .milliseconds(16)))
        }
    }

    func stop() {
        output.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
    }
}
