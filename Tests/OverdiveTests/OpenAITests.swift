import AppKit
import XCTest
@testable import potato

@MainActor
final class OpenAITests: XCTestCase {
    func testSwitchingConnectionsKeepsSettingsSeparate() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("vendor/model", forKey: "model")
        let connection = ModelConnection(defaults: defaults)
        XCTAssertEqual(connection.provider, .openRouter)
        var changes = 0
        connection.onProviderChange = { changes += 1 }
        connection.provider = .openAI
        XCTAssertEqual(connection.openRouterModel, .astra)
        connection.openRouterModel = .neon
        XCTAssertEqual(connection.reasoning, "low")
        XCTAssertEqual(connection.reasoningLevels, ["low", "medium", "high", "xhigh", "max"])
        connection.reasoning = "xhigh"
        let restored = ModelConnection(defaults: defaults)
        XCTAssertEqual(restored.provider, .openAI)
        XCTAssertEqual(restored.reasoning, "xhigh")
        XCTAssertEqual(restored.openRouterModel, .neon)
        XCTAssertEqual(defaults.string(forKey: "model"), "google/gemini-4-neon")
        restored.provider = .openRouter
        XCTAssertEqual(restored.reasoning, "low")
        XCTAssertEqual(ModelConnection(defaults: defaults).provider, .openRouter)
        XCTAssertEqual(changes, 1)
        XCTAssertNotEqual(Keychain.openAI, Keychain.apiKey)
        XCTAssertNotEqual(Keychain.openAI, Keychain.elevenLabs)
    }

    func testSwitchingOpenRouterModelsKeepsSavedReasoning() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let connection = ModelConnection(defaults: defaults)
        connection.openRouterModel = .ember
        connection.reasoning = "max"
        XCTAssertEqual(connection.reasoning, "max")
        connection.openRouterModel = .carbon
        XCTAssertEqual(connection.reasoningLevels, ["low", "medium", "high"])
        XCTAssertEqual(connection.reasoning, "low")
        connection.openRouterModel = .mimo
        XCTAssertTrue(connection.reasoningLevels.isEmpty)
        XCTAssertEqual(connection.reasoning, "none")
        connection.openRouterModel = .ember
        XCTAssertEqual(connection.reasoning, "max")
    }

    func testKeyValidationAndModelDiscovery() async throws {
        for value in ["", "sk-or-v1-unrelated", "sk-proj-this has spaces", "sk-proj-example\nheader"] {
            XCTAssertFalse(OpenAIAPI.validKey(value))
        }
        let key = "sk-proj-test-credential"
        XCTAssertTrue(OpenAIAPI.validKey(key))
        for endpoint in [OpenAIAPI.Endpoint.models, .responses] {
            let request = OpenAIAPI.request(endpoint, key: key)
            XCTAssertEqual(request.url?.host, "api.openai.com")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(key)")
            XCTAssertNil(request.url?.query)
        }
        let session = StreamStub.session()
        defer { session.invalidateAndCancel() }
        StreamStub.body = #"{"data":[{"id":"gpt-6.3-astra"}]}"#
        let available = try await OpenAIAPI.models(key: key, session: session)
        XCTAssertEqual(available, [OpenAIAPI.model])
    }

    func testDirectModelRequestUsesOpenAIWithNoRouterOptions() async throws {
        let client = ChatClient(apiKey: "private-token", model: OpenAIAPI.model, fastMode: { false }, reasoning: "low", direct: true)
        let request = try await client.makeRequest(messages: [
            ["role": "system", "content": "Help"],
            ["role": "user", "content": [
                ["type": "text", "text": "test"],
                ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,abc"]]
            ]]
        ], tools: Tools.schema)
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/responses")
        let data = try XCTUnwrap(request.httpBody)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private-token"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, OpenAIAPI.model)
        XCTAssertEqual(json["service_tier"] as? String, "default")
        XCTAssertEqual((json["reasoning"] as? [String: String])?["effort"], "low")
        let input = try XCTUnwrap(json["input"] as? [[String: Any]])
        XCTAssertEqual(input.first?["role"] as? String, "system")
        XCTAssertEqual(input.last?["content"] as? [[String: String]], [
            ["type": "input_text", "text": "test"],
            ["type": "input_image", "image_url": "data:image/jpeg;base64,abc"]
        ])
        XCTAssertEqual(json["include"] as? [String], ["reasoning.encrypted_content"])
        XCTAssertEqual(json["store"] as? Bool, false)
        XCTAssertEqual(json["stream"] as? Bool, true)
        let tools = try XCTUnwrap(json["tools"] as? [[String: Any]])
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }), Tools.names(Tools.schema))
        XCTAssertTrue(tools.dropLast().allSatisfy { $0["function"] == nil && $0["strict"] as? Bool == false })
        XCTAssertEqual(tools.last as? [String: String], ["type": "web_search"])
        for key in ["usage", "reasoning_effort", "provider", "max_tokens", "messages", "stream_options", "max_completion_tokens"] {
            XCTAssertNil(json[key])
        }
    }

    func testSpokenCommandsAndAnswersUseNativeAudio() async throws {
        let wav = SpeechGate.wav([1, 2, 3])
        let content = Agent.audioContent(wav, instructions: "Task")
        let answer = Agent.answerContent(.audio(wav))
        let messages: [[String: Any]] = [["role": "user", "content": content], ["role": "user", "content": answer]]
        let request = try await direct.makeRequest(messages: messages, tools: Tools.schema)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let input = try XCTUnwrap(json["input"] as? [[String: Any]])
        XCTAssertEqual(input.count, 2)
        for item in input {
            let parts = try XCTUnwrap(item["content"] as? [[String: String]])
            XCTAssertEqual(parts.last, ["type": "input_audio", "audio_url": "data:audio/wav;base64,\(wav.base64EncodedString())"])
        }
        XCTAssertEqual(ModelConnection.OpenRouterModel.allCases.map(\.rawValue), [
            "openai/gpt-6.3-astra", "google/gemini-helium", "google/gemini-4-neon",
            "google/gemini-4-carbon", "xiaomi/mimo-v2.6-pro-ultraspeed", "meta/muse-ember-1.1"
        ])
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let connection = ModelConnection(defaults: defaults)
        for choice in ModelConnection.OpenRouterModel.allCases {
            connection.openRouterModel = choice
            let router = ChatClient(apiKey: "test", model: choice.rawValue, fastMode: { false }, reasoning: connection.reasoning)
            let request = try await router.makeRequest(messages: messages, tools: Tools.schema)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            XCTAssertEqual(json["model"] as? String, choice.rawValue)
            if choice == .mimo {
                XCTAssertEqual(json["reasoning"] as? [String: Bool], ["enabled": false])
            } else {
                XCTAssertEqual(json["reasoning"] as? [String: String], ["effort": "low"])
            }
            let items = try XCTUnwrap(json["messages"] as? [[String: Any]])
            let tools = try XCTUnwrap(json["tools"] as? [[String: Any]])
            XCTAssertEqual(tools.last as? [String: String], ["type": "openrouter:web_search"])
            XCTAssertEqual(items.count, 2)
            for item in items {
                let parts = try XCTUnwrap(item["content"] as? [[String: Any]])
                XCTAssertEqual(parts.last?["input_audio"] as? [String: String], ["data": wav.base64EncodedString(), "format": "wav"])
            }
        }
    }

    func testWebSearchDefaultsOnAndCanBeDisabledForBothProviders() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let connection = ModelConnection(defaults: defaults)
        XCTAssertTrue(connection.webSearch)
        connection.webSearch = false
        let restored = ModelConnection(defaults: defaults)
        for direct in [true, false] {
            let client = ChatClient(apiKey: "test", model: "test", fastMode: { false }, reasoning: "low",
                                    direct: direct, webSearch: restored.webSearch)
            let request = try await client.makeRequest(messages: [], tools: Tools.schema)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            let tools = try XCTUnwrap(json["tools"] as? [[String: Any]])
            XCTAssertEqual(tools.count, Tools.schema.count)
            XCTAssertTrue(tools.allSatisfy { $0["type"] as? String == "function" })
        }
    }

    func testFastModeOnlyFollowsTheOpenAITraySetting() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "fast")
        let connection = ModelConnection(defaults: defaults)
        connection.provider = .openAI
        let client = ChatClient(apiKey: "test", model: OpenAIAPI.model,
                                fastMode: { connection.openAIFast }, reasoning: "low", direct: true)
        for expected in ["default", "fast", "default"] {
            let request = try await client.makeRequest(messages: [["role": "user", "content": "test"]], tools: Tools.schema)
            XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/responses")
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            XCTAssertEqual(json["service_tier"] as? String, expected)
            XCTAssertNil(json["provider"])
            XCTAssertEqual(ModelConnection(defaults: defaults).openAIFast, expected == "fast")
            XCTAssertTrue(defaults.bool(forKey: "fast"))
            if expected == "fast" { connection.openAIFast = false }
            else { connection.openAIFast = true }
        }
    }

    private let direct = ChatClient(apiKey: "test", model: "gpt-6.3-astra", fastMode: { false }, reasoning: "low", direct: true)

    private func stream(_ events: [String], execute: (ToolCall) -> String) async throws -> Reply {
        let session = StreamStub.session()
        defer { session.invalidateAndCancel() }
        StreamStub.body = events.map { "data: \($0)\n\n" }.joined()
        return try await direct.complete(messages: [["role": "user", "content": "test"]], tools: Tools.schema,
                                         session: session) { execute($0) }
    }

    func testResponsesExecutesOnceAndReplaysToolsWithReasoning() async throws {
        let call = #"{"type":"function_call","status":"completed","id":"fc_1","call_id":"call_2","name":"click","arguments":"{\"x\":10,\"y\":20}"}"#
        let thinking = #"{"type":"reasoning","id":"rs_1","summary":[],"encrypted_content":"opaque"}"#
        var calls = 0
        let reply = try await stream([
            #"{"type":"response.output_item.done","item":\#(call)}"#,
            #"{"type":"response.completed","response":{"output":[\#(thinking),\#(call)]}}"#
        ]) { tool in
            calls += 1
            XCTAssertEqual(tool.name, "click")
            XCTAssertEqual(tool.id, "call_2")
            XCTAssertEqual(tool.arguments, #"{"x":10,"y":20}"#)
            return "clicked"
        }
        XCTAssertEqual(calls, 1)
        var history = try XCTUnwrap(reply.responseItems)
        let result = try XCTUnwrap(reply.calls.first)
        history.append(["role": "tool", "tool_call_id": result.call.id, "content": result.result])
        let next = try await direct.makeRequest(messages: history, tools: Tools.schema)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(next.httpBody)) as? [String: Any])
        let input = try XCTUnwrap(json["input"] as? [[String: Any]])
        XCTAssertEqual(input.compactMap { $0["type"] as? String }, ["reasoning", "function_call", "function_call_output"])
        XCTAssertEqual(input.first?["encrypted_content"] as? String, "opaque")
        XCTAssertEqual(input.last?["call_id"] as? String, "call_2")
        XCTAssertEqual(input.last?["output"] as? String, "clicked")
    }

    func testResponsesReadsFinalTextOnce() async throws {
        let reply = try await stream([
            #"{"type":"response.output_text.delta","delta":"Done"}"#,
            #"{"type":"response.completed","response":{"output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Done"}]}]}}"#
        ]) { _ in XCTFail("Unexpected tool"); return "" }
        XCTAssertEqual(reply.text, "Done")
    }

    func testHostedSearchReturnsSourcesWithoutLocalActions() async throws {
        let reply = try await stream([
            #"{"type":"response.output_item.done","item":{"type":"web_search_call","status":"completed"}}"#,
            #"{"type":"response.completed","response":{"output":[{"type":"web_search_call","status":"completed"},{"type":"message","content":[{"type":"output_text","text":"News","annotations":[{"type":"url_citation","url":"https://example.org/news"}]}]}]}}"#
        ]) { _ in XCTFail("Hosted search dispatched locally"); return "" }
        let url = try XCTUnwrap(URL(string: "https://example.org/news"))
        XCTAssertEqual(reply.citations, [url])
        XCTAssertEqual(reply.text, "News")

        let session = StreamStub.session()
        defer { session.invalidateAndCancel() }
        StreamStub.body = """
        data: {"choices":[{"delta":{"content":"News"}}]}

        data: {"choices":[{"delta":{"annotations":[{"type":"url_citation","url_citation":{"url":"https://example.org/news"}}]},"finish_reason":"stop"}]}

        data: [DONE]

        """
        let router = ChatClient(apiKey: "test", model: "test", fastMode: { false }, reasoning: "low")
        let routed = try await router.complete(messages: [], tools: Tools.schema, session: session) { _ in
            XCTFail("Hosted search dispatched locally"); return ""
        }
        XCTAssertEqual(routed.citations, [url])
        XCTAssertEqual(routed.text, "News")
    }

    func testInlineCitationsDeduplicateAndOnlyLinkWebURLs() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/news"))
        let other = try XCTUnwrap(URL(string: "https://example.com"))
        let question = Question(text: "News [source](https://example.org/news) [unsafe](file:///tmp/test)",
                                image: nil, options: [], citations: [url, other])
        let text = question.linkedText(font: .systemFont(ofSize: 14))
        var links: [URL] = []
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { link, _, _ in
            if let url = link as? URL { links.append(url) }
        }
        XCTAssertEqual(links, [url, other])
        XCTAssertTrue(text.string.contains("example.org"))
    }

    func testResponsesRejectsInterruptedOrMalformedCalls() async {
        for event in [
            #"{"type":"response.function_call_arguments.delta","delta":"{\"x\":"}"#,
            #"{"type":"response.output_item.done","item":{"type":"function_call","name":"click","call_id":"a","arguments":"{"}}"#,
            #"{"type":"response.output_item.done","item":{"type":"function_call","status":"incomplete","call_id":"b","name":"click","arguments":"{}"}}"#,
            #"{"type":"response.incomplete"}"#,
            #"{"type":"response.failed","response":{"error":{"code":"server_error"}}}"#
        ] {
            do {
                _ = try await stream([event]) { _ in XCTFail("Incomplete call"); return "" }
                XCTFail("Expected failure")
            } catch {
                XCTAssertTrue(error is ChatError)
            }
        }
    }

    func testBadRequestOnlyShowsCodeAndParameter() {
        let error = OpenAIAPI.failure(400, body: #"{"error":{"code":"invalid_value","param":"tools[0].name","message":"secret"}}"#)
        XCTAssertTrue(error.localizedDescription.contains("invalid_value"))
        XCTAssertTrue(error.localizedDescription.contains("tools[0].name"))
        XCTAssertFalse(error.localizedDescription.contains("secret"))
    }
}
