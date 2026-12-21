import Foundation
import Vision

/// On-device text recognition, so the model gets exact positions for every visible label alongside the image.
actor TextReader {
    static let shared = TextReader()
    /// The first recognition loads Apple's model, which can take seconds; do it before the first task needs it.
    static func warmUp() {
        Task(priority: .utility) {
            let context = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            if let image = context?.makeImage() { _ = await shared.lines(in: image, width: 64, height: 32) }
        }
    }

    /// "label @x,y" per line, top to bottom, x,y the centre in the screenshot's own pixels.
    static func read(_ shot: Shot) async -> String? {
        let image = shot.full ?? shot.image
        let width = Double(shot.width), height = Double(shot.height)
        return await shared.lines(in: image, width: width, height: height)
    }

    /// Recognises on `image` and reports centres scaled to `width` × `height`, the screenshot the model sees.
    private func lines(in image: CGImage, width: Double, height: Double) -> String? {
        guard !Task.isCancelled else { return nil }
        let request = VNRecognizeTextRequest()
        // "fast" garbles small Mac UI text; "accurate" on the screenshot size takes about 0.1–0.25 s.
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: image).perform([request])
        let items = (request.results ?? []).compactMap { observation -> (text: String, x: Int, y: Int)? in
            guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.4 else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return nil }
            let box = observation.boundingBox
            return (String(text.prefix(40)), Int(box.midX * width), Int((1 - box.midY) * height))
        }
        .sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        guard !items.isEmpty else { return nil }
        // Sorted top to bottom, so a low cap silently drops the lower half of busy pages like search results.
        return items.prefix(160).map { "\($0.text) @\($0.x),\($0.y)" }.joined(separator: "\n")
    }
}
