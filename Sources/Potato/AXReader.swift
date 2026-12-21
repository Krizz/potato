import AppKit
import os

struct UIControl {
    let element: AXUIElement
    let role: String
    let label: String
    /// Global CoreGraphics points (top-left origin), the same space as CGEvent.
    let frame: CGRect
}

/// Reads the frontmost app's controls with their names and exact positions, including icon-only buttons
/// that text recognition can't see, and presses them directly.
enum AXReader {
    private static let roles: [String: String] = [
        "AXButton": "button", "AXCheckBox": "checkbox", "AXRadioButton": "radio", "AXPopUpButton": "popup",
        "AXMenuButton": "menu button", "AXTextField": "field", "AXTextArea": "text area", "AXSearchField": "search field",
        "AXComboBox": "combo box", "AXLink": "link", "AXMenuItem": "menu item", "AXSlider": "slider",
        "AXDisclosureTriangle": "disclosure", "AXIncrementor": "stepper", "AXTab": "tab",
    ]
    private static let enabledApps = OSAllocatedUnfairLock(initialState: Set<pid_t>())

    static func application(pid: pid_t, timeout: Float) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        // Chromium and Electron apps only expose web content once an assistive client asks for it.
        if enabledApps.withLock({ $0.insert(pid).inserted }) {
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        return app
    }

    struct Snapshot {
        var title = ""
        var controls: [UIControl] = []
        var window: AXUIElement?
    }

    static func snapshot(pid: pid_t, within display: CGRect) -> Snapshot {
        let limit = 80
        let app = application(pid: pid, timeout: 0.25)
        var queue = windows(of: app)
        var next = 0
        var title = ""
        var found: [UIControl] = []
        let deadline = Date().addingTimeInterval(0.35)
        while next < queue.count, next < 3000, found.count < limit * 2, Date() < deadline {
            if Task.isCancelled { return Snapshot() }
            let element = queue[next]
            next += 1
            let values = attributes(of: element)
            if next == 1, values.role == "AXWindow" { title = values.label }
            if let frame = values.frame, frame.width > 1, frame.height > 1, !frame.intersects(display) { continue }
            if let role = values.role, let name = roles[role], let frame = values.frame, frame.width > 1, frame.height > 1, values.enabled {
                found.append(UIControl(element: element, role: name, label: values.label, frame: frame))
            }
            queue.append(contentsOf: values.children)
        }
        let controls = found.sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }.prefix(limit)
        return Snapshot(title: title, controls: Array(controls), window: queue.first)
    }

    static func stillFocused(_ window: AXUIElement, pid: pid_t) -> Bool {
        let app = application(pid: pid, timeout: 0.1)
        var current: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &current) == .success,
              let current else { return false }
        return CFEqual(window, current)
    }

    /// Presses a button, link or menu item directly; for fields, focuses them. False if the app refused.
    static func press(_ control: UIControl) -> Bool {
        if AXUIElementPerformAction(control.element, kAXPressAction as CFString) == .success { return true }
        return AXUIElementSetAttributeValue(control.element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
    }

    private static func windows(of app: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        var result: [AXUIElement] = []
        if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success, let value {
            result.append(value as! AXUIElement)
        }
        if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
           let all = value as? [AXUIElement] {
            result += all.filter { window in !result.contains { CFEqual($0, window) } }
        }
        return result
    }

    private struct Values {
        var role: String?
        var label = ""
        var frame: CGRect?
        var enabled = true
        var children: [AXUIElement] = []
    }

    /// One round trip per element instead of one per attribute.
    private static func attributes(of element: AXUIElement) -> Values {
        let names = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute,
                     kAXPlaceholderValueAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute, kAXChildrenAttribute]
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &raw) == .success,
              let list = raw as? [AnyObject], list.count == names.count else { return Values() }
        func string(_ index: Int) -> String? {
            (list[index] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        func axValue(_ index: Int) -> AXValue? {
            CFGetTypeID(list[index]) == AXValueGetTypeID() ? (list[index] as! AXValue) : nil
        }
        var origin = CGPoint.zero, size = CGSize.zero
        var values = Values()
        values.role = string(0)
        values.label = String((string(1) ?? string(2) ?? string(3) ?? string(4) ?? string(5) ?? "").prefix(50))
        if let position = axValue(6), AXValueGetValue(position, .cgPoint, &origin),
           let extent = axValue(7), AXValueGetValue(extent, .cgSize, &size) {
            values.frame = CGRect(origin: origin, size: size)
        }
        values.enabled = (list[8] as? Bool) ?? true
        values.children = (list[9] as? [AXUIElement]) ?? []
        return values
    }
}
