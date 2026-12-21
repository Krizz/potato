import AVFoundation

/// Listens continuously and hands over one AAC clip per spoken command, cut at each pause like the Mac's microphone.
@MainActor
final class Recorder {
    enum Failure: LocalizedError {
        case denied, unavailable
        var errorDescription: String? {
            switch self {
            case .denied: "Allow microphone access for potato in Settings."
            case .unavailable: "The microphone is unavailable."
            }
        }
    }

    /// The level from 0 to 1, and whether the current clip has speech in it.
    var onLevel: ((Float, Bool) -> Void)?
    var onClip: ((Data) -> Void)?
    var onFailure: ((Error) -> Void)?

    // Two files so the next clip can start recording while the last one is read.
    private let files = ["a", "b"].map { FileManager.default.temporaryDirectory.appendingPathComponent("command-\($0).m4a") }
    private var file = 0
    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var clipStartedAt = Date()
    private var floor: Float?
    private var voiced = 0
    private var spoke = false
    private var quietSince: Date?

    var isRunning: Bool { recorder != nil }

    func start() async throws {
        guard recorder == nil else { return }
        guard await AVAudioApplication.requestRecordPermission() else { throw Failure.denied }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)
        floor = nil
        try record()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    /// Stops listening; what was said so far is sent unless `discard` is set.
    func stop(discard: Bool = false) {
        timer?.invalidate()
        timer = nil
        guard let recorder else { return }
        recorder.stop()
        self.recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if spoke, !discard, let clip = try? Data(contentsOf: recorder.url) { onClip?(clip) }
        spoke = false
    }

    private func record() throws {
        file = 1 - file
        let recorder = try AVAudioRecorder(url: files[file], settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ])
        recorder.isMeteringEnabled = true
        guard recorder.record(forDuration: 60) else { throw Failure.unavailable }
        self.recorder = recorder
        clipStartedAt = Date()
        voiced = 0
        spoke = false
        quietSince = nil
    }

    /// Ends the current clip and keeps listening for the next one.
    private func cut(send: Bool) {
        guard let recorder else { return }
        recorder.stop()
        do {
            try record()
        } catch {
            stop(discard: true)
            onFailure?(error)
        }
        if send, let clip = try? Data(contentsOf: recorder.url) { onClip?(clip) }
    }

    private func tick() {
        guard let recorder else { return }
        guard recorder.isRecording else { return cut(send: spoke) }
        recorder.updateMeters()
        let power = max(recorder.averagePower(forChannel: 0), -80)
        // The floor follows the quietest level and creeps up slowly, so steady background noise doesn't count as speech.
        let noise = min(floor.map { $0 + 0.02 } ?? power, power)
        floor = noise
        let now = Date()
        if power > max(noise + 12, -45) {
            voiced += 1
            // A few loud blocks in a row, so a click or a tap on the phone doesn't start a command.
            if voiced >= 3 { spoke = true }
            quietSince = nil
        } else {
            voiced = 0
            if spoke, quietSince == nil { quietSince = now }
        }
        onLevel?(min(max((power + 55) / 45, 0), 1), spoke)
        if let quietSince, now.timeIntervalSince(quietSince) > 1.1 {
            cut(send: true)
        } else if !spoke, now.timeIntervalSince(clipStartedAt) > 4 {
            // Keeps clips from starting with long silences.
            cut(send: false)
        }
    }
}
