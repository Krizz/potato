import CoreMedia
import CryptoKit
import Foundation
import VideoToolbox
import os

private let log = Logger(subsystem: "dev.overdive.Overdive", category: "phone")

/// Client for Resources/overdive-phone.jar (built from PhoneServer/), which runs on the phone as the shell user.
/// Each socket starts with a role byte ('c' control, 'v' video, 'u' UI) answered by one zero byte. Integers are big-endian.
/// Control: 'T' x1 y1 x2 y2 ms | 'K' count:u8 keycodes | 'X' length utf8, each answered by 0 (done) or 1 (rejected).
/// UI: signed length + JSON (negative for a preview), 0 refreshes, -1 clears a previous window.
/// Control 'P' id presses, 'I' id length utf8 types.
/// Video: kind:u8 length payload, where 'S' is device and video size, 'C' H.264 parameter sets and 'F' a frame.
final class PhoneServer: @unchecked Sendable {
    private let process = Process()
    private let queue = DispatchQueue(label: "dev.overdive.phone-control", qos: .userInitiated)
    private var control: Int32 = -1
    private var video: Int32 = -1

    private let lock = NSLock()
    private var frame: CVPixelBuffer?
    private var deviceSize = CGSize.zero
    private var signature: [UInt8] = []
    private var changedAt: ContinuousClock.Instant?
    private(set) var maps = AsyncStream<PhoneUIEvent> { $0.finish() }

    private var format: CMVideoFormatDescription?
    private var decoder: VTDecompressionSession?

    private init() {}

    static func start(adb: String, serial: String,
                      jar: URL? = Bundle.main.url(forResource: "overdive-phone", withExtension: "jar")) async throws -> PhoneServer {
        guard let jar else {
            throw PhoneError.failed("phone server not bundled")
        }
        let hash = SHA256.hash(data: try Data(contentsOf: jar)).prefix(6).map { String(format: "%02x", $0) }.joined()
        let remote = "/data/local/tmp/overdive-\(hash).jar"
        let socket = "overdive_\(UInt32.random(in: 0...UInt32.max))"
        if (try? await run(adb, ["-s", serial, "shell", "test -f \(remote)"])) == nil {
            try Task.checkCancellation()
            _ = try? await run(adb, ["-s", serial, "shell", "rm -f /data/local/tmp/overdive-*.jar"])
            _ = try await run(adb, ["-s", serial, "push", jar.path, remote])
        }
        try Task.checkCancellation()
        let server = PhoneServer()
        let process = server.process
        process.executableURL = URL(fileURLWithPath: adb)
        process.arguments = ["-s", serial, "shell", "CLASSPATH=\(remote) app_process / dev.overdive.Server \(socket)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            try await withForward(adb: adb, serial: serial, socket: socket) { port in
                server.control = try await connect(port: port, role: "c")
                if let video = open(port: port, role: UInt8(ascii: "v")) {
                    server.video = video
                    Thread { server.readVideo(video) }.start()
                }
                try Task.checkCancellation()
                if let ui = open(port: port, role: UInt8(ascii: "u")) {
                    server.maps = Self.readMaps(ui)
                }
            }
            try Task.checkCancellation()
        } catch {
            server.stop()
            throw error
        }
        return server
    }

    // Removing the listener leaves the established adb connections intact.
    static func withForward(adb: String, serial: String, socket: String, connect: (Int) async throws -> Void) async throws {
        let forward = ["-s", serial, "forward"]
        let result = try await run(adb, forward + ["tcp:0", "localabstract:\(socket)"])
        guard let port = Int(result.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw PhoneError.failed("adb forward")
        }
        let remove = forward + ["--remove", "tcp:\(port)"]
        do {
            try Task.checkCancellation()
            try await connect(port)
        } catch {
            _ = try? await run(adb, remove)
            throw error
        }
        _ = try await run(adb, remove)
    }

    func stop() {
        queue.async { [self] in
            if control >= 0 { Darwin.close(control) }
            control = -1
        }
        lock.withLock {
            if video >= 0 { shutdown(video, SHUT_RDWR) }
        }
        if process.isRunning { process.terminate() }
    }

    // MARK: Input

    func touch(from start: CGPoint, to end: CGPoint, ms: Int) async throws -> Bool {
        let values = [start.x, start.y, end.x, end.y].map { Int32($0.rounded()) } + [Int32(ms)]
        return try await send(Self.message("T", values.flatMap(Self.bytes)))
    }

    func keys(_ codes: [Int]) async throws -> Bool {
        try await send(Self.message("K", [UInt8(codes.count)] + codes.flatMap { Self.bytes(Int32($0)) }))
    }

    func type(_ text: String) async throws -> Bool {
        let utf8 = Array(text.utf8)
        return try await send(Self.message("X", Self.bytes(Int32(utf8.count)) + utf8))
    }

    func act(on id: Int32, text: String?) async throws -> Bool {
        let target = Self.bytes(id)
        guard let text else { return try await send(Self.message("P", target)) }
        let utf8 = Array(text.utf8)
        return try await send(Self.message("I", target + Self.bytes(Int32(utf8.count)) + utf8))
    }

    private static func readMaps(_ fd: Int32) -> AsyncStream<PhoneUIEvent> {
        AsyncStream(bufferingPolicy: .bufferingNewest(2)) { continuation in
            let socket = OSAllocatedUnfairLock(initialState: fd)
            continuation.onTermination = { _ in
                socket.withLock { if $0 >= 0 { shutdown($0, SHUT_RDWR) } }
            }
            Thread {
                defer {
                    socket.withLock { $0 = -1 }
                    Darwin.close(fd)
                    continuation.finish()
                }
                let decoder = JSONDecoder()
                while let header = Self.read(fd, 4) {
                    let length = Int(Int32(bitPattern: header.reduce(0) { $0 << 8 | UInt32($1) }))
                    if length == 0 { continuation.yield(.refreshing); continue }
                    if length == -1 { continuation.yield(.reset); continue }
                    let size = abs(length)
                    guard size <= 512 * 1024, let data = Self.read(fd, size),
                          let map = try? decoder.decode(PhoneMap.self, from: Data(data)) else { return }
                    continuation.yield(length > 0 ? .snapshot(map) : .preview(map))
                }
            }.start()
        }
    }

    private func send(_ message: [UInt8]) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard control >= 0, Self.write(control, message), let reply = Self.read(control, 1) else {
                    return continuation.resume(throwing: PhoneError.failed("phone server stopped"))
                }
                continuation.resume(returning: reply[0] == 0)
            }
        }
    }

    static func message(_ kind: Character, _ payload: [UInt8]) -> [UInt8] {
        [kind.asciiValue!] + payload
    }

    static func bytes(_ value: Int32) -> [UInt8] {
        withUnsafeBytes(of: value.bigEndian, Array.init)
    }

    // MARK: Video

    var isStreaming: Bool { lock.withLock { video >= 0 } }

    /// When the picture last changed; encoder refinements of a still screen don't count.
    var lastChange: ContinuousClock.Instant? { lock.withLock { changedAt } }

    func shot() async -> Shot? {
        guard let (buffer, size) = lock.withLock({ frame.map { ($0, deviceSize) } }) else { return nil }
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
        guard let image else { return nil }
        return await Screen.modelShot(image, frame: CGRect(origin: .zero, size: size))
    }

    private func readVideo(_ fd: Int32) {
        defer {
            lock.withLock { video = -1; frame = nil }
            if let decoder { VTDecompressionSessionInvalidate(decoder) }
            Darwin.close(fd)
        }
        while let header = Self.read(fd, 5) {
            let length = Int(header[1...].reduce(0) { $0 << 8 | UInt32($1) })
            guard length <= 32 << 20, let payload = Self.read(fd, length) else { return }
            switch header[0] {
            case UInt8(ascii: "S") where length == 16:
                let size = stride(from: 0, to: 8, by: 4).map { Int(payload[$0..<$0 + 4].reduce(0) { $0 << 8 | UInt32($1) }) }
                lock.withLock { deviceSize = CGSize(width: size[0], height: size[1]) }
            case UInt8(ascii: "C"): configure(payload)
            case UInt8(ascii: "F"): decode(payload)
            default: return
            }
        }
    }

    private func configure(_ config: [UInt8]) {
        let units = Self.nalUnits(config)
        guard let sps = units.first(where: { $0.first.map { $0 & 0x1F == 7 } ?? false }),
              let pps = units.first(where: { $0.first.map { $0 & 0x1F == 8 } ?? false }) else { return }
        var format: CMVideoFormatDescription?
        sps.withUnsafeBufferPointer { sps in
            pps.withUnsafeBufferPointer { pps in
                _ = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil, parameterSetCount: 2, parameterSetPointers: [sps.baseAddress!, pps.baseAddress!],
                    parameterSetSizes: [sps.count, pps.count], nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            }
        }
        guard let format else { return }
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        decoder = nil
        self.format = format
        let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
        VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                     imageBufferAttributes: attributes, outputCallback: nil, decompressionSessionOut: &decoder)
        if let decoder { VTSessionSetProperty(decoder, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue) }
    }

    private func decode(_ packet: [UInt8]) {
        guard let decoder, let format else { return }
        var avcc: [UInt8] = []
        avcc.reserveCapacity(packet.count + 16)
        for unit in Self.nalUnits(packet) { avcc += Self.bytes(Int32(unit.count)) + unit }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: avcc.count, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: avcc.count,
                                           flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block, avcc.withUnsafeBytes({
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: $0.count)
        }) == noErr else { return }
        var sample: CMSampleBuffer?
        var size = avcc.count
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
                                  sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
                                  sampleSizeArray: &size, sampleBufferOut: &sample)
        guard let sample else { return }
        // Without the asynchronous flag the handler runs before this call returns.
        VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { [self] status, _, image, _, _ in
            guard status == noErr, let image else { return }
            store(image)
        }
    }

    private func store(_ buffer: CVPixelBuffer) {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return }
        var grey = [UInt8](repeating: 0, count: 48 * 30)
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
            let row = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<30 {
                let pixels = (base + row * (y * height / 30)).assumingMemoryBound(to: UInt8.self)
                for x in 0..<48 {
                    let p = x * width / 48 * 4
                    grey[y * 48 + x] = UInt8((Int(pixels[p]) + 2 * Int(pixels[p + 1]) + Int(pixels[p + 2])) / 4)
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        let now = ContinuousClock.now
        lock.withLock {
            if signature.count != grey.count || !Shot.similar(signature, grey) { changedAt = now }
            signature = grey
            frame = buffer
        }
    }

    /// NAL units of an Annex B stream, without their 3- or 4-byte start codes.
    static func nalUnits(_ bytes: [UInt8]) -> [[UInt8]] {
        var units: [[UInt8]] = []
        var start = -1, i = 0
        while i + 2 < bytes.count {
            guard bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 else { i += 1; continue }
            if start >= 0 { units.append(Array(bytes[start..<(bytes[i - 1] == 0 ? i - 1 : i)])) }
            i += 3
            start = i
        }
        if start >= 0, start < bytes.count { units.append(Array(bytes[start...])) }
        return units
    }

    // MARK: Plumbing

    private static func run(_ adb: String, _ arguments: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: adb)
            process.arguments = arguments
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { process in
                let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                if process.terminationStatus == 0 {
                    continuation.resume(returning: text)
                } else {
                    continuation.resume(throwing: PhoneError.failed(text))
                }
            }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
    }

    /// adb accepts the local connection even before the phone listens, then hangs up, so retry until it answers.
    private static func connect(port: Int, role: Character) async throws -> Int32 {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let fd = open(port: port, role: role.asciiValue!) { return fd }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw PhoneError.timeout
    }

    private static func open(port: Int, role: UInt8) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        setTimeout(fd, seconds: 1)
        guard connected == 0, write(fd, [role]), read(fd, 1) == [0] else {
            Darwin.close(fd)
            return nil
        }
        // Video waits indefinitely on a still screen; control replies within a swipe's length.
        setTimeout(fd, seconds: role == UInt8(ascii: "c") ? 10 : 0)
        return fd
    }

    private static func setTimeout(_ fd: Int32, seconds: Int) {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    private static func write(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBytes { Darwin.send(fd, $0.baseAddress! + sent, $0.count - sent, 0) }
            guard n > 0 else { return false }
            sent += n
        }
        return true
    }

    private static func read(_ fd: Int32, _ count: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: count)
        var received = 0
        while received < count {
            let n = bytes.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + received, count - received, 0) }
            guard n > 0 else { return nil }
            received += n
        }
        return bytes
    }
}
