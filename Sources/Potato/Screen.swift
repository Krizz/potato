import AppKit
import ScreenCaptureKit

struct Shot {
    let image: CGImage
    /// Display bounds in global CoreGraphics points (top-left origin), the space CGEvent uses.
    let frame: CGRect
    /// The same screen at full resolution, for text recognition and crisp crops shown to the user.
    var full: CGImage? = nil

    var width: Int { image.width }
    var height: Int { image.height }

    func point(x: Double, y: Double) -> CGPoint? {
        guard (0...Double(width)).contains(x), (0...Double(height)).contains(y) else { return nil }
        return CGPoint(
            x: frame.minX + x / Double(width) * frame.width,
            y: frame.minY + y / Double(height) * frame.height
        )
    }

    /// A region given in screenshot pixels, padded a little and cut from the sharpest image available.
    func crop(_ region: CGRect) -> CGImage? {
        let padded = region.insetBy(dx: -region.width * 0.08 - 6, dy: -region.height * 0.08 - 6)
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !padded.isEmpty else { return nil }
        let source = full ?? image
        let scale = CGFloat(source.width) / CGFloat(width)
        let rect = CGRect(x: padded.minX * scale, y: padded.minY * scale, width: padded.width * scale, height: padded.height * scale).integral
        return source.cropping(to: rect)
    }

    func jpegBase64() -> String {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return "" }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        CGImageDestinationFinalize(destination)
        return (data as Data).base64EncodedString()
    }

    /// Whole screen as a small grey thumbnail, for "has it stopped changing" checks.
    func signature() -> [UInt8] {
        let width = 48, height = 30
        var pixels = [UInt8](repeating: 0, count: width * height)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
            context?.interpolationQuality = .low
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }

    /// A blinking caret shifts a downsampled cell by a few levels; real UI changes move far more.
    static func similar(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 16 }
    }
}

enum ScreenError: LocalizedError {
    case noDisplay
    var errorDescription: String? { "No display available to capture (check Screen Recording permission)" }
}

@MainActor
enum Screen {
    /// The model's copy; recognition and crops use the sharper full-size capture. At 1,024 px the model misread
    /// small text like prices in result lists.
    nonisolated static let maxEdge = 1280.0
    private static var cached: (filter: SCContentFilter, displayID: CGDirectDisplayID)?

    static func capture() async throws -> Shot {
        let displayID = CGMainDisplayID()
        let filter = try await filter(for: displayID)
        let bounds = CGDisplayBounds(displayID)
        let config = SCStreamConfiguration()
        config.width = Int(bounds.width)
        config.height = Int(bounds.height)
        config.showsCursor = true
        do {
            let full = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return await modelShot(full, frame: bounds)
        } catch {
            cached = nil
            throw error
        }
    }

    nonisolated static func modelShot(_ full: CGImage, frame: CGRect) async -> Shot {
        Shot(image: scaled(full, maxEdge: maxEdge) ?? full, frame: frame, full: full)
    }

    nonisolated static func scaled(_ image: CGImage, maxEdge: Double) -> CGImage? {
        let scale = min(1, maxEdge / Double(max(image.width, image.height)))
        guard scale < 1 else { return image }
        let width = Int((Double(image.width) * scale).rounded()), height = Int((Double(image.height) * scale).rounded())
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)
        context?.interpolationQuality = .high
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context?.makeImage()
    }

    static func filter(for displayID: CGDirectDisplayID) async throws -> SCContentFilter {
        if let cached, cached.displayID == displayID { return cached.filter }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw ScreenError.noDisplay }
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        if !me.isEmpty { cached = (filter, displayID) }
        return filter
    }
}
