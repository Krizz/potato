import SwiftUI

/// A soap-film ring that follows your voice while listening and swirls while the Mac works.
struct Orb: View {
    let talk: Talk
    @State private var motion = OrbMotion()

    var body: some View {
        TimelineView(.animation(paused: talk.phase == .pairing)) { context in
            let frame = motion.step(
                to: context.date,
                level: talk.phase == .listening ? talk.level : 0,
                thinking: !talk.speaking && talk.isWorking,
                active: talk.phase == .listening || talk.isWorking
            )
            Rectangle()
                .visualEffect { content, proxy in
                    content.colorEffect(ShaderLibrary.orb(
                        .float2(proxy.size), .float(frame.time), .float(frame.flow), .float(frame.spin),
                        .float(frame.level), .float(frame.thinking), .float(frame.active)
                    ))
                }
        }
    }
}

/// Turns the 20 Hz microphone meter and state changes into smooth, physical motion for the shader.
final class OrbMotion {
    struct Frame { var time, flow, spin, level, thinking, active: Float }

    private var start: Date?
    private var last: Date?
    private var envelope: Float = 0
    // A little bounce, so the ring moves like a membrane rather than a meter.
    private var level = Spring(stiffness: 160, damping: 0.55)
    private var thinking = Spring(stiffness: 22, damping: 1)
    private var active = Spring(stiffness: 28, damping: 1)
    private var flow: Double = 0
    private var spin: Double = 0

    func step(to date: Date, level meter: Float, thinking working: Bool, active on: Bool) -> Frame {
        let start = start ?? date
        self.start = start
        let elapsed = Float(min(max(date.timeIntervalSince(last ?? date), 0), 1.0 / 20))
        last = date

        // Room noise sits around 0.1–0.15 on the meter; speech peaks are caught at once and released slowly.
        let voice = pow(max(meter - 0.15, 0) / 0.85, 1.2)
        envelope = max(voice, envelope - elapsed * 1.4)
        level.target = envelope
        thinking.target = working ? 1 : 0
        active.target = on ? 1 : 0
        level.advance(elapsed)
        thinking.advance(elapsed)
        active.advance(elapsed)

        // The wave's speeds are tenths, so wrapping at 1000 turns keeps every term continuous.
        let loop = 2 * Double.pi * 1000
        flow = (flow + Double(elapsed * (0.6 + 0.5 * thinking.value + 1.3 * max(level.value, 0)))).truncatingRemainder(dividingBy: loop)
        spin = (spin + Double(elapsed * (0.08 + 0.35 * thinking.value))).truncatingRemainder(dividingBy: 2 * .pi)
        let time = Float(date.timeIntervalSince(start).truncatingRemainder(dividingBy: 3600))
        return Frame(time: time, flow: Float(flow), spin: Float(spin), level: level.value,
                     thinking: thinking.value, active: active.value)
    }
}

struct Spring {
    var value: Float = 0
    var velocity: Float = 0
    var target: Float = 0
    let stiffness: Float
    /// 1 settles without overshoot; lower values bounce.
    let damping: Float

    init(stiffness: Float, damping: Float) {
        self.stiffness = stiffness
        self.damping = damping
    }

    mutating func advance(_ elapsed: Float) {
        var remaining = elapsed
        while remaining > 0 {
            let step = min(remaining, 1.0 / 240)
            velocity += (stiffness * (target - value) - 2 * damping * stiffness.squareRoot() * velocity) * step
            value += velocity * step
            remaining -= step
        }
    }
}
