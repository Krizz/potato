import Foundation
import os

private let log = Logger(subsystem: "dev.overdive.Overdive", category: "model")

struct ToolCall {
    var id: String
    var name: String
    var arguments: String
}

struct Reply {
    var text = ""
    var calls: [(call: ToolCall, result: String)] = []
    var finishReason: String?
    var responseItems: [[String: Any]]?
    var citations: [URL] = []

    mutating func addCitations(_ annotations: Any?) {
        for item in annotations as? [[String: Any]] ?? [] where item["type"] as? String == "url_citation" {
            let source = item["url_citation"] as? [String: Any] ?? item
            if let text = source["url"] as? String, let url = URL(string: text), !citations.contains(url) {
                citations.append(url)
            }
        }
    }
}

enum ChatError: LocalizedError {
    case http(Int, String)
    case api(String)

    var errorDescription: String? {
        switch self {
        case let .http(status, body): "OpenRouter HTTP \(status): \(body.prefix(300))"
        case let .api(message): message
        }
    }
}

/// Streams a chat completion and runs each tool call as soon as the stream finishes it,
/// so the first action starts while the model is still writing the rest.
@MainActor
struct ChatClient {
    let apiKey: String
    let model: String
    let fastMode: () -> Bool
    let reasoning: String
    var direct: Bool = false
    var webSearch = true

    /// Opens the TLS/HTTP connection ahead of the first real request; the session reuses it.
    private static var lastWarmUp: [Bool: ContinuousClock.Instant] = [:]

    static func warmUp(apiKey: String, direct: Bool) {
        if let last = lastWarmUp[direct], ContinuousClock.now - last < .seconds(30) { return }
        lastWarmUp[direct] = .now
        var request = direct ? OpenAIAPI.request(.models, key: apiKey)
            : URLRequest(url: URL(string: "https://openrouter.ai/api/v1/key")!)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 5
        URLSession.providerAPI.dataTask(with: request).resume()
    }

    /// OpenAI models have a priority-tier endpoint (2× price); elsewhere, prefer the highest-throughput provider.
    private var routing: [String: Any]? {
        guard fastMode() else { return nil }
        return model.hasPrefix("openai/") ? ["only": ["openai/fast"], "allow_fallbacks": false] : ["sort": "throughput"]
    }

    func makeRequest(messages: [[String: Any]], tools: [[String: Any]]) async throws -> URLRequest {
        var request = direct ? OpenAIAPI.request(.responses, key: apiKey)
            : URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!)
        request.httpMethod = "POST"
        if !direct {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            // OpenRouter keep-alives reset this idle timeout while the model thinks.
            request.timeoutInterval = 20
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "model": model,
            "parallel_tool_calls": true,
            "stream": true,
        ]
        if reasoning == "none" {
            body["reasoning"] = ["enabled": false]
        } else {
            body["reasoning"] = ["effort": reasoning]
        }
        var available = direct ? try tools.map(OpenAIResponses.tool) : tools
        if webSearch {
            available.append(["type": direct ? "web_search" : "openrouter:web_search"])
        }
        body["tools"] = available
        if direct {
            body["input"] = try messages.map(OpenAIResponses.input)
            body["store"] = false
            body["service_tier"] = fastMode() ? "fast" : "default"
            body["include"] = ["reasoning.encrypted_content"]
            body["max_output_tokens"] = 4096
        } else {
            body["messages"] = messages
            body["max_tokens"] = 4096
            body["usage"] = ["include": true]
            if let routing { body["provider"] = routing }
        }
        // Serialising a request with a base64 screenshot is too slow to do on the main thread.
        request.httpBody = try await Task.detached { try JSONSerialization.data(withJSONObject: body) }.value
        return request
    }

    func complete(
        messages: [[String: Any]],
        tools: [[String: Any]],
        session: URLSession = .providerAPI,
        execute: (ToolCall) async -> String
    ) async throws -> Reply {
        let request = try await makeRequest(messages: messages, tools: tools)
        try Task.checkCancellation()
        let started = ContinuousClock.now
        func elapsed() -> String { "\((ContinuousClock.now - started).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 2))))" }
        log.info("request \(model, privacy: .public) fast=\(fastMode()) reasoning=\(reasoning, privacy: .public), \(request.httpBody?.count ?? 0) bytes")

        let (bytes, response) = try await session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        log.info("HTTP \(status) after \(elapsed(), privacy: .public)")
        guard status == 200 else {
            var body = ""
            for try await line in bytes.lines {
                body += line
                if body.count > 2000 { break }
            }
            if direct { throw OpenAIAPI.failure(status, body: body) }
            throw ChatError.http(status, body)
        }
        if direct {
            let reply = try await OpenAIResponses.read(bytes, execute: execute) {
                log.info("first output at \(elapsed(), privacy: .public)")
            }
            log.info("response completed at \(elapsed(), privacy: .public)")
            return reply
        }

        var reply = Reply()
        var building: (index: Int, call: ToolCall)?
        var sawOutput = false
        var finished = false

        func finalize(_ pending: (index: Int, call: ToolCall)) async {
            var call = pending.call
            if call.id.isEmpty { call.id = "call_\(pending.index)_\(UUID().uuidString.prefix(8))" }
            if call.arguments.isEmpty { call.arguments = "{}" }
            // Half-streamed arguments would act on a truncated value, e.g. type part of a message.
            guard (try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8))) is [String: Any] else {
                reply.calls.append((call, "error: the arguments were incomplete, so nothing was done"))
                return
            }
            log.content("tool \(call.name) at \(elapsed()):", call.arguments)
            reply.calls.append((call, await execute(call)))
        }

        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" {
                finished = true
                break
            }
            guard let chunk = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { continue }
            if let error = chunk["error"] as? [String: Any] {
                throw ChatError.api(error["message"] as? String ?? "\(error)")
            }
            if let usage = chunk["usage"] as? [String: Any] {
                let reasoning = (usage["completion_tokens_details"] as? [String: Any])?["reasoning_tokens"] as? Int ?? 0
                let cached = (usage["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
                log.info("usage prompt=\(usage["prompt_tokens"] as? Int ?? 0) cached=\(cached) completion=\(usage["completion_tokens"] as? Int ?? 0) reasoning=\(reasoning) cost=\(usage["cost"] as? Double ?? 0) total \(elapsed(), privacy: .public)")
            }
            guard let choice = (chunk["choices"] as? [[String: Any]])?.first else { continue }
            if let reason = choice["finish_reason"] as? String {
                finished = true
                reply.finishReason = reason
                log.info("finish \(reason, privacy: .public) at \(elapsed(), privacy: .public)")
            }
            guard let delta = choice["delta"] as? [String: Any] else { continue }
            if !sawOutput, delta["content"] is String || delta["tool_calls"] != nil {
                sawOutput = true
                log.info("first output at \(elapsed(), privacy: .public)")
            }
            if let text = delta["content"] as? String { reply.text += text }
            reply.addCitations(delta["annotations"])

            for item in delta["tool_calls"] as? [[String: Any]] ?? [] {
                let index = item["index"] as? Int ?? 0
                let id = item["id"] as? String ?? ""
                // Some providers reuse index 0 for every parallel call and only change the id.
                if let current = building, current.index != index || (!id.isEmpty && !current.call.id.isEmpty && id != current.call.id) {
                    building = nil
                    await finalize(current)
                }
                var call = building?.call ?? ToolCall(id: "", name: "", arguments: "")
                if !id.isEmpty { call.id = id }
                if let function = item["function"] as? [String: Any] {
                    if let name = function["name"] as? String, !name.isEmpty, call.name.isEmpty { call.name = name }
                    if let arguments = function["arguments"] as? String { call.arguments += arguments }
                }
                building = (index, call)
            }
        }
        if let current = building {
            // The last call is only complete once the stream says so; a dropped or token-capped stream may have cut it.
            guard finished, reply.finishReason != "length" else {
                throw ChatError.api("the response was cut off before its last action")
            }
            await finalize(current)
        }
        return reply
    }
}
