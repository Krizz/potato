import AVFoundation
import SoundAnalysis

/// Apple's built-in on-device sound classifier, used to keep clicks, typing and noise from reaching the model.
enum SoundCheck {
    struct Verdict {
        let isSpeech: Bool
        let speech: Double
        let top: String
    }

    private static let speechLabels: Set<String> = ["speech", "whispering", "shout", "yell"]

    static func classify(_ wav: Data) async -> Verdict {
        await Task.detached(priority: .userInitiated) { analyze(wav) }.value
    }

    private static func analyze(_ wav: Data) -> Verdict {
        let samples = SpeechGate.samples(wav)
        let rate = Double(SpeechGate.rate)
        // The classifier needs at least one full 1 s window; shorter clips are padded with silence.
        let padded = samples + [Int16](repeating: 0, count: max(0, SpeechGate.rate - samples.count))
        guard let buffer = SpeechGate.buffer(padded, rate: rate),
              let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) else {
            return Verdict(isSpeech: true, speech: 1, top: "unavailable")
        }

        // The default 3 s window is longer than most commands and would yield no result at all.
        request.windowDuration = CMTime(seconds: 1, preferredTimescale: CMTimeScale(rate))
        request.overlapFactor = 0.5
        let collector = Collector()
        let analyzer = SNAudioStreamAnalyzer(format: buffer.format)
        guard (try? analyzer.add(request, withObserver: collector)) != nil else {
            return Verdict(isSpeech: true, speech: 1, top: "unavailable")
        }
        analyzer.analyze(buffer, atAudioFramePosition: 0)
        analyzer.completeAnalysis()

        let speech = speechLabels.map { collector.best[$0] ?? 0 }.max() ?? 0
        let loudestOther = collector.best.filter { !speechLabels.contains($0.key) }.max { $0.value < $1.value }
        let top = collector.best.max { $0.value < $1.value }.map { "\($0.key) \(String(format: "%.2f", $0.value))" } ?? "nothing"
        // Only proper speech: confident, and stronger than any other sound (music, typing, clicks, TV, ...).
        let isSpeech = speech >= 0.6 && speech >= (loudestOther?.value ?? 0)
        return Verdict(isSpeech: isSpeech, speech: speech, top: top)
    }

    private final class Collector: NSObject, SNResultsObserving {
        var best: [String: Double] = [:]

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            for classification in result.classifications.prefix(10) {
                best[classification.identifier] = max(best[classification.identifier] ?? 0, classification.confidence)
            }
        }
    }
}
