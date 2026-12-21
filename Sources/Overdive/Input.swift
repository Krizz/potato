import AppKit

@MainActor
enum Input {
    /// Stamped on every synthetic event so the takeover monitor can tell them apart from the user's.
    static let marker: Int64 = 0x4F56_4552
    private static let source = CGEventSource(stateID: .hidSystemState)
    private(set) static var lastPointer: CGPoint?
    /// Tests swap this to capture events instead of moving the real pointer.
    static var deliver: (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }

    private static func post(_ event: CGEvent?) {
        guard let event else { return }
        event.setIntegerValueField(.eventSourceUserData, value: marker)
        deliver(event)
    }

    private static func mouse(_ type: CGEventType, _ point: CGPoint, _ button: CGMouseButton = .left, clicks: Int64 = 1) {
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
        event?.setIntegerValueField(.mouseEventClickState, value: clicks)
        post(event)
    }

    static func move(to point: CGPoint) {
        lastPointer = point
        mouse(.mouseMoved, point)
    }

    static func click(at point: CGPoint, button: String, count: Int) async throws {
        move(to: point)
        try await Task.sleep(for: .milliseconds(30))
        let (down, up, mouseButton): (CGEventType, CGEventType, CGMouseButton) = switch button {
        case "right": (.rightMouseDown, .rightMouseUp, .right)
        case "middle": (.otherMouseDown, .otherMouseUp, .center)
        default: (.leftMouseDown, .leftMouseUp, .left)
        }
        for click in 1...max(1, min(count, 3)) {
            mouse(down, point, mouseButton, clicks: Int64(click))
            mouse(up, point, mouseButton, clicks: Int64(click))
        }
    }

    static func drag(from start: CGPoint, to end: CGPoint) async throws {
        move(to: start)
        try await Task.sleep(for: .milliseconds(30))
        mouse(.leftMouseDown, start)
        // A stop mid-drag must still release the button, or the user's next move drags something.
        var current = start
        defer { mouse(.leftMouseUp, current) }
        let steps = 12
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            current = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            lastPointer = current
            mouse(.leftMouseDragged, current)
            try await Task.sleep(for: .milliseconds(12))
        }
    }

    static func scroll(at point: CGPoint, lines: Int) {
        move(to: point)
        let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: Int32(-lines), wheel2: 0, wheel3: 0)
        event?.location = point
        post(event)
    }

    static func key(_ combo: String) -> Bool {
        var flags: CGEventFlags = []
        var code: CGKeyCode?
        for part in combo.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch part {
            case "cmd", "command", "meta", "super": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "alt", "option", "opt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            case "fn": flags.insert(.maskSecondaryFn)
            default: code = keyCodes[part]
            }
        }
        guard let code else { return false }
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.flags = flags
            post(event)
        }
        return true
    }

    static func type(_ text: String) async throws {
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            if index > 0 { _ = key("return") }
            var rest = Substring(line)
            while !rest.isEmpty {
                try Task.checkCancellation()
                let units = Array(rest.prefix(16).utf16)
                rest = rest.dropFirst(16)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    event?.flags = []
                    event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    post(event)
                }
                try await Task.sleep(for: .milliseconds(8))
            }
        }
    }

    private static let keyCodes: [String: CGKeyCode] = {
        var codes: [String: CGKeyCode] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
            "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
            "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31,
            "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
            ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
            "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51,
            "escape": 53, "esc": 53, "forwarddelete": 117, "home": 115, "end": 119,
            "pageup": 116, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126,
        ]
        let functionKeys: [CGKeyCode] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        for (index, code) in functionKeys.enumerated() { codes["f\(index + 1)"] = code }
        return codes
    }()
}
