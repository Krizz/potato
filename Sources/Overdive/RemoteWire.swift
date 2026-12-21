import CryptoKit
import Foundation

struct RemotePairing {
    let relay: URL
    let key: SymmetricKey

    static func relayURL(_ address: String) -> URL? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var url = URLComponents(string: text, encodingInvalidCharacters: false),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/", (1...65535).contains(url.port ?? 443) else { return nil }
        url.scheme = "https"
        url.host = host.lowercased()
        if url.port == 443 { url.port = nil }
        url.path = ""
        return url.url
    }

    /// The key rides in the fragment, which browsers never send to a server.
    var link: URL {
        URL(string: "#" + RemoteWire.encode(key.data), relativeTo: relay)!.absoluteURL
    }

    static func parse(_ text: String) -> Self? {
        let parts = text.components(separatedBy: "#")
        guard parts.count == 2, let relay = relayURL(parts[0]), let data = RemoteWire.decode(parts[1]) else { return nil }
        return Self(relay: relay, key: SymmetricKey(data: data))
    }

    func socket(role: String) -> URL {
        var url = URLComponents(url: relay, resolvingAgainstBaseURL: false)!
        url.scheme = "wss"
        url.path = "/ws/" + RemoteWire.room(key)
        url.queryItems = [URLQueryItem(name: "role", value: role)]
        return url.url!
    }
}

enum RemoteWire {
    static let window: TimeInterval = 60

    /// Derived from the key so the link carries one secret, and one-way so it reveals nothing about it.
    static func room(_ key: SymmetricKey) -> String {
        SHA256.hash(data: key.data + Data("room".utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func seal(_ message: [String: Any], key: SymmetricKey, from sender: String, now: Date = Date()) -> Data? {
        var message = message
        message["from"] = sender
        message["t"] = Int(now.timeIntervalSince1970 * 1000)
        guard let json = try? JSONSerialization.data(withJSONObject: message) else { return nil }
        return try? AES.GCM.seal(json, using: key).combined
    }

    /// The sender check stops the relay from echoing a side's own frames back; the time check limits replays.
    static func open(_ frame: Data, key: SymmetricKey, from sender: String, now: Date = Date()) -> [String: Any]? {
        guard let box = try? AES.GCM.SealedBox(combined: frame),
              let json = try? AES.GCM.open(box, using: key),
              let message = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              message["from"] as? String == sender,
              let sent = message["t"] as? Double,
              abs(now.timeIntervalSince1970 - sent / 1000) < window else { return nil }
        return message
    }

    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64).flatMap { $0.count == 32 ? $0 : nil }
    }
}

extension SymmetricKey {
    var data: Data { withUnsafeBytes { Data($0) } }
}
