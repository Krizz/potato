import Foundation
import Observation

enum VoiceProvider: String, CaseIterable {
    case off = "Off"
    case openAI = "OpenAI"
    case elevenLabs = "ElevenLabs"

    var service: String? {
        switch self {
        case .off: nil
        case .openAI: Keychain.openAI
        case .elevenLabs: Keychain.elevenLabs
        }
    }
}

@MainActor
@Observable
final class ModelConnection {
    enum Provider: String, CaseIterable {
        case openRouter = "OpenRouter"
        case openAI = "OpenAI"
    }

    enum OpenRouterModel: String, CaseIterable {
        case astra = "openai/gpt-6.3-astra"
        case helium = "google/gemini-helium"
        case neon = "google/gemini-4-neon"
        case carbon = "google/gemini-4-carbon"
        case mimo = "xiaomi/mimo-v2.6-pro-ultraspeed"
        case ember = "meta/muse-ember-1.1"

        var title: String {
            switch self {
            case .astra: OpenAIAPI.modelName
            case .helium: "Gemini Helium"
            case .neon: "Gemini 4 Neon"
            case .carbon: "Gemini 4 Carbon"
            case .mimo: "MiMo V2.6 Pro UltraSpeed"
            case .ember: "Meta Muse Ember 1.1"
            }
        }
    }

    var openRouterModel: OpenRouterModel {
        didSet { defaults.set(openRouterModel.rawValue, forKey: "model") }
    }

    var reasoningLevels: [String] {
        if provider == .openAI { return ["low", "medium", "high", "xhigh", "max"] }
        switch openRouterModel {
        case .carbon: return ["low", "medium", "high"]
        case .mimo: return []
        case .ember: return ["minimal", "low", "medium", "high", "xhigh", "max"]
        default: return ["minimal", "low", "medium", "high"]
        }
    }

    private var reasoningKey: String { provider == .openAI ? "openAIReasoning" : "reasoning" }

    var reasoning: String {
        get {
            let levels = reasoningLevels
            guard !levels.isEmpty else { return "none" }
            guard let saved = defaults.string(forKey: reasoningKey), levels.contains(saved) else { return "low" }
            return saved
        }
        set { defaults.set(newValue, forKey: reasoningKey) }
    }

    var openAIFast: Bool {
        get { defaults.bool(forKey: "openAIFast") }
        set { defaults.set(newValue, forKey: "openAIFast") }
    }

    var webSearch: Bool {
        get { defaults.object(forKey: "webSearch") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "webSearch") }
    }

    var hasAPIKey: Bool {
        switch provider {
        case .openRouter: hasKey(Keychain.apiKey) || ProcessInfo.processInfo.environment["OPENROUTER_API_KEY"] != nil
        case .openAI: hasKey(Keychain.openAI)
        }
    }

    var apiKey: String? {
        switch provider {
        case .openRouter: readKey(Keychain.apiKey) ?? ProcessInfo.processInfo.environment["OPENROUTER_API_KEY"]
        case .openAI: readKey(Keychain.openAI)
        }
    }

    @ObservationIgnored var onProviderChange: () -> Void = {}
    @ObservationIgnored var onVoiceChange: () -> Void = {}
    private(set) var voiceProvider: VoiceProvider {
        didSet {
            guard oldValue != voiceProvider else { return }
            defaults.set(voiceProvider.rawValue, forKey: "voiceProvider")
            onVoiceChange()
        }
    }
    private(set) var pendingVoice: VoiceProvider?
    var voiceChoice: VoiceProvider { pendingVoice ?? voiceProvider }
    var voiceKey: String? { voiceProvider.service.flatMap(readKey) }

    func selectVoice(_ choice: VoiceProvider) {
        let needsKey = choice.service.map { !hasKey($0) } ?? false
        pendingVoice = needsKey ? choice : nil
        voiceProvider = needsKey ? .off : choice
    }

    func keyChanged(for choice: VoiceProvider) {
        if choice == .openAI, provider == .openAI { onProviderChange() }
        guard choice == voiceChoice else { return }
        pendingVoice = nil
        if choice.service.map(hasKey) != true { voiceProvider = .off }
        else if voiceProvider != choice { voiceProvider = choice }
        else { onVoiceChange() }
    }

    private let defaults: UserDefaults
    private let hasKey: (String) -> Bool
    private let readKey: (String) -> String?
    var provider: Provider {
        didSet {
            guard provider != oldValue else { return }
            defaults.set(provider == .openAI, forKey: "useOpenAI")
            onProviderChange()
        }
    }

    init(defaults: UserDefaults = .standard, hasKey: @escaping (String) -> Bool = Keychain.contains,
         readKey: @escaping (String) -> String? = Keychain.read) {
        self.defaults = defaults
        self.hasKey = hasKey
        self.readKey = readKey
        let saved = defaults.string(forKey: "voiceProvider").flatMap(VoiceProvider.init) ?? .off
        voiceProvider = saved.service.map(hasKey) == true ? saved : .off
        provider = defaults.bool(forKey: "useOpenAI") ? .openAI : .openRouter
        openRouterModel = defaults.string(forKey: "model").flatMap(OpenRouterModel.init) ?? .astra
    }
}
