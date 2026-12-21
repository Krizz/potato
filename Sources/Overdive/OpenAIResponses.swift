import Foundation

enum OpenAIResponses {
    typealias Item = [String: Any]

    static func input(_ message: Item) throws -> Item {
        switch message["role"] as? String {
        case "tool":
            guard let id = message["tool_call_id"] as? String, let result = message["content"] as? String else {
                throw ChatError.api("Missing a tool result for OpenAI.")
            }
            return ["type": "function_call_output", "call_id": id, "output": result]
        case "user":
            guard let parts = message["content"] as? [Item] else { return message }
            let content = try parts.map { part -> Item in
                if let text = part["text"] as? String {
                    return ["type": "input_text", "text": text]
                }
                if let image = part["image_url"] as? Item, let url = image["url"] as? String {
                    return ["type": "input_image", "image_url": url]
                }
                if let audio = part["input_audio"] as? Item, audio["format"] as? String == "wav",
                   let data = audio["data"] as? String, !data.isEmpty {
                    return ["type": "input_audio", "audio_url": "data:audio/wav;base64,\(data)"]
                }
                throw ChatError.api("Unsupported input for OpenAI.")
            }
            return ["role": "user", "content": content]
        default:
            return message
        }
    }

    static func tool(_ schema: Item) throws -> Item {
        guard var function = schema["function"] as? Item else { throw ChatError.api("Invalid tool definition.") }
        function["type"] = "function"
        function["strict"] = false
        return function
    }

    @MainActor
    static func read(_ bytes: URLSession.AsyncBytes, execute: (ToolCall) async -> String,
                     firstOutput: () -> Void) async throws -> Reply {
        var reply = Reply()
        var sawOutput = false
        var dispatched = Set<String>()
        let incomplete = ChatError.api("OpenAI stopped before finishing the response.")

        func dispatch(_ item: Item) async throws {
            guard item["type"] as? String == "function_call" else { return }
            guard item["status"] == nil || item["status"] as? String == "completed",
                  let id = item["call_id"] as? String, !id.isEmpty,
                  let name = item["name"] as? String, !name.isEmpty,
                  let arguments = item["arguments"] as? String,
                  (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) is Item else { throw incomplete }
            guard dispatched.insert(id).inserted else { return }
            try Task.checkCancellation()
            let call = ToolCall(id: id, name: name, arguments: arguments)
            reply.calls.append((call, await execute(call)))
        }

        for try await line in bytes.lines where line.hasPrefix("data:") {
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let event = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? Item else { throw incomplete }
            let response = event["response"] as? Item
            let type = event["type"] as? String
            if !sawOutput, type == "response.output_text.delta" || type == "response.function_call_arguments.delta"
                || type == "response.output_item.done" || type == "response.completed" {
                sawOutput = true
                firstOutput()
            }
            switch type {
            case "response.output_item.done":
                if let item = event["item"] as? Item { try await dispatch(item) }
            case "response.completed":
                guard let output = response?["output"] as? [Item] else { throw incomplete }
                reply.responseItems = output
                for item in output {
                    try await dispatch(item)
                    if item["type"] as? String == "message", let content = item["content"] as? [Item] {
                        for part in content {
                            reply.text += (part["text"] as? String) ?? (part["refusal"] as? String) ?? ""
                            reply.addCitations(part["annotations"])
                        }
                    }
                }
                return reply
            case "response.failed", "error":
                throw OpenAIAPI.rejection(response?["error"] as? Item ?? event["error"] as? Item ?? event)
            case "response.incomplete", "response.cancelled":
                throw incomplete
            default:
                continue
            }
        }
        throw incomplete
    }
}
