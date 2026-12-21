import AppKit
import XCTest
@testable import potato

@MainActor
final class VoiceAssistantTests: XCTestCase {
    func testAssistantNeedsTwoConsecutiveIdleTaps() {
        let key = RightOption()
        let gap = NSEvent.doubleClickInterval / 2
        func tap(_ time: TimeInterval, idle: Bool = true) -> RightOption.Gesture {
            key.gesture(held: 0.06, releasedAt: time, allowDoubleTap: idle)
        }
        XCTAssertEqual(tap(1), .tap)
        XCTAssertEqual(tap(1 + gap), .doubleTap)
        XCTAssertEqual(tap(1 + 2 * gap), .tap)
        XCTAssertEqual(tap(1 + 5 * gap), .tap)
        XCTAssertEqual(tap(1 + 6 * gap, idle: false), .tap)
        XCTAssertEqual(tap(1 + 7 * gap), .tap)
        XCTAssertEqual(key.gesture(held: 0.3, releasedAt: 1 + 8 * gap, allowDoubleTap: true), .hold)
        XCTAssertEqual(tap(1 + 9 * gap), .tap)
    }

    func testRestoringModelAndVoiceChecksPresenceWithoutReadingSecrets() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(VoiceProvider.elevenLabs.rawValue, forKey: "voiceProvider")
        var reads: [String] = []
        let settings = ModelConnection(defaults: defaults, hasKey: { $0 != Keychain.openAI }, readKey: {
            reads.append($0)
            return "test"
        })
        XCTAssertEqual(settings.voiceProvider, .elevenLabs)
        XCTAssertTrue(settings.hasAPIKey)
        settings.provider = .openAI
        XCTAssertFalse(settings.hasAPIKey)
        XCTAssertTrue(reads.isEmpty)
        XCTAssertEqual(settings.voiceKey, "test")
        XCTAssertEqual(reads, [Keychain.elevenLabs])
    }

    func testVoiceIsOptInAndIndependentOfComputerControl() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = [Keychain.openAI: "openai", Keychain.elevenLabs: "eleven", Keychain.apiKey: "router"]
        func connection() -> ModelConnection {
            ModelConnection(defaults: defaults, hasKey: { keys[$0] != nil }, readKey: { keys[$0] })
        }
        let settings = connection()
        XCTAssertEqual(settings.voiceProvider, .off)
        XCTAssertNil(settings.voiceKey)
        settings.selectVoice(.openAI)
        XCTAssertEqual(settings.apiKey, "router")
        XCTAssertEqual(settings.voiceKey, "openai")
        XCTAssertEqual(connection().voiceProvider, .openAI)
        settings.provider = .openAI
        XCTAssertEqual(settings.apiKey, settings.voiceKey)
        settings.selectVoice(.elevenLabs)
        XCTAssertEqual(settings.apiKey, "openai")
        XCTAssertEqual(settings.voiceKey, "eleven")
        settings.selectVoice(.off)
        XCTAssertEqual(connection().voiceProvider, .off)
        XCTAssertEqual(settings.apiKey, "openai")
    }

    func testMissingKeyStaysOffUntilSavedAndForgetStopsVoice() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var keys = [String: String]()
        let settings = ModelConnection(defaults: defaults, hasKey: { keys[$0] != nil }, readKey: { keys[$0] })
        var changes = 0
        settings.onVoiceChange = { changes += 1 }
        settings.selectVoice(.openAI)
        XCTAssertEqual(settings.pendingVoice, .openAI)
        XCTAssertEqual(settings.voiceProvider, .off)
        keys[Keychain.openAI] = "shared"
        settings.keyChanged(for: .openAI)
        XCTAssertNil(settings.pendingVoice)
        XCTAssertEqual(settings.voiceProvider, .openAI)
        XCTAssertEqual(changes, 1)
        keys[Keychain.openAI] = nil
        settings.keyChanged(for: .openAI)
        XCTAssertEqual(changes, 2)
        XCTAssertEqual(settings.voiceChoice, .off)
        XCTAssertNil(settings.voiceKey)
    }

    func testLiveHandshakeAndToolDispatch() throws {
        let request = OpenAIAPI.request(.live, key: "test")
        XCTAssertEqual(request.url?.absoluteString, "wss://api.openai.com/v1/live/sessions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test")
        let handshake = OpenAILive.start()
        XCTAssertTrue(JSONSerialization.isValidJSONObject(handshake))
        let session = try XCTUnwrap(handshake["session"] as? OpenAILive.Event)
        XCTAssertEqual(session["model"] as? String, "gpt-live-1.2")
        let delegation = try XCTUnwrap(session["delegation"] as? OpenAILive.Event)
        let backend = try XCTUnwrap(delegation["responses"] as? OpenAILive.Event)
        XCTAssertEqual(backend["parallel_tool_calls"] as? Bool, false)
        let live = OpenAILive()
        let event: OpenAILive.Event = ["type": "response.output_item.done", "item": [
            "type": "function_call", "name": "run_task", "call_id": "one", "arguments": #"{"task":"Find flights"}"#
        ]]
        let result = try XCTUnwrap(live.toolResult(event) { name, args in
            XCTAssertEqual(name, "run_task")
            XCTAssertEqual(args["task"] as? String, "Find flights")
            return "Started"
        })
        XCTAssertEqual(result["type"] as? String, "response.item.create")
        XCTAssertEqual((result["item"] as? [String: String])?["call_id"], "one")
        XCTAssertNil(live.toolResult(event) { _, _ in XCTFail("Duplicate"); return "" })
        XCTAssertTrue(JSONSerialization.isValidJSONObject(OpenAILive.commentary("Finished")))
    }

    func testLiveRejectsMalformedIncompleteAndUnknownCalls() {
        let live = OpenAILive()
        for (name, args, status) in [("run_task", "{", "completed"), ("run_task", "{}", "completed"),
                                     ("stop_task", "{}", "incomplete"), ("shell", "{}", "completed")] {
            let event: OpenAILive.Event = ["type": "response.output_item.done", "item": [
                "type": "function_call", "name": name, "status": status, "call_id": UUID().uuidString, "arguments": args
            ]]
            XCTAssertNotNil(live.toolResult(event) { _, _ in XCTFail("Invalid dispatch"); return "" })
        }
    }
}
