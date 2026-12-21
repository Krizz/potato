import AppKit
import CryptoKit
import Network

/// "Sign in with OpenRouter" (OAuth PKCE): the browser approves, OpenRouter redirects to a one-shot listener on
/// localhost with a code, and the code plus a secret that never left this Mac is exchanged for an API key.
@MainActor
final class OpenRouterSignIn {
    enum SignInError: LocalizedError {
        case listener, mismatch, exchange(String)

        var errorDescription: String? {
            switch self {
            case .listener: "Couldn't start the sign-in listener."
            case .mismatch: "The sign-in reply didn't match this request; try again."
            case let .exchange(reason): "OpenRouter didn't issue a key: \(reason)"
            }
        }
    }

    private var listener: NWListener?
    private var timeout: Task<Void, Never>?

    func signIn() async throws -> String {
        cancel()
        let verifier = Self.randomToken()
        let state = Self.randomToken()
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let code = try await waitForCode(state: state) { port in
            var components = URLComponents(string: "https://openrouter.ai/auth")!
            components.queryItems = [
                URLQueryItem(name: "callback_url", value: "http://localhost:\(port)/callback"),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
                URLQueryItem(name: "key_label", value: "potato"),
                URLQueryItem(name: "state", value: state),
            ]
            NSWorkspace.shared.open(components.url!)
        }
        return try await exchange(code: code, verifier: verifier)
    }

    func cancel() {
        timeout?.cancel()
        listener?.cancel()
        listener = nil
    }

    /// Serves exactly one request on a random loopback port, then shuts down. Gives up after five minutes.
    private func waitForCode(state: String, opened: @escaping (UInt16) -> Void) async throws -> String {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        guard let listener = try? NWListener(using: parameters, on: .any) else { throw SignInError.listener }
        self.listener = listener
        return try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            @Sendable func finish(_ result: Result<String, Error>) {
                guard once.claim() else { return }
                listener.cancel()
                continuation.resume(with: result)
            }
            listener.stateUpdateHandler = { update in
                switch update {
                case .ready:
                    if let port = listener.port?.rawValue { Task { @MainActor in opened(port) } }
                case .failed, .cancelled:
                    finish(.failure(CancellationError()))
                default:
                    break
                }
            }
            listener.newConnectionHandler = { connection in
                connection.start(queue: .main)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                    let request = String(decoding: data ?? Data(), as: UTF8.self)
                    let target = request.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                    let query = URLComponents(string: "http://localhost\(target)")?.queryItems ?? []
                    let code = query.first { $0.name == "code" }?.value
                    let returnedState = query.first { $0.name == "state" }?.value
                    let ok = code != nil && returnedState == state
                    Self.respond(on: connection, success: ok)
                    guard target.hasPrefix("/callback") else { return }
                    if let code, ok { finish(.success(code)) } else { finish(.failure(SignInError.mismatch)) }
                }
            }
            listener.start(queue: .main)
            timeout = Task {
                try? await Task.sleep(for: .seconds(300))
                if !Task.isCancelled { finish(.failure(CancellationError())) }
            }
        }
    }

    private func exchange(code: String, verifier: String) async throws -> String {
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/auth/keys")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["code": code, "code_verifier": verifier, "code_challenge_method": "S256"])
        let (data, response) = try await URLSession.providerAPI.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (response as? HTTPURLResponse)?.statusCode == 200, let key = json["key"] as? String, !key.isEmpty else {
            let reason = (json["error"] as? [String: Any])?["message"] as? String ?? "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"
            throw SignInError.exchange(reason)
        }
        return key
    }

    private nonisolated static func callbackPage(success: Bool) -> String {
        let (title, message) = success
            ? ("Sign-in approved", "You can close this tab and return to potato.")
            : ("Sign-in didn’t finish", "Return to potato and try again.")
        return """
        <!doctype html>
        <html lang="en"><head>
        <meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(title) · potato</title>
        <style>
        :root { color-scheme:dark; background:#08090b; color:#f5f5f7; font:16px/1.5 system-ui,sans-serif }
        body { margin:0; min-height:100dvh; display:grid; place-items:center; text-align:center }
        main { padding:24px }
        svg { display:block; margin:0 auto 24px }
        h1 { margin:0 0 8px; font-size:28px; font-weight:600; line-height:1.2; letter-spacing:-.025em }
        p { margin:0; color:#a1a1aa; text-wrap:balance }
        </style></head><body><main>
        <svg width="88" height="88" viewBox="0 0 64 64" role="img" aria-label="potato">
          <linearGradient id="g" gradientUnits="userSpaceOnUse" x2="64">
            <stop stop-color="#5eebd4"/><stop offset=".5" stop-color="#38bdf8"/><stop offset="1" stop-color="#828cf8"/>
          </linearGradient>
          <path d="M12.5 30.5C18 25.1 24.7 22.8 30.5 16.4C35.6 10.7 41.3 7 47 8.8C55 11.4 59 20.4 55.8 30.2C52.3 41.2 44.6 50.2 34.2 54.8C23.8 59.4 12.4 56.9 7.8 49.8C3.5 43.1 6.7 36.3 12.5 30.5Z" fill="none" stroke="url(#g)" stroke-width="4.6" stroke-linejoin="round"/>
          <g fill="url(#g)">
            <circle cx="18.3" cy="42.5" r="2.4"/><circle cx="28.6" cy="47.1" r="1.7"/>
            <circle cx="38.1" cy="33.3" r="2"/><circle cx="46.2" cy="20.5" r="2.3"/>
          </g>
        </svg>
        <h1>\(title)</h1><p>\(message)</p>
        </main></body></html>
        """
    }

    private nonisolated static func respond(on connection: NWConnection, success: Bool) {
        let body = callbackPage(success: success)
        let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    private static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
