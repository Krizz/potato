import AVFoundation
import os

private let log = Logger(subsystem: "dev.overdive.Overdive", category: "assistant")

enum AssistantError: LocalizedError {
    case noAgent, request(String), audio(String)

    var errorDescription: String? {
        switch self {
        case .noAgent: "No ElevenLabs agent named “potato” in this account"
        case let .request(message): "ElevenLabs: \(message)"
        case let .audio(message): "Audio: \(message)"
        }
    }
}

@MainActor
final class VoiceAssistant {
    enum State { case idle, connecting, active }

    private(set) var state: State = .idle {
        didSet { if state != oldValue { onState(state) } }
    }
    var onState: (State) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }
    /// Loudness of whoever is speaking, 0–1, for the notch glow.
    var onLevel: (Float) -> Void = { _ in }
    var onToolCall: (_ name: String, _ parameters: [String: Any]) -> String = { _, _ in "unknown tool" }
    /// True while potato is working, so a quiet conversation isn't closed mid-task.
    var isBusy: () -> Bool = { false }

    private var socket: URLSessionWebSocketTask?
    private var live: OpenAILive?
    private var engine: AVAudioEngine?
    private var playbackEngine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var playbackFormat: AVAudioFormat?
    private var uplink: Uplink?
    private var playbackEnds = Date.distantPast
    private var receiveTask: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var lastActivity = Date()
    /// Bumped by every start and stop, so a connection attempt that finishes after a stop is dropped.
    private var attempt = 0
    private let idleLimit: TimeInterval = 45
    private static let agentIDKey = "elevenLabsAgentID"

    func start(provider: VoiceProvider, apiKey: String) async throws {
        guard state == .idle, provider != .off else { return }
        state = .connecting
        attempt += 1
        let mine = attempt
        do {
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw VoiceError.denied }
            guard mine == attempt else { return }
            let socket: URLSessionWebSocketTask
            let initial: [String: Any]
            if provider == .openAI {
                live = OpenAILive()
                socket = URLSession.providerAPI.webSocketTask(with: OpenAIAPI.request(.live, key: apiKey))
                initial = OpenAILive.start()
            } else {
                let url = try await signedURL(apiKey: apiKey)
                guard mine == attempt, state == .connecting else { return }
                socket = URLSession.providerAPI.webSocketTask(with: url)
                initial = ["type": "conversation_initiation_client_data"]
            }
            self.socket = socket
            socket.resume()
            send(initial)
            lastActivity = Date()
            receiveTask = Task { [weak self] in await self?.receive() }
            idleTask = Task { [weak self] in await self?.watchIdle() }
        } catch {
            guard mine == attempt else { return }
            stop()
            throw error
        }
    }

    func stop() {
        attempt += 1
        receiveTask?.cancel()
        idleTask?.cancel()
        if let socket, live != nil, state == .active {
            socket.send(.string(#"{"type":"session.close"}"#)) { _ in
                socket.cancel(with: .normalClosure, reason: nil)
            }
        } else {
            socket?.cancel(with: .normalClosure, reason: nil)
        }
        live = nil
        socket = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        player?.stop()
        playbackEngine?.stop()
        engine = nil
        playbackEngine = nil
        player = nil
        uplink = nil
        playbackEnds = .distantPast
        state = .idle
    }

    func notify(_ text: String) {
        guard state == .active else { return }
        lastActivity = Date()
        send(live == nil ? ["type": "user_message", "text": text] : OpenAILive.commentary(text))
    }

    // MARK: Session

    private func signedURL(apiKey: String) async throws -> URL {
        for attempt in 0..<2 {
            let agentID = try await Self.agentID(apiKey: apiKey, refresh: attempt > 0)
            var components = URLComponents(string: "https://api.elevenlabs.io/v1/convai/conversation/get-signed-url")!
            components.queryItems = [URLQueryItem(name: "agent_id", value: agentID)]
            let (json, status) = try await Self.get(components.url!, apiKey: apiKey)
            if status == 404, attempt == 0 { continue }
            guard status == 200, let link = json["signed_url"] as? String, let url = URL(string: link), url.scheme == "wss" else {
                throw AssistantError.request(Self.message(json, status))
            }
            return url
        }
        throw AssistantError.noAgent
    }

    /// Found by name, so the same build works on any Mac signed in to the same ElevenLabs account.
    static func agentID(apiKey: String, refresh: Bool) async throws -> String {
        if !refresh, let cached = UserDefaults.standard.string(forKey: Self.agentIDKey) { return cached }
        var components = URLComponents(string: "https://api.elevenlabs.io/v1/convai/agents")!
        for name in ["potato", "Overdive"] {
            components.queryItems = [URLQueryItem(name: "search", value: name), URLQueryItem(name: "page_size", value: "30")]
            let (json, status) = try await Self.get(components.url!, apiKey: apiKey)
            guard status == 200 else { throw AssistantError.request(Self.message(json, status)) }
            let agents = json["agents"] as? [[String: Any]] ?? []
            guard let match = agents.first(where: { ($0["name"] as? String)?.lowercased() == name.lowercased() }),
                  let id = match["agent_id"] as? String else { continue }
            try Task.checkCancellation()
            UserDefaults.standard.set(id, forKey: Self.agentIDKey)
            return id
        }
        throw AssistantError.noAgent
    }

    private static func get(_ url: URL, apiKey: String) async throws -> ([String: Any], Int) {
        var request = URLRequest(url: url)
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.providerAPI.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return (json, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private static func message(_ json: [String: Any], _ status: Int) -> String {
        if let detail = json["detail"] as? [String: Any], let text = detail["message"] as? String { return text }
        if let detail = json["detail"] as? String { return detail }
        return "HTTP \(status)"
    }

    private func send(_ object: [String: Any]) {
        guard let socket, let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return }
        socket.send(.string(text)) { error in
            if let error { log.error("send failed: \(error.localizedDescription, privacy: .public)") }
        }
    }

    private func receive() async {
        while let socket, !Task.isCancelled {
            do {
                let message = try await socket.receive()
                guard !Task.isCancelled, self.socket === socket else { return }
                switch message {
                case let .string(text): handle(text)
                case let .data(data): handle(String(decoding: data, as: UTF8.self))
                @unknown default: break
                }
            } catch {
                if !Task.isCancelled, self.socket === socket {
                    log.info("session closed: \(error.localizedDescription, privacy: .public)")
                    if live != nil { onError("OpenAI voice disconnected. Check your connection and Live API access.") }
                    stop()
                }
                return
            }
        }
    }

    private func handle(_ text: String) {
        guard let event = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let type = event["type"] as? String else { return }
        if let live {
            switch type {
            case "session.started" where state == .connecting:
                beginAudio(input: Double(OpenAILive.rate), output: Double(OpenAILive.rate))
            case "session.output_audio.delta" where state == .active:
                if let chunk = event["delta"] as? String { play(chunk) }
            case "session.input_transcript.delta", "session.output_transcript.delta":
                lastActivity = Date()
            case "response.event" where state == .active:
                guard let nested = event["event"] as? [String: Any] else { return }
                if nested["type"] as? String == "response.failed" {
                    onError("OpenAI voice couldn’t process the task. Check your project’s model access and billing.")
                } else if let result = live.toolResult(nested, execute: onToolCall) {
                    lastActivity = Date()
                    send(result)
                    send(["type": "response.create", "event_id": UUID().uuidString])
                }
            case "error":
                stop()
                onError("OpenAI voice couldn’t continue. Check Live and Astra access and API billing.")
            case "session.closed":
                stop()
            default: break
            }
            return
        }
        switch type {
        case "conversation_initiation_metadata" where state == .connecting:
            let metadata = event["conversation_initiation_metadata_event"] as? [String: Any] ?? [:]
            let input = Self.rate(metadata["user_input_audio_format"] as? String) ?? 16_000
            let output = Self.rate(metadata["agent_output_audio_format"] as? String) ?? 16_000
            log.info("session started, input \(input) Hz, output \(output) Hz")
            beginAudio(input: input, output: output)
        case "audio":
            if let audio = event["audio_event"] as? [String: Any], let chunk = audio["audio_base_64"] as? String {
                play(chunk)
            }
        case "interruption":
            // The user talked over the agent: drop what is still queued.
            player?.stop()
            player?.play()
            playbackEnds = Date()
            uplink?.mute(until: playbackEnds)
        case "ping":
            let ping = event["ping_event"] as? [String: Any] ?? [:]
            send(["type": "pong", "event_id": ping["event_id"] ?? 0])
        case "client_tool_call" where state == .active:
            guard let call = event["client_tool_call"] as? [String: Any],
                  let name = call["tool_name"] as? String, let id = call["tool_call_id"] as? String else { return }
            lastActivity = Date()
            let result = onToolCall(name, call["parameters"] as? [String: Any] ?? [:])
            log.content("tool \(name) →", result)
            send(["type": "client_tool_result", "tool_call_id": id, "result": result, "is_error": false])
        case "user_transcript":
            lastActivity = Date()
            let said = (event["user_transcription_event"] as? [String: Any])?["user_transcript"] as? String ?? ""
            log.content("user:", said)
        case "agent_response":
            lastActivity = Date()
            let said = (event["agent_response_event"] as? [String: Any])?["agent_response"] as? String ?? ""
            log.content("agent:", said)
        default:
            break
        }
    }

    /// "pcm_16000" → 16000. Other encodings (μ-law) are telephony-only and not used here.
    private static func rate(_ format: String?) -> Double? {
        guard let format, format.hasPrefix("pcm_"), let value = Double(format.dropFirst(4)) else { return nil }
        return value
    }

    private func watchIdle() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            if state == .connecting, Date().timeIntervalSince(lastActivity) > 15 {
                stop()
                onError("The voice assistant timed out while connecting.")
                return
            }
            guard state == .active, !isBusy() else { continue }
            if Date().timeIntervalSince(lastActivity) > idleLimit {
                log.info("closing idle session")
                stop()
                return
            }
        }
    }

    // MARK: Audio

    private func beginAudio(input: Double, output: Double) {
        do {
            try startAudio(inputRate: input, outputRate: output)
            lastActivity = Date()
            state = .active
        } catch {
            stop()
            onError(error.localizedDescription)
        }
    }

    /// Separate engines for recording and playback. One engine doing both must merge the built-in mic and
    /// speakers into an aggregate device, which fails on some Macs (-10875) — and so does voice processing.
    /// Without echo cancellation the microphone is muted while the agent speaks.
    private func startAudio(inputRate: Double, outputRate: Double) throws {
        let capture = AVAudioEngine()
        let input = capture.inputNode
        let micFormat = input.outputFormat(forBus: 0)
        log.info("microphone \(micFormat.description, privacy: .public)")
        guard micFormat.sampleRate > 0, let socket else { throw AssistantError.audio("no microphone input") }
        guard let uplink = Uplink(from: micFormat, rate: inputRate, socket: socket, openAI: live != nil, level: { [weak self] level in
            Task { @MainActor in self?.onLevel(level) }
        }) else { throw AssistantError.audio("can't convert microphone audio") }

        let playback = AVAudioEngine()
        let player = AVAudioPlayerNode()
        playback.attach(player)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: outputRate, channels: 1, interleaved: false) else {
            throw AssistantError.audio("bad output format")
        }
        playback.connect(player, to: playback.mainMixerNode, format: format)

        input.installTap(onBus: 0, bufferSize: 1024, format: micFormat) { buffer, _ in uplink.process(buffer) }
        capture.prepare()
        playback.prepare()
        do {
            try capture.start()
            try playback.start()
        } catch {
            input.removeTap(onBus: 0)
            capture.stop()
            playback.stop()
            throw error
        }
        player.play()
        self.engine = capture
        self.playbackEngine = playback
        self.player = player
        self.uplink = uplink
        playbackFormat = format
    }

    private func play(_ base64: String) {
        guard let data = Data(base64Encoded: base64), let player, let format = playbackFormat else { return }
        let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        guard !samples.isEmpty, let buffer = SpeechGate.buffer(samples, rate: format.sampleRate) else { return }
        player.scheduleBuffer(buffer)
        let now = Date()
        playbackEnds = max(playbackEnds, now) + Double(samples.count) / format.sampleRate
        let rms = SpeechGate.rms(samples)
        if live != nil, rms < Uplink.floor { return }
        // Without echo cancellation the mic would hear this; keep it muted until the speech plus a short tail is over.
        uplink?.mute(until: playbackEnds + 0.25)
        lastActivity = now
        onLevel(SpeechGate.loudness(rms: rms, floor: Uplink.floor))
    }
}

/// Converts microphone buffers to 16-bit mono at the assistant's sample rate.
private final class Uplink: @unchecked Sendable {
    private let lock = NSLock()
    private let converter: MonoConverter
    private let socket: URLSessionWebSocketTask
    private let openAI: Bool
    private let chunk: Int
    private let level: @Sendable (Float) -> Void
    private var pending: [Int16] = []
    private var mutedUntil = Date.distantPast
    /// A fixed quiet-room level for the glow; the assistant has no speech gate tracking the real one.
    static let floor: Float = 100

    func mute(until date: Date) {
        lock.withLock { mutedUntil = date }
    }

    init?(from source: AVAudioFormat, rate: Double, socket: URLSessionWebSocketTask, openAI: Bool,
          level: @escaping @Sendable (Float) -> Void) {
        guard let converter = MonoConverter(from: source, rate: rate) else { return nil }
        self.converter = converter
        self.socket = socket
        self.openAI = openAI
        self.chunk = Int(rate / (openAI ? 25 : 10))
        self.level = level
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        let (chunks, loudness): ([Data], Float) = lock.withLock {
            var samples = converter.convert(buffer)
            guard !samples.isEmpty else { return ([], 0) }
            if Date() < mutedUntil {
                // Silence keeps the stream steady while the agent's own voice would otherwise leak in.
                samples = [Int16](repeating: 0, count: samples.count)
            }
            pending += samples
            var chunks: [Data] = []
            while pending.count >= chunk {
                chunks.append(pending.prefix(chunk).withUnsafeBufferPointer { Data(buffer: $0) })
                pending.removeFirst(chunk)
            }
            return (chunks, SpeechGate.loudness(rms: SpeechGate.rms(samples), floor: Self.floor))
        }
        level(loudness)
        for data in chunks {
            let audio = data.base64EncodedString()
            let message = openAI ? #"{"type":"session.input_audio.append","audio":"\#(audio)"}"#
                : #"{"user_audio_chunk":"\#(audio)"}"#
            socket.send(.string(message)) { _ in }
        }
    }
}
