import Foundation

enum OpenAIAPI {
    static let model = "gpt-6.3-astra"
    static let modelName = "GPT-6.3 Astra"

    enum Endpoint: String {
        case live = "wss://api.openai.com/v1/live/sessions"
        case models = "https://api.openai.com/v1/models"
        case responses = "https://api.openai.com/v1/responses"
    }

    static func validKey(_ key: String) -> Bool {
        key.hasPrefix("sk-") && !key.hasPrefix("sk-or-") && key.utf8.count > 12
            && key.utf8.allSatisfy { (33...126).contains($0) }
    }

    static func request(_ endpoint: Endpoint, key: String) -> URLRequest {
        var request = URLRequest(url: URL(string: endpoint.rawValue)!)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = endpoint == .models ? 12 : 60
        return request
    }

    static func failure(_ status: Int, body: String = "") -> ChatError {
        switch status {
        case 400:
            let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
            return rejection(json?["error"] as? [String: Any], message: "OpenAI rejected the request (HTTP 400)")
        case 401: return .api("OpenAI rejected this API key.")
        case 403: return .api("Check your OpenAI project’s model permissions.")
        case 404: return .api("The selected OpenAI model is unavailable for this project.")
        case 429: return .api("Check your OpenAI rate limits and API billing.")
        default: return .api("OpenAI returned HTTP \(status).")
        }
    }

    static func rejection(_ error: [String: Any]?, message: String = "OpenAI could not finish the request") -> ChatError {
        let fields = ["code", "param"].compactMap { error?[$0] as? String }.filter {
            $0.wholeMatch(of: #/[a-zA-Z0-9_.\[\]]{1,100}/#) != nil
        }
        return .api(fields.isEmpty ? "\(message)." : "\(message) — \(fields.joined(separator: ", ")).")
    }

    static func models(key: String, session: URLSession = .providerAPI) async throws -> Set<String> {
        let (data, response) = try await session.data(for: request(.models, key: key))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw failure(status) }
        struct Listing: Decodable {
            struct Model: Decodable { let id: String }
            let data: [Model]
        }
        return Set(try JSONDecoder().decode(Listing.self, from: data).data.map(\.id))
    }
}
