import Foundation
import Security

enum Keychain {
    static let apiKey = "dev.overdive.openrouter"
    static let openAI = "dev.overdive.openai"
    static let aboutMe = "dev.overdive.about-me"
    static let elevenLabs = "dev.overdive.elevenlabs"
    static let remote = "dev.overdive.remote"

    static func label(for service: String) -> String {
        switch service {
        case apiKey: "potato — OpenRouter API key"
        case openAI: "potato — OpenAI API key"
        case elevenLabs: "potato — ElevenLabs API key"
        case aboutMe: "potato — About Me"
        case remote: "potato — iPhone pairing key"
        default: service
        }
    }

    private static func query(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
    }

    static func contains(_ service: String) -> Bool {
        SecItemCopyMatching(query(service) as CFDictionary, nil) == errSecSuccess
    }

    static func read(_ service: String = apiKey) -> String? {
        var query = query(service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// An empty value removes the item.
    @discardableResult
    static func save(_ value: String, service: String = apiKey) -> Bool {
        if value.isEmpty {
            let result = SecItemDelete(query(service) as CFDictionary)
            return result == errSecSuccess || result == errSecItemNotFound
        }
        let item = query(service)
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrLabel as String: label(for: service)
        ]
        let result = SecItemUpdate(item as CFDictionary, attributes as CFDictionary)
        guard result == errSecItemNotFound else { return result == errSecSuccess }
        return SecItemAdd(item.merging(attributes) { _, new in new } as CFDictionary, nil) == errSecSuccess
    }
}
