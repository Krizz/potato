import Foundation
import FoundationModels

enum LocalTriage {
    enum Instant {
        case key(String)
        case scroll(Int)
        case open(String)

        /// Commands any app on either device could mean; with the phone connected they go to the cloud model.
        var isAmbiguous: Bool {
            switch self {
            case let .key(combo): ["cmd+[", "cmd+]"].contains(combo)
            case .scroll: true
            case .open: false
            }
        }
    }

    static var isAvailable: Bool {
        if #available(macOS 26, *) { return SystemLanguageModel.default.isAvailable }
        return false
    }

    /// Loads the model ahead of the first command; the first answer otherwise takes several seconds.
    static func warmUp() {
        if #available(macOS 26, *), isAvailable {
            LanguageModelSession(instructions: Sorter.instructions).prewarm()
        }
    }

    static func instantCommand(_ command: String) async -> Instant? {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard #available(macOS 26, *), isAvailable else { return nil }
        guard let sorted = try? await LanguageModelSession(instructions: Sorter.instructions)
            .respond(to: text, generating: Sorter.self, options: GenerationOptions(temperature: 0)).content else { return nil }
        guard sorted.command != .none else { return nil }
        // The local model can drop later steps from a compound request.
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "." })
        guard words.count <= 5, !words.contains("and"), !words.contains("then"),
              !words.contains("phone") else { return nil }
        // The small model sometimes maps an unrelated phrase ("yes the first one") to a command; require a telling word.
        let lowered = text.lowercased()
        guard sorted.command.cues.contains(where: lowered.contains) else { return nil }
        switch sorted.command {
        case .newTab: return .key("cmd+t")
        case .closeTab: return .key("cmd+w")
        case .reload: return .key("cmd+r")
        case .back: return .key("cmd+[")
        case .forward: return .key("cmd+]")
        case .nextTab: return .key("ctrl+tab")
        case .previousTab: return .key("ctrl+shift+tab")
        case .scrollDown: return .scroll(8)
        case .scrollUp: return .scroll(-8)
        case .top: return .key("cmd+up")
        case .bottom: return .key("cmd+down")
        case .newWindow: return .key("cmd+n")
        case .minimize: return .key("cmd+m")
        case .fullScreen: return .key("ctrl+cmd+f")
        case .zoomIn: return .key("cmd+=")
        case .zoomOut: return .key("cmd+-")
        case .undo: return .key("cmd+z")
        case .redo: return .key("cmd+shift+z")
        case .copy: return .key("cmd+c")
        case .paste: return .key("cmd+v")
        case .selectAll: return .key("cmd+a")
        case .open:
            let target = sorted.target.trimmingCharacters(in: .whitespaces)
            guard !target.isEmpty, text.lowercased().contains(target.lowercased()), isOnMac(target) else { return nil }
            return .open(target)
        case .none: return nil
        }
    }

    private static func isOnMac(_ target: String) -> Bool {
        if !target.contains(" "), target.contains(".") { return true }
        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        let names = Set(folders.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }.map { $0.lowercased() })
        return names.contains(target.lowercased() + ".app")
    }
}

@available(macOS 26, *)
@Generable
private struct Sorter {
    static let instructions = """
    Classify the entire request as a single supported Mac command.
    Use open only for launching an app or visiting a website.
    Copy the target from the request. Return none for searches, questions, multi-step tasks, or anything else.
    """

    @Guide(description: "The simple command if the whole request is exactly one of these, otherwise none")
    var command: Command
    @Guide(description: "For open: the app name or website. Otherwise empty")
    var target: String

    @Generable enum Command {
        case none, newTab, closeTab, reload, back, forward, nextTab, previousTab, scrollDown, scrollUp, top, bottom
        case newWindow, minimize, fullScreen, zoomIn, zoomOut, undo, redo, copy, paste, selectAll, open
    }
}

@available(macOS 26, *)
private extension Sorter.Command {
    /// Words at least one of which the request must contain for the command to run locally.
    var cues: [String] {
        switch self {
        case .none: []
        case .newTab, .closeTab, .nextTab, .previousTab: ["tab"]
        case .reload: ["reload", "refresh"]
        case .back: ["back"]
        case .forward: ["forward"]
        case .scrollDown, .scrollUp: ["scroll"]
        case .top: ["top"]
        case .bottom: ["bottom"]
        case .newWindow: ["window"]
        case .minimize: ["minimi"]
        case .fullScreen: ["full"]
        case .zoomIn, .zoomOut: ["zoom"]
        case .undo: ["undo"]
        case .redo: ["redo"]
        case .copy: ["copy"]
        case .paste: ["paste"]
        case .selectAll: ["select all"]
        case .open: ["open", "launch", "start", "go to"]
        }
    }
}
