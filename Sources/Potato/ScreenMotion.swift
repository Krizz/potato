import ScreenCaptureKit

struct MotionWindow {
    private var previous: [UInt8]?
    private var lastChange: Duration = .zero
    private var changed = false

    mutating func record(_ sample: [UInt8], at elapsed: Duration) {
        if let previous, !Shot.similar(previous, sample) {
            changed = true
            lastChange = elapsed
        }
        previous = sample
    }

    func settled(at elapsed: Duration, grace: Duration) -> Bool {
        elapsed >= .milliseconds(1500) ||
            (previous != nil && (changed || elapsed >= grace) && elapsed - lastChange >= .milliseconds(75))
    }
}

@MainActor
final class ScreenMotion: NSObject, @preconcurrency SCStreamOutput {
    private var motion = MotionWindow()
    private let start = ContinuousClock.now
    private var elapsed: Duration { .now - start }

    func wait(grace: Duration) async throws {
        let filter = try await Screen.filter(for: CGMainDisplayID())
        let config = SCStreamConfiguration()
        config.width = 96
        config.height = 64
        config.showsCursor = false
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.queueDepth = 3
        config.pixelFormat = kCVPixelFormatType_32BGRA
        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
        try await stream.startCapture()
        defer { stream.stopCapture(completionHandler: nil) }
        while !motion.settled(at: elapsed, grace: grace) {
            try await Task.sleep(for: .milliseconds(16))
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let buffer = sample.imageBuffer, CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let row = CVPixelBufferGetBytesPerRow(buffer)
        var grey = [UInt8]()
        grey.reserveCapacity(48 * 32)
        for y in stride(from: 0, to: CVPixelBufferGetHeight(buffer), by: 2) {
            let pixels = (base + row * y).assumingMemoryBound(to: UInt8.self)
            for x in stride(from: 0, to: CVPixelBufferGetWidth(buffer) * 4, by: 8) {
                grey.append(UInt8((Int(pixels[x]) + 2 * Int(pixels[x+1]) + Int(pixels[x+2])) / 4))
            }
        }
        motion.record(grey, at: elapsed)
    }
}
