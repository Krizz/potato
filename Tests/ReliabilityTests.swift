import AVFoundation
import CoreGraphics
import XCTest
@testable import potato

@MainActor
final class MenuStatusTests: XCTestCase {
    func testStatusFitsInTwoWords() {
        XCTAssertEqual(AppDelegate.menuStatus("Idle"), "Idle")
        XCTAssertEqual(AppDelegate.menuStatus("All done"), "All done")
        XCTAssertEqual(AppDelegate.menuStatus("One two three four"), "One two…")
        XCTAssertEqual(AppDelegate.menuStatus("  Searching\nfor   results "), "Searching for…")
        XCTAssertEqual(AppDelegate.menuStatus(String(repeating: "a", count: 100)).count, 33)
    }
}

@MainActor
final class InputTests: XCTestCase {
    private var events: [CGEvent] = []

    override func setUp() async throws {
        events = []
        Input.deliver = { [unowned self] in self.events.append($0) }
    }

    override func tearDown() async throws {
        Input.deliver = { $0.post(tap: .cghidEventTap) }
    }

    func testCancelledTypingStopsBetweenChunks() async {
        let typing = Task { try await Input.type(String(repeating: "a", count: 160)) }  // 10 chunks of 16
        try? await Task.sleep(for: .milliseconds(12))
        typing.cancel()
        _ = await typing.result
        XCTAssertLessThan(events.filter { $0.type == .keyDown }.count, 10)
    }

    func testCancelledDragStillReleasesTheButton() async {
        let drag = Task { try await Input.drag(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 200)) }
        try? await Task.sleep(for: .milliseconds(60))
        drag.cancel()
        _ = await drag.result
        // Cancelled before or after the press: either way the button must not be left held.
        let presses = events.filter { $0.type == .leftMouseDown }.count
        XCTAssertLessThanOrEqual(presses, 1)
        XCTAssertEqual(events.filter { $0.type == .leftMouseUp }.count, presses)
        XCTAssertLessThan(events.filter { $0.type == .leftMouseDragged }.count, 12)
    }

    func testFinishedDragReleasesOnce() async throws {
        try await Input.drag(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 200))
        XCTAssertEqual(events.filter { $0.type == .leftMouseDragged }.count, 12)
        XCTAssertEqual(events.filter { $0.type == .leftMouseUp }.count, 1)
    }
}

@MainActor
final class ToolPermissionTests: XCTestCase {
    func testOptionalToolsAreOnlyAllowedWhenOffered() {
        let base = Tools.names(Tools.schema)
        XCTAssertTrue(base.contains("click"))
        XCTAssertFalse(base.contains("applescript"))
        XCTAssertFalse(base.contains("use_device"))
        XCTAssertTrue(Tools.names(Tools.schema + Tools.appleScriptSchema).contains("applescript"))
        XCTAssertTrue(Tools.names(Tools.schema + Tools.phoneSchema).contains("use_device"))
    }
}

@MainActor
final class DeadlineTests: XCTestCase {
    func testSlowValueIsAbandonedAtTheDeadline() async {
        let slow = Task { () -> Int in
            try? await Task.sleep(for: .milliseconds(1500))
            return 1
        }
        let start = ContinuousClock.now
        let value = await Agent.value(of: slow, by: .now + .milliseconds(300))
        XCTAssertNil(value)
        XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(600))
    }

    func testFastValueIsReturned() async {
        let fast = Task { 7 }
        let value = await Agent.value(of: fast, by: .now + .milliseconds(300))
        XCTAssertEqual(value, 7)
    }
}

/// Serves a canned Server-Sent Events body in place of OpenRouter.
final class StreamStub: URLProtocol {
    nonisolated(unsafe) static var body = ""

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StreamStub.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
final class StreamTests: XCTestCase {
    private func call(_ index: Int, _ name: String, _ arguments: String) -> String {
        let escaped = arguments.replacingOccurrences(of: "\"", with: "\\\"")
        return #"data: {"choices":[{"delta":{"tool_calls":[{"index":\#(index),"id":"c\#(index)","function":{"name":"\#(name)","arguments":"\#(escaped)"}}]}}]}"#
    }

    private func run(_ lines: [String]) async throws -> (Reply, [String]) {
        let session = StreamStub.session()
        defer { session.invalidateAndCancel() }
        StreamStub.body = lines.joined(separator: "\n\n") + "\n\n"
        var executed: [String] = []
        let reply = try await ChatClient(apiKey: "test", model: "test/model", fastMode: { false }, reasoning: "low")
            .complete(messages: [], tools: [], session: session) { call in
                executed.append(call.name)
                return "ok"
            }
        return (reply, executed)
    }

    func testCompleteStreamRunsItsCall() async throws {
        let (reply, executed) = try await run([
            call(0, "type", #"{"text":"hello"}"#),
            #"data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#,
            "data: [DONE]",
        ])
        XCTAssertEqual(executed, ["type"])
        XCTAssertEqual(reply.finishReason, "tool_calls")
    }

    func testStreamCutMidCallRunsNothing() async {
        do {
            _ = try await run([call(0, "type", #"{"text":"hel"#)])
            XCTFail("a cut-off stream must throw")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("cut off"))
        }
    }

    func testTokenLimitedLastCallIsNotRun() async {
        do {
            _ = try await run([
                call(0, "type", #"{"text":"hel"#),
                #"data: {"choices":[{"delta":{},"finish_reason":"length"}]}"#,
                "data: [DONE]",
            ])
            XCTFail("a token-capped last call must throw")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("cut off"))
        }
    }

    func testIncompleteArgumentsAreRefusedNotRun() async throws {
        let (reply, executed) = try await run([
            call(0, "type", #"{"text":"hel"#),
            call(1, "key", #"{"keys":"return"}"#),
            #"data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#,
            "data: [DONE]",
        ])
        XCTAssertEqual(executed, ["key"])
        XCTAssertTrue(reply.calls.first?.result.contains("incomplete") == true)
    }
}

final class SpeechGateTests: XCTestCase {
    func testPushToTalkKeepsFirstBufferAndResetsBetweenPresses() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        buffer.frameLength = 1024
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        samples.update(repeating: 0.5, count: 1024)
        let pipeline = try XCTUnwrap(VoicePipeline(from: format, manual: true, emit: { _ in
            XCTFail("Push-to-talk must bypass speech detection")
        }, level: { _ in }))
        pipeline.process(buffer)
        let first = pipeline.endManual()
        XCTAssertEqual(first.count, 1024)
        XCTAssertGreaterThan(first.first ?? 0, 0)
        pipeline.beginManual()
        samples.update(repeating: -0.5, count: 1024)
        pipeline.process(buffer)
        let second = pipeline.endManual()
        XCTAssertEqual(second.count, 1024)
        XCTAssertLessThan(second.first ?? 0, 0)
    }

    func testSpokenBurstBecomesOneClip() {
        var gate = SpeechGate()
        let quiet = [Int16](repeating: 0, count: SpeechGate.rate)
        let tone = (0..<SpeechGate.rate).map { Int16(sin(Double($0) * 0.2) * 6000) }
        let events = gate.feed(quiet + tone + quiet + quiet)
        XCTAssertEqual(events.count, 2)
        guard events.count == 2, case .started = events[0], case let .clip(clip) = events[1] else {
            return XCTFail("expected started, then a clip")
        }
        XCTAssertEqual(Double(clip.count) / Double(SpeechGate.rate), 1.2, accuracy: 0.15)
    }

    func testWavMatchesSampleBySampleEncoding() {
        let samples: [Int16] = [0, 1, -1, 32767, -32768, 1234, -4321]
        var expected = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { expected.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        expected.append(contentsOf: Array("RIFF".utf8)); append(36 + bytes)
        expected.append(contentsOf: Array("WAVE".utf8))
        expected.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(SpeechGate.rate)); append(UInt32(SpeechGate.rate * 2)); append(UInt16(2)); append(UInt16(16))
        expected.append(contentsOf: Array("data".utf8)); append(bytes)
        samples.forEach { append($0) }
        XCTAssertEqual(SpeechGate.wav(samples), expected)
        XCTAssertEqual(SpeechGate.samples(SpeechGate.wav(samples)), samples)
    }
}
