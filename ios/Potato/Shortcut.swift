import AppIntents

/// For the Action button: one press starts listening, the next stops it.
struct ToggleListening: AppIntent {
    static let title: LocalizedStringResource = "Talk to potato"
    static let description = IntentDescription("Starts listening for commands, or stops if potato is already listening.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        Talk.shared.toggleFromShortcut()
        return .result()
    }
}

struct PotatoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ToggleListening(), phrases: ["Talk to \(.applicationName)"], shortTitle: "Talk", systemImageName: "mic.fill")
    }
}
