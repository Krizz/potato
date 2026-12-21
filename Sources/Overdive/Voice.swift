import AVFoundation
import os

private let log = Logger(subsystem: "dev.overdive.Overdive", category: "voice")

enum VoiceError: LocalizedError {
    case denied, noInput
    var errorDescription: String? {
        switch self {
        case .denied: "Microphone permission denied"
        case .noInput: "No microphone input available"
        }
    }
}

/// Energy-based speech detector on 16 kHz mono, modelled on DeskDive's VoiceGate:
/// an adaptive noise floor, two loud 20 ms blocks to start, 800 ms of quiet to end.
struct SpeechGate {
    enum Event { case started, clip([Int16]), discarded }

    static let rate = 16_000
    private static let block = rate / 50
    private static let preRoll = 4 * block
    /// A quiet room on a MacBook mic sits around 50–150; a higher minimum demanded raised voices.
    private static let minFloor: Float = 80
    private static let maxFloor: Float = 512
    private static let silence = rate * 8 / 10
    private static let minSpeech = rate / 10
    private static let maxSamples = rate * 30
    private static let keptTail = rate / 5

    private var floor = minFloor
    private var previousLoud = false
    private var preRoll: [Int16] = []
    private var carry: [Int16] = []
    private var speech: [Int16]?
    private var quiet = 0
    private var voiced = 0

    /// Loudness of a chunk relative to the room, 0 (background) to 1 (about 24 dB above it), on a log scale like hearing.
    func loudness(_ samples: [Int16]) -> Float {
        samples.isEmpty ? 0 : Self.loudness(rms: Self.rms(samples), floor: floor)
    }

    static func loudness(rms: Float, floor: Float) -> Float {
        min(max(log2(max(rms, 1) / max(floor, 1)) / 4, 0), 1)
    }

    mutating func feed(_ input: [Int16]) -> [Event] {
        carry += input
        var events: [Event] = []
        var start = 0
        while carry.count - start >= Self.block {
            if let event = process(carry[start..<start + Self.block]) { events.append(event) }
            start += Self.block
        }
        carry.removeFirst(start)
        return events
    }

    private mutating func process(_ block: ArraySlice<Int16>) -> Event? {
        let level = Self.rms(block)
        guard speech != nil else {
            let loud = level >= 3 * floor
            if loud && previousLoud {
                speech = preRoll + block
                preRoll = []
                previousLoud = false
                quiet = 0
                voiced = 2 * Self.block
                return .started
            }
            previousLoud = loud
            if !loud || level <= Self.maxFloor {
                // Rise slowly: quick rises let soft speech that just missed the threshold push it even higher.
                let alpha: Float = level > floor ? 0.08 : 0.05
                floor = min(max(floor + alpha * (level - floor), Self.minFloor), Self.maxFloor)
            }
            preRoll += block
            if preRoll.count > Self.preRoll { preRoll.removeFirst(preRoll.count - Self.preRoll) }
            return nil
        }

        // Appended in place; copying the growing clip every 20 ms made long utterances quadratic.
        speech?.append(contentsOf: block)
        if level >= 2 * floor {
            quiet = 0
            voiced += block.count
        } else {
            quiet += block.count
        }
        guard let samples = speech, quiet >= Self.silence || samples.count >= Self.maxSamples else { return nil }
        speech = nil
        let trailing = max(0, min(quiet, samples.count) - Self.keptTail)
        quiet = 0
        let clip = Array(samples.dropLast(trailing))
        return voiced >= Self.minSpeech ? .clip(clip) : .discarded
    }

    static func rms<Samples: Collection<Int16>>(_ block: Samples) -> Float {
        let sum = block.reduce(Float(0)) { $0 + Float($1) * Float($1) }
        return (sum / Float(block.count)).squareRoot()
    }

    static func buffer(_ samples: [Int16], rate: Double) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for (index, sample) in samples.enumerated() { channel[index] = Float(sample) / 32768 }
        return buffer
    }

    /// The 16-bit samples of a clip made by `wav(_:)`.
    static func samples(_ wav: Data) -> [Int16] {
        wav.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    }

    /// Joins clips made by `wav(_:)` with a short gap, so several utterances reach the model as one.
    static func join(_ clips: [Data]) -> Data {
        guard clips.count > 1 else { return clips.first ?? wav([]) }
        var samples: [Int16] = []
        for (index, clip) in clips.enumerated() where clip.count > 44 {
            if index > 0 { samples += [Int16](repeating: 0, count: rate * 3 / 10) }
            samples += Self.samples(clip)
        }
        return wav(samples)
    }

    static func wav(_ samples: [Int16]) -> Data {
        var data = Data(capacity: 44 + samples.count * 2)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); append(36 + bytes)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(bytes)
        // WAV is little-endian, as are all Macs, so the samples can be copied as they are.
        samples.withUnsafeBufferPointer { data.append(Data(buffer: $0)) }
        return data
    }
}

/// Not thread-safe; callers serialise access.
final class MonoConverter {
    private let converter: AVAudioConverter
    private let target: AVAudioFormat

    init?(from source: AVAudioFormat, rate: Double) {
        guard let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: source, to: target) else { return nil }
        converter.downmix = true
        self.target = target
        self.converter = converter
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return [] }
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let channel = output.int16ChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}

/// Runs on the audio thread.
final class VoicePipeline: @unchecked Sendable {
    private let lock = NSLock()
    private let converter: MonoConverter
    private var gate = SpeechGate()
    /// Non-nil while push-to-talk records; the speech gate is bypassed meanwhile.
    private var manual: [Int16]?
    private let emit: @Sendable (SpeechGate.Event) -> Void
    private let level: @Sendable (Float) -> Void

    init?(
        from source: AVAudioFormat,
        manual: Bool,
        emit: @escaping @Sendable (SpeechGate.Event) -> Void,
        level: @escaping @Sendable (Float) -> Void
    ) {
        guard let converter = MonoConverter(from: source, rate: Double(SpeechGate.rate)) else { return nil }
        self.manual = manual ? [] : nil
        self.converter = converter
        self.emit = emit
        self.level = level
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        let (events, loudness): ([SpeechGate.Event], Float) = lock.withLock {
            let samples = converter.convert(buffer)
            guard !samples.isEmpty else { return ([], 0) }
            let loudness = gate.loudness(samples)
            if manual != nil {
                manual? += samples
                return ([], loudness)
            }
            return (gate.feed(samples), loudness)
        }
        level(loudness)
        events.forEach(emit)
    }

    func beginManual() {
        lock.withLock { manual = [] }
    }

    func endManual() -> [Int16] {
        lock.withLock {
            guard let samples = manual else { return [] }
            manual = nil
            gate = SpeechGate()
            return samples
        }
    }
}

/// Listens continuously and hands each spoken clip over as a 16 kHz mono WAV.
@MainActor
final class Voice {
    var onSpeechStart: () -> Void = {}
    var onClip: (Data) -> Void = { _ in }
    var onDiscard: () -> Void = {}
    /// Voice loudness, 0–1, about 47 times a second.
    var onLevel: (Float) -> Void = { _ in }
    private(set) var isRunning = false
    private(set) var generation = 0

    private let engine = AVAudioEngine()
    private var pipeline: VoicePipeline?
    private var configurationObserver: NSObjectProtocol?

    func start(manual: Bool = false) async throws {
        let session = generation
        if !isRunning, AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw VoiceError.denied }
        }
        guard session == generation, !Task.isCancelled else { return }
        if isRunning {
            if manual { pipeline?.beginManual() }
            return
        }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw VoiceError.noInput }
        let pipeline = VoicePipeline(from: format, manual: manual, emit: { [weak self] event in
            Task { @MainActor in
                guard let self, self.generation == session else { return }
                self.handle(event)
            }
        }, level: { [weak self] loudness in
            Task { @MainActor in self?.onLevel(loudness) }
        })
        guard let pipeline else { throw VoiceError.noInput }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            pipeline.process(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.pipeline = pipeline
        log.info("listening, input \(format.description, privacy: .public)")
        isRunning = true
        // Switching microphones, AirPods connecting or sleep stop the engine without an error; start it again.
        if configurationObserver == nil {
            configurationObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in await self?.restart() }
            }
        }
    }

    /// The recording as a WAV, or nil if it's too short to hold a word.
    func endManual() -> Data? {
        guard let samples = pipeline?.endManual(), samples.count >= SpeechGate.rate / 4 else { return nil }
        return SpeechGate.wav(samples)
    }

    private func restart() async {
        guard isRunning else { return }
        log.info("audio input changed; restarting")
        stop()
        do {
            try await start()
        } catch {
            log.error("restart failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func stop() {
        generation += 1
        guard isRunning else { return }
        isRunning = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        pipeline = nil
    }

    private func handle(_ event: SpeechGate.Event) {
        guard isRunning else { return }
        switch event {
        case .started:
            log.info("speech started")
            onSpeechStart()
        case let .clip(samples):
            log.info("speech clip \(Double(samples.count) / Double(SpeechGate.rate), format: .fixed(precision: 2)) s")
            onClip(SpeechGate.wav(samples))
        case .discarded:
            log.info("speech too short, discarded")
            onDiscard()
        }
    }
}
