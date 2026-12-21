import AppKit
import QuartzCore

/// A click-through glow hugging the notch: a soft pulse while listening, colours circling while working.
@MainActor
final class NotchGlow: NSObject {
    enum State { case hidden, listening, thinking }

    private let panel = NotchPanel(interactive: false)
    private let host = NSView()
    private var bands: [(band: CALayer, gradient: CAGradientLayer)] = []
    private(set) var state: State = .hidden
    private var hideTask: Task<Void, Never>?
    private var spring = Spring()
    private var level: CGFloat = 0
    private var reduceMotion = false
    private var displayLink: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0

    private let margin: CGFloat = 22
    private var period: CGFloat = 300
    private static let periods = 3
    private static let stepsPerPeriod = 24
    /// Stroke width and opacity per pass; stacking soft wide passes under a sharp one reads as a glow.
    private let passes: [(width: CGFloat, opacity: Float)] = [(14, 0.18), (7, 0.4), (2.5, 1)]

    private static let thinkingColors: [NSColor] = [.systemPurple, .systemPink, .systemOrange, .systemBlue, .systemPurple]
    /// Same count as `thinkingColors`: Core Animation only blends colour arrays of equal length; otherwise it snaps.
    private static let listeningColors: [NSColor] = [
        NSColor(srgbRed: 0.37, green: 0.92, blue: 0.83, alpha: 1), // aqua
        NSColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: 1), // sky
        NSColor(srgbRed: 0.51, green: 0.55, blue: 0.97, alpha: 1), // soft indigo
        NSColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: 1), // sky
        NSColor(srgbRed: 0.37, green: 0.92, blue: 0.83, alpha: 1), // aqua
    ]

    override init() {
        super.init()
        host.wantsLayer = true
        panel.contentView = host
    }

    func set(_ newState: State) {
        guard newState != state else { return }
        state = newState
        hideTask?.cancel()
        level = 0
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard newState != .hidden else {
            animateSize()
            fadeOut()
            return
        }
        // Layers are built once per appearance; rebuilding them mid-transition would flash.
        if panel.isVisible {
            style(for: newState, animated: true)
        } else {
            layout()
            style(for: newState, animated: false)
            host.layer?.opacity = 0
            panel.orderFrontRegardless()
        }
        animateSize()
        fade(to: 1, duration: newState == .listening ? 0.10 : 0.18, timing: .easeOut)
    }

    struct Spring {
        private(set) var size: CGFloat = 0
        private(set) var velocity: CGFloat = 0

        mutating func advance(toward target: CGFloat, by seconds: TimeInterval) {
            // Exact damped spring step keeps momentum across state changes and different refresh rates.
            let decay = 13.0, frequency = 22.0
            let offset = size - target
            let sine = sin(frequency * seconds), cosine = cos(frequency * seconds)
            let envelope = exp(-decay * seconds)
            let slope = (velocity + decay * offset) / frequency
            let next = envelope * (offset * cosine + slope * sine)
            velocity = envelope * frequency * (slope * cosine - offset * sine) - decay * next
            size = target + next
            if abs(next) < 0.002, abs(velocity) < 0.04 {
                size = target
                velocity = 0
            }
        }
    }

    func setLevel(_ level: Float) {
        guard state == .listening, panel.isVisible else { return }
        self.level = CGFloat(min(1, max(0, level)))
        animateSize()
    }

    private var targetSize: CGFloat {
        guard !reduceMotion else { return 0 }
        switch state {
        case .hidden: return 0
        case .listening: return 1 + level * 0.7
        case .thinking: return 0.85
        }
    }

    private func animateSize() {
        guard displayLink == nil, spring.size != targetSize else { return }
        let link = host.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        lastFrame = 0
    }

    @objc private func step(_ link: CADisplayLink) {
        let elapsed = lastFrame == 0 ? link.targetTimestamp - link.timestamp : link.timestamp - lastFrame
        lastFrame = link.timestamp
        let target = targetSize
        spring.advance(toward: target, by: elapsed)
        applySize(max(0, spring.size))
        if spring.size == target, spring.velocity == 0 {
            link.invalidate()
            displayLink = nil
        }
    }

    private func applySize(_ size: CGFloat) {
        let strength = reduceMotion ? 1 : min(size, 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, entry) in bands.enumerated() {
            guard let mask = entry.band.mask as? CAShapeLayer else { continue }
            let core = index == passes.count - 1
            let scale = core ? 0.65 + 0.35 * strength : strength + 0.8 * max(0, strength - 1)
            mask.lineWidth = passes[index].width * scale
        }
        CATransaction.commit()
    }

    // MARK: Geometry

    struct Housing {
        let anchor: NSRect
        let isIsland: Bool

        static func island(on frame: NSRect) -> Housing {
            // Both PROLED sizes add a 48 pt row above 16:10 at default scaling. AppKit omits the pill's bounds.
            let extraHeight = frame.height - frame.width * 10 / 16
            let row = (32...72).contains(extraHeight) ? extraHeight : 48
            let width = row * 1.25
            return Housing(anchor: NSRect(x: frame.midX - width / 2, y: frame.maxY - row, width: width, height: row),
                           isIsland: true)
        }

        var glowRect: NSRect {
            isIsland ? anchor.insetBy(dx: 0, dy: anchor.height / 6) : anchor
        }

        func glowPath(in panel: CGRect) -> CGPath {
            let local = glowRect.offsetBy(dx: -panel.minX, dy: -panel.minY)
            return outline(in: local.insetBy(dx: -1.5, dy: -1.5))
        }

        func outline(in rect: CGRect) -> CGPath {
            if isIsland {
                let radius = rect.height / 2
                return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            }
            let path = CGMutablePath()
            let top = rect.maxY + 2
            path.move(to: CGPoint(x: rect.minX, y: top))
            path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY),
                        tangent2End: CGPoint(x: rect.midX, y: rect.minY), radius: 9)
            path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
                        tangent2End: CGPoint(x: rect.maxX, y: top), radius: 9)
            path.addLine(to: CGPoint(x: rect.maxX, y: top))
            return path
        }
    }

    static var housing: Housing {
        for screen in NSScreen.screens {
            #if compiler(>=6.4)
            if #available(macOS 27, *), screen.touchCapabilities.contains(.multiTouch),
               let id = screen.cgDirectDisplayID, CGDisplayIsBuiltin(id) != 0 {
                return .island(on: screen.frame)
            }
            #endif
            let height = screen.safeAreaInsets.top
            if height > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
                let rect = NSRect(x: left.maxX, y: screen.frame.maxY - height, width: right.minX - left.maxX, height: height)
                return Housing(anchor: rect, isIsland: false)
            }
        }
        let screen = NSScreen.screens.first ?? NSScreen.main
        let frame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let height = NSStatusBar.system.thickness
        return Housing(anchor: NSRect(x: frame.midX - 95, y: frame.maxY - height, width: 190, height: height), isIsland: false)
    }

    private func layout() {
        spring = Spring()
        displayLink?.invalidate()
        displayLink = nil
        let housing = Self.housing
        let rect = housing.glowRect
        var frame = rect.insetBy(dx: -margin, dy: -margin)
        if !housing.isIsland { frame.size.height -= margin }
        panel.setFrame(frame, display: false)
        let bounds = NSRect(origin: .zero, size: panel.frame.size)
        period = bounds.width * 1.4

        let path = housing.glowPath(in: panel.frame)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bands.forEach { $0.band.removeFromSuperlayer() }
        bands = passes.map { pass in
            let band = CALayer()
            band.frame = bounds
            band.opacity = pass.opacity

            // A horizontal gradient three palette-periods wide, slid one period at a time, so colours
            // travel along the outline at an even pace.
            let gradient = CAGradientLayer()
            gradient.type = .axial
            gradient.startPoint = CGPoint(x: 0, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 0.5)
            gradient.anchorPoint = .zero
            gradient.frame = CGRect(x: -period, y: 0, width: period * CGFloat(Self.periods), height: bounds.height)
            band.addSublayer(gradient)

            let mask = CAShapeLayer()
            mask.frame = bounds
            mask.path = path
            mask.contentsScale = panel.backingScaleFactor
            mask.fillColor = nil
            mask.strokeColor = NSColor.black.cgColor
            mask.lineWidth = pass.width
            mask.lineCap = .round
            mask.lineJoin = .round
            band.mask = mask

            host.layer?.addSublayer(band)
            return (band, gradient)
        }
        applySize(0)
        CATransaction.commit()
    }

    // MARK: Animation

    /// Repeats the closed palette `periods` times with eased in-between stops, so the slide loops seamlessly
    /// and neighbouring colours blend without visible bands. Both palettes yield the same count, so they cross-fade.
    private static func flowColors(_ anchors: [NSColor]) -> [CGColor] {
        let rgb = anchors.map { $0.usingColorSpace(.sRGB) ?? $0 }
        var period: [CGColor] = []
        for step in 0..<stepsPerPeriod {
            let position = Double(step) / Double(stepsPerPeriod) * Double(rgb.count - 1)
            let index = Int(position)
            let t = position - Double(index)
            let eased = t * t * (3 - 2 * t)
            let a = rgb[index], b = rgb[min(index + 1, rgb.count - 1)]
            func mix(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * eased }
            period.append(CGColor(
                srgbRed: mix(a.redComponent, b.redComponent), green: mix(a.greenComponent, b.greenComponent),
                blue: mix(a.blueComponent, b.blueComponent), alpha: 1
            ))
        }
        return Array(repeating: period, count: periods).flatMap { $0 } + [period[0]]
    }

    private func style(for state: State, animated: Bool) {
        let colors = Self.flowColors(state == .thinking ? Self.thinkingColors : Self.listeningColors)
        for (band, gradient) in bands {
            if animated {
                let blend = CABasicAnimation(keyPath: "colors")
                blend.fromValue = gradient.presentation()?.colors ?? gradient.colors
                blend.toValue = colors
                blend.duration = 0.6
                blend.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                gradient.add(blend, forKey: "blend")
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradient.colors = colors
            CATransaction.commit()

            // The flow never stops between states, so switching can't jolt it.
            if gradient.animation(forKey: "flow") == nil {
                let flow = CABasicAnimation(keyPath: "position.x")
                flow.fromValue = -period
                flow.toValue = 0
                flow.duration = 3
                flow.repeatCount = .infinity
                gradient.add(flow, forKey: "flow")
            }

            let current = band.presentation()?.opacity ?? band.opacity
            band.removeAnimation(forKey: "breathe")
            band.removeAnimation(forKey: "settle")
            if state == .listening {
                let breathe = CABasicAnimation(keyPath: "opacity")
                breathe.fromValue = current
                breathe.toValue = band.opacity * 0.6
                breathe.duration = 1.6
                breathe.autoreverses = true
                breathe.repeatCount = .infinity
                breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                band.add(breathe, forKey: "breathe")
            } else if animated {
                let settle = CABasicAnimation(keyPath: "opacity")
                settle.fromValue = current
                settle.toValue = band.opacity
                settle.duration = 0.4
                settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
                band.add(settle, forKey: "settle")
            }
        }
    }

    /// Animates from whatever is on screen now, so reversing mid-fade never jumps.
    private func fade(to target: Float, duration: CFTimeInterval, timing: CAMediaTimingFunctionName) {
        guard let layer = host.layer else { return }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = layer.presentation()?.opacity ?? layer.opacity
        animation.toValue = target
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: timing)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = target
        CATransaction.commit()
        layer.add(animation, forKey: "fade")
    }

    private func fadeOut() {
        guard panel.isVisible else { return }
        fade(to: 0, duration: 0.24, timing: .easeInEaseOut)
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled, let self, self.state == .hidden else { return }
            self.displayLink?.invalidate()
            self.displayLink = nil
            self.panel.orderOut(nil)
        }
    }
}
