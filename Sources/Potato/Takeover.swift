import AppKit

/// Fires when the user physically touches the mouse, trackpad or keyboard while armed.
@MainActor
final class Takeover {
    var onTouch: () -> Void = {}
    private var monitor: Any?

    func arm() {
        guard monitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseDragged, .rightMouseDragged, .scrollWheel, .keyDown, .flagsChanged,
        ]
        monitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self, Self.isPhysical(event) else { return }
            self.onTouch()
        }
    }

    func disarm() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private static func isPhysical(_ event: NSEvent) -> Bool {
        guard let cgEvent = event.cgEvent else { return true }
        if cgEvent.getIntegerValueField(.eventSourceUserData) == Input.marker { return false }
        switch event.type {
        case .flagsChanged where event.keyCode == RightOption.keyCode:
            return false
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged:
            if abs(event.deltaX) + abs(event.deltaY) < 2 { return false }
            if let last = Input.lastPointer, hypot(cgEvent.location.x - last.x, cgEvent.location.y - last.y) < 3 { return false }
            return true
        default:
            return true
        }
    }
}
