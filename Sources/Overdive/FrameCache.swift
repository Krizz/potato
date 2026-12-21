import AppKit
import CryptoKit

@MainActor
final class FrameCache {
    struct Analysis {
        let text: Task<String?, Never>
        let jpeg: Task<String, Never>

        func cancel() {
            text.cancel()
            jpeg.cancel()
        }
    }

    // A thumbnail can miss a changed price, a typed character or a selected control.
    private struct Key: Equatable {
        let frame: CGRect
        let width, height, stride, bits, modelWidth, modelHeight: Int
        let format: UInt32
        let pixels: SHA256.Digest

        static func make(_ shot: Shot) async -> Self? {
            let image = shot.full ?? shot.image
            guard let data = image.dataProvider?.data else { return nil }
            return Key(frame: shot.frame, width: image.width, height: image.height, stride: image.bytesPerRow,
                       bits: image.bitsPerPixel, modelWidth: shot.width, modelHeight: shot.height,
                       format: image.bitmapInfo.rawValue, pixels: SHA256.hash(data: data as Data))
        }
    }

    private var cached: (Key, Analysis)?
    private var preparedControls: (pid: pid_t, at: ContinuousClock.Instant, task: Task<AXReader.Snapshot, Never>)?
    private var revision = 0

    func clear() {
        revision += 1
        cached?.1.cancel()
        cached = nil
        preparedControls?.task.cancel()
        preparedControls = nil
    }

    func analyze(_ shot: Shot, preparingFor pid: pid_t? = nil, recognizeText: Bool = true) async throws -> Analysis {
        try Task.checkCancellation()
        if !recognizeText {
            clear()
            return Analysis(text: Task { nil }, jpeg: Task.detached { shot.jpegBase64() })
        }
        revision += 1
        let current = revision
        let key = await Key.make(shot)
        guard current == revision, !Task.isCancelled else { throw CancellationError() }
        if let key, let cached, cached.0 == key { return cached.1 }
        clear()
        if let pid, key != nil {
            let frame = shot.frame
            preparedControls = (pid, .now, Task.detached { AXReader.snapshot(pid: pid, within: frame) })
        }
        let analysis = Analysis(text: Task { await TextReader.read(shot) },
                                jpeg: Task.detached { Task.isCancelled ? "" : shot.jpegBase64() })
        cached = key.map { ($0, analysis) }
        return analysis
    }

    func controls(pid: pid_t?, frame: CGRect) -> Task<AXReader.Snapshot, Never> {
        let prepared = preparedControls
        preparedControls = nil
        return Task.detached {
            guard let pid else { return AXReader.Snapshot() }
            if let prepared, prepared.pid == pid, ContinuousClock.now - prepared.at < .seconds(2) {
                let snapshot = await prepared.task.value
                if let window = snapshot.window, AXReader.stillFocused(window, pid: pid) { return snapshot }
            }
            return AXReader.snapshot(pid: pid, within: frame)
        }
    }
}
