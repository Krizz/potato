import AppKit

/// Right Option as potato's key: reports presses, releases with how long it was held, and cancels when it's
/// used as a modifier for typing (õ, ä, …).
@MainActor
final class RightOption {
    enum Gesture { case tap, doubleTap, hold }
    static let keyCode: UInt16 = 61
    /// NX_DEVICERALTKEYMASK: the only way to tell right Option from left in a flagsChanged event.
    private static let rightOptionMask: UInt = 0x40

    var onDown: () -> Void = {}
    var onUp: (_ held: TimeInterval, _ releasedAt: TimeInterval) -> Void = { _, _ in }
    var onCancel: () -> Void = {}
    private var downAt: TimeInterval?
    private var lastTap: TimeInterval?
    private var monitors: [Any] = []

    func gesture(held: TimeInterval, releasedAt time: TimeInterval, allowDoubleTap: Bool) -> Gesture {
        let previous = lastTap
        lastTap = nil
        guard held < 0.3 else { return .hold }
        guard allowDoubleTap else { return .tap }
        if let previous, time > previous, time - previous <= NSEvent.doubleClickInterval {
            return .doubleTap
        }
        lastTap = time
        return .tap
    }

    func start() {
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        // Global monitors miss events while potato itself is active (its dialogs), so watch both.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] in self?.handle($0) }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.handle(event)
            return event
        }) {
            monitors.append(local)
        }
    }

    private func handle(_ event: NSEvent) {
        if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == Input.marker { return }
        if event.keyCode != Self.keyCode { lastTap = nil }
        if event.type == .keyDown {
            if downAt != nil {
                downAt = nil
                onCancel()
            }
            return
        }
        guard event.keyCode == Self.keyCode else { return }
        let down = event.modifierFlags.rawValue & Self.rightOptionMask != 0
        if down, downAt == nil {
            downAt = event.timestamp
            onDown()
        } else if !down, let start = downAt {
            downAt = nil
            onUp(event.timestamp - start, event.timestamp)
        }
    }
}
