import AppKit
import os

private let log = Logger(subsystem: "dev.overdive.Overdive", category: "phone")

enum PhoneError: LocalizedError {
    case noADB, noDevice, timeout, failed(String), badImage, rejected

    var errorDescription: String? {
        switch self {
        case .noADB: "adb not found (brew install android-platform-tools)"
        case .noDevice: "Connect an Android phone over USB or Wi-Fi in Setup → Extras."
        case .timeout: "adb timed out"
        case let .failed(output): "adb failed: \(output.prefix(200))"
        case .badImage: "Could not decode the phone screenshot"
        case .rejected: "Android rejected the input"
        }
    }
}

enum ADB {
    /// Looked up each time, so installing adb while potato runs needs no relaunch.
    static var path: String? {
        [
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb",
        ].first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

// One binary-safe, non-PTY shell per phone task. A failed input must never be replayed.
final class ADBSession: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let queue = DispatchQueue(label: "dev.overdive.adb", qos: .userInitiated)

    init(path: String, arguments: [String]) throws {
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
    }

    func close() {
        if process.isRunning { process.terminate() }
    }

    func run(_ command: String, timeout: TimeInterval = 10) async throws -> Data {
        guard !command.utf8.contains(0) else { throw PhoneError.failed("Invalid input") }
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    let killer = DispatchWorkItem { [weak self] in self?.close() }
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                    defer { killer.cancel() }
                    do {
                        guard process.isRunning else { throw PhoneError.noDevice }
                        let marker = UUID().uuidString
                        let line = "(\(command)) </dev/null; printf '\\n\(marker)%03d\\n' \"$?\"\n"
                        try input.fileHandleForWriting.write(contentsOf: Data(line.utf8))
                        let prefix = Data("\n\(marker)".utf8)
                        var data = Data()
                        while data.count <= 100_000_000 {
                            let chunk = output.fileHandleForReading.availableData
                            guard !chunk.isEmpty else { throw PhoneError.timeout }
                            data.append(chunk)
                            let end = data.suffix(prefix.count + 4)
                            guard end.count == prefix.count + 4, end.starts(with: prefix), end.last == 10 else { continue }
                            guard end.dropLast().suffix(3).elementsEqual("000".utf8) else {
                                throw PhoneError.failed("Android command failed")
                            }
                            data.removeLast(end.count)
                            continuation.resume(returning: data)
                            return
                        }
                        close()
                        throw PhoneError.badImage
                    } catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { self.close() }
    }
}

struct PhoneDevice: Equatable {
    let serial: String
    let model: String

    enum Transport: String {
        case usb = "USB", wifi = "Wi-Fi", emulator = "Emulator"
    }

    var transport: Transport {
        if serial.hasPrefix("emulator-") { return .emulator }
        return serial.contains(":") || serial.contains("._adb-tls-connect._tcp") ? .wifi : .usb
    }
}

enum PhoneConnection: Equatable {
    case checking, missingADB, disconnected, unauthorized, offline, failed
    case connected(PhoneDevice)

    var status: String {
        switch self {
        case .checking: "Looking for a phone…"
        case .missingADB: "adb not found: brew install android-platform-tools"
        case .disconnected: "No phone connected · USB or Wi-Fi"
        case .unauthorized: "Unlock your phone and allow debugging for this Mac"
        case .offline: "Phone offline. Check Wi-Fi or reconnect the cable."
        case .failed: "Couldn’t reach adb. Retrying…"
        case let .connected(device): "\(device.model) · \(device.transport.rawValue)"
        }
    }

    var device: PhoneDevice? {
        if case let .connected(device) = self { return device }
        return nil
    }
}

struct PhoneListing {
    private(set) var devices: [PhoneDevice] = []
    private var fallback = PhoneConnection.disconnected

    init(_ listing: String) {
        for line in listing.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 2 else { continue }
            switch fields[1] {
            case "device":
                let model = fields.first { $0.hasPrefix("model:") }?.dropFirst(6).replacingOccurrences(of: "_", with: "-")
                let device = PhoneDevice(serial: String(fields[0]), model: model ?? "Android phone")
                devices.append(device)
            case "unauthorized": fallback = .unauthorized
            case "offline" where fallback == .disconnected: fallback = .offline
            default: break
            }
        }
    }

    func status(for connection: PhoneConnection) -> String {
        guard let active = connection.device, active.transport == .usb else { return connection.status }
        let wireless = devices.filter { $0.transport == .wifi }
        if wireless.contains(where: { $0.serial.hasPrefix("adb-\(active.serial)-") }) {
            return "\(active.model) · USB + Wi-Fi"
        }
        guard let other = wireless.first else { return connection.status }
        return "\(connection.status) · \(other.model) on Wi-Fi"
    }

    func connection(preferred: String? = nil, inUse: Bool = false) -> PhoneConnection {
        if let current = devices.first(where: { $0.serial == preferred }) {
            // A second transport should never redirect a command already in flight.
            if !inUse, current.transport == .wifi,
               let usb = devices.first(where: { $0.transport == .usb && current.serial.hasPrefix("adb-\($0.serial)-") }) {
                return .connected(usb)
            }
            return .connected(current)
        }
        if let device = devices.first(where: { $0.transport == .usb }) ?? devices.first {
            return .connected(device)
        }
        return fallback
    }
}

struct ADBDeviceStream {
    private var buffer = Data()

    mutating func append(_ chunk: Data) throws -> [String] {
        buffer.append(chunk)
        var listings: [String] = []
        // Each track-devices snapshot starts with its byte count in four hex digits, including 0000 on unplug.
        while buffer.count >= 4 {
            guard let size = Int(String(decoding: buffer.prefix(4), as: UTF8.self), radix: 16), size >= 0 else {
                throw PhoneError.failed("Invalid adb device list")
            }
            guard buffer.count >= 4 + size else { break }
            listings.append(String(decoding: buffer.dropFirst(4).prefix(size), as: UTF8.self))
            buffer.removeFirst(4 + size)
        }
        return listings
    }
}

@MainActor @Observable
final class Phone {
    var enabled = UserDefaults.standard.bool(forKey: "phoneControl") {
        didSet {
            guard enabled != oldValue else { return }
            UserDefaults.standard.set(enabled, forKey: "phoneControl")
            if enabled { startMonitoring() } else { stopMonitoring() }
        }
    }
    private(set) var connection = PhoneConnection.checking {
        didSet {
            if oldValue.device?.serial != connection.device?.serial {
                launchable = nil
                jpegSupported = nil
                videoUnsupported = false
                stopSession()
                if connection.device != nil { log.info("Android device connected") }
            }
            onStatusChange?(status)
        }
    }
    var onStatusChange: ((String) -> Void)?
    var status: String { listing.status(for: connection) }
    var onTouch: (() -> Void)?
    private(set) var listing = PhoneListing("")
    private var tracker: Process?
    private var stream = ADBDeviceStream()
    private var retry: Task<Void, Never>?
    private var launchable: [String]?
    private var touchMonitor: Process?
    private var session: ADBSession?
    private var jpegSupported: Bool?
    private var motion: PhoneMotion?
    private var server: PhoneServer?
    let controls = PhoneControls()
    private var videoUnsupported = false
    private var action: (began: ContinuousClock.Instant, at: ContinuousClock.Instant, delay: Duration)?
    var availableDevice: PhoneDevice? { enabled ? connection.device : nil }
    private var isArmed: Bool { touchMonitor?.isRunning == true }

    func perform(_ steps: [PhoneStep], seen: PhoneMap) async throws -> String {
        guard let server, isArmed else { throw PhoneError.noDevice }
        return try await controls.run(steps, seen: seen) { id, text in
            guard self.server === server, self.isArmed else { throw PhoneError.noDevice }
            try await self.inject(server, typing: text != nil) { try await server.act(on: id, text: text) }
            return true
        }
    }

    func startMonitoring() {
        guard enabled, tracker == nil else { return }
        guard let path = ADB.path else { return retryMonitoring(.missingADB) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["track-devices", "-l"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        stream = ADBDeviceStream()
        tracker = process
        output.fileHandleForReading.readabilityHandler = { [weak self, weak process] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async { [weak self, weak process] in
                guard let self, let process, self.tracker === process else { return }
                guard !chunk.isEmpty, let listings = try? self.stream.append(chunk) else {
                    return self.retryMonitoring(.failed)
                }
                for listing in listings {
                    self.listing = PhoneListing(listing)
                    self.connection = self.listing.connection(preferred: self.connection.device?.serial, inUse: self.isArmed)
                }
            }
        }
        do { try process.run() } catch { retryMonitoring(.failed) }
    }

    private func retryMonitoring(_ status: PhoneConnection) {
        stopMonitoring(status)
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.startMonitoring()
        }
    }

    func stopMonitoring(_ status: PhoneConnection = .checking) {
        retry?.cancel()
        retry = nil
        if let tracker {
            (tracker.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            if tracker.isRunning { tracker.terminate() }
            self.tracker = nil
        }
        listing = PhoneListing("")
        connection = status
    }

    private func adb(_ command: String, timeout: TimeInterval = 10) async throws -> Data {
        try Task.checkCancellation()
        guard isArmed, let device = connection.device, let path = ADB.path else { throw PhoneError.noDevice }
        if session == nil {
            session = try ADBSession(path: path, arguments: ["-s", device.serial, "shell", "-T", "sh"])
        }
        guard let session else { throw PhoneError.noDevice }
        do {
            let output = try await session.run(command, timeout: timeout)
            try Task.checkCancellation()
            guard self.session === session else { throw PhoneError.noDevice }
            return output
        } catch PhoneError.failed(let message) {
            throw PhoneError.failed(message)
        } catch {
            if self.session === session {
                session.close()
                self.session = nil
            }
            throw error
        }
    }

    private func shell(_ command: String) async throws {
        try Task.checkCancellation()
        let began = ContinuousClock.now
        let typing = command.hasPrefix("input text ")
        if command.hasPrefix("input swipe "), !videoUnsupported, motion == nil,
           isArmed, let device = connection.device, let path = ADB.path {
            motion = try? PhoneMotion(path: path, serial: device.serial)
        }
        do {
            _ = try await adb(command)
        } catch {
            if !Task.isCancelled {
                motion?.stop()
                motion = nil
            }
            throw error
        }
        action = (began, .now, typing ? .milliseconds(110) : .milliseconds(350))
    }

    /// Uses the phone server once it's running, otherwise `input`. A failed injection is never replayed.
    private func inject(_ fallback: String, server direct: (PhoneServer) async throws -> Bool) async throws {
        guard let server else { return try await shell(fallback) }
        try await inject(server, typing: fallback.hasPrefix("input text ")) { try await direct(server) }
    }

    private func inject(_ server: PhoneServer, typing: Bool, perform: () async throws -> Bool) async throws {
        try Task.checkCancellation()
        let began = ContinuousClock.now
        let injected: Bool
        do {
            injected = try await perform()
        } catch {
            if self.server === server, !(error is CancellationError) {
                controls.stop()
                server.stop()
                self.server = nil
            }
            throw error
        }
        try Task.checkCancellation()
        guard self.server === server else { throw PhoneError.noDevice }
        action = (began, .now, typing ? .milliseconds(110) : .milliseconds(350))
        guard injected else { throw PhoneError.rejected }
    }

    func settle(beforeNextInput: Bool = false) async throws {
        guard let action else {
            if !beforeNextInput {
                motion?.stop()
                motion = nil
            }
            return
        }
        if beforeNextInput, action.delay < .milliseconds(250) { return }
        self.action = nil
        let limit = beforeNextInput ? min(action.delay, .milliseconds(250)) : action.delay
        if let server, server.isStreaming || controls.current != nil {
            try await PhoneMotion.wait(after: action.began, limit: action.at - action.began + limit, controls: controls) {
                server.lastChange
            }
        } else if let motion {
            try await motion.wait(after: action.at, limit: limit)
            try Task.checkCancellation()
            if motion.unsupported { videoUnsupported = true }
            if !beforeNextInput || videoUnsupported {
                motion.stop()
                if self.motion === motion { self.motion = nil }
            }
        } else {
            try await Task.sleep(until: action.at + limit)
        }
    }

    func screenshot() async throws -> Shot {
        let started = ContinuousClock.now
        if let shot = await server?.shot() {
            log.info("streamed screenshot \(shot.frame.width)x\(shot.frame.height) in \(ContinuousClock.now - started, privacy: .public)")
            return shot
        }
        var full: CGImage?
        if jpegSupported != false {
            if let data = try? await adb("screencap -j") {
                full = try? await Self.decodeJPEG(data)
            }
            try Task.checkCancellation()
            guard isArmed else { throw PhoneError.noDevice }
            jpegSupported = full != nil
        }
        if full == nil { full = try await Self.decodeRaw(adb("screencap")) }
        guard let full else { throw PhoneError.badImage }
        let shot = await Screen.modelShot(full, frame: CGRect(x: 0, y: 0, width: full.width, height: full.height))
        log.info("screenshot \(full.width)x\(full.height) in \(ContinuousClock.now - started, privacy: .public)")
        return shot
    }

    private nonisolated static func decodeJPEG(_ data: Data) async throws -> CGImage {
        guard data.starts(with: [0xFF, 0xD8]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw PhoneError.badImage }
        return image
    }

    nonisolated static func decodeRaw(_ data: Data) async throws -> CGImage {
        guard data.count > 16 else { throw PhoneError.badImage }
        func word(_ offset: Int) -> Int { Int(data.subdata(in: offset..<offset + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }) }
        let width = word(0), height = word(4), format = word(8)
        guard width > 0, height > 0, width <= 16384, height <= 16384 else { throw PhoneError.badImage }
        let header = data.count - width * height * 4
        guard [12, 16].contains(header), [1, 2].contains(format),
              let provider = CGDataProvider(data: data.subdata(in: header..<data.count) as CFData),
              let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { throw PhoneError.badImage }
        return image
    }

    func elements(for shot: Shot) async throws -> String {
        if let map = try await controls.snapshot(timeout: .milliseconds(450)) {
            let list = map.describe(shot)
            return list.isEmpty ? "No labelled elements found; use the screenshot." : list
        }
        if controls.isListening {
            guard let preview = controls.recent() else { return "Controls are refreshing. Use the screenshot." }
            return "These recent controls are awaiting refresh.\n" + preview.describe(shot, preview: true)
        }
        // The non-PTY shell has no /dev/tty, and UIAutomator can reopen a pipe but not adb's socket.
        let data = try await adb("set -o pipefail; uiautomator dump /proc/self/fd/1 | cat", timeout: 8)
        var xml = String(decoding: data, as: UTF8.self)
        if let end = xml.range(of: "</hierarchy>") { xml = String(xml[..<end.upperBound]) }
        let parser = UIParser(scale: Double(shot.width) / shot.frame.width)
        let xmlParser = XMLParser(data: Data(xml.utf8))
        xmlParser.delegate = parser
        xmlParser.parse()
        guard !parser.lines.isEmpty else { return "No labelled elements found; use the screenshot." }
        return parser.lines.prefix(80).joined(separator: "\n")
    }

    // MARK: Input

    /// Some controls ignore taps when down and up have identical timestamps.
    func tap(_ point: CGPoint, count: Int) async throws {
        let x = Int(point.x), y = Int(point.y)
        let press = "input swipe \(x) \(y) \(x) \(y) 80"
        try await inject(count >= 2 ? "\(press); \(press)" : press) { server in
            for press in 0..<(count >= 2 ? 2 : 1) {
                // Android ignores a second tap that lands within 40 ms of the first one's release.
                if press > 0 { try await Task.sleep(for: .milliseconds(60)) }
                guard try await server.touch(from: point, to: point, ms: 80) else { return false }
            }
            return true
        }
    }

    func longPress(_ point: CGPoint) async throws {
        try await swipe(from: point, to: point, ms: 600)
    }

    func swipe(from start: CGPoint, to end: CGPoint, ms: Int = 300) async throws {
        try await inject("input swipe \(Int(start.x)) \(Int(start.y)) \(Int(end.x)) \(Int(end.y)) \(ms)") {
            try await $0.touch(from: start, to: end, ms: ms)
        }
    }

    /// Positive amounts scroll content down, i.e. the finger moves up.
    func scroll(at point: CGPoint, amount: Int, screenHeight: Double) async throws {
        let distance = min(abs(Double(amount)) * screenHeight / 25, screenHeight * 0.6)
        let dy = amount > 0 ? -distance : distance
        let endY = min(max(point.y + dy, screenHeight * 0.05), screenHeight * 0.95)
        try await swipe(from: point, to: CGPoint(x: point.x, y: endY), ms: 250)
    }

    func key(_ combo: String) async throws -> Bool {
        let codes = combo.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }.map(Self.keyCode)
        guard !codes.isEmpty, !codes.contains(nil) else { return false }
        let names = codes.compactMap { $0 }.map(String.init).joined(separator: " ")
        try await inject(codes.count == 1 ? "input keyevent \(names)" : "input keycombination \(names)") {
            try await $0.keys(codes.compactMap { $0 })
        }
        return true
    }

    func type(_ text: String) async throws -> Bool {
        guard text.allSatisfy({ $0.isASCII }) else { return false }
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            try Task.checkCancellation()
            if index > 0 { try await inject("input keyevent 66") { try await $0.keys([66]) } }
            guard !line.isEmpty else { continue }
            // `input text` reads %s as a space; the single quotes stop the device shell from expanding anything.
            let escaped = line.replacingOccurrences(of: "'", with: "'\\''").replacingOccurrences(of: " ", with: "%s")
            try await inject("input text '\(escaped)'") { try await $0.type(line) }
        }
        return true
    }

    func open(_ target: String) async throws -> String {
        let target = target.trimmingCharacters(in: .whitespaces)
        if target.contains("://") || (target.contains(".") && !target.contains(" ")) {
            let url = target.contains("://") ? target : "https://\(target)"
            try await shell("am start -a android.intent.action.VIEW -d '\(url.replacingOccurrences(of: "'", with: ""))'")
            return "ok"
        }
        if launchable == nil {
            let data = try await adb("cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER")
            launchable = String(decoding: data, as: UTF8.self).split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains("/") }
        }
        guard let component = Self.bestMatch(for: target, in: launchable ?? []) else {
            return "error: no app matching \"\(target)\"; open it from the home screen or app drawer instead"
        }
        try await shell("am start -n '\(component)'")
        return "ok, opened \(component.split(separator: "/").first ?? "")"
    }

    /// Apps whose package names don't contain the name people call them by.
    private static let knownPackages: [String: [String]] = [
        "gmail": ["com.google.android.gm"],
        "play store": ["com.android.vending"], "google play": ["com.android.vending"],
        "phone": ["com.samsung.android.dialer", "com.google.android.dialer", "com.android.dialer"],
        "dialer": ["com.samsung.android.dialer", "com.google.android.dialer", "com.android.dialer"],
        "messages": ["com.samsung.android.messaging", "com.google.android.apps.messaging"],
        "maps": ["com.google.android.apps.maps"], "google maps": ["com.google.android.apps.maps"],
        "photos": ["com.google.android.apps.photos"], "google photos": ["com.google.android.apps.photos"],
        "contacts": ["com.samsung.android.app.contacts", "com.google.android.contacts"],
        "clock": ["com.sec.android.app.clockpackage", "com.google.android.deskclock"],
        "calendar": ["com.samsung.android.calendar", "com.google.android.calendar"],
        "files": ["com.sec.android.app.myfiles", "com.google.android.apps.nbu.files"],
        "my files": ["com.sec.android.app.myfiles"],
        "internet": ["com.sec.android.app.sbrowser"], "samsung internet": ["com.sec.android.app.sbrowser"],
        "google": ["com.google.android.googlequicksearchbox"],
        "store": ["com.sec.android.app.samsungapps"], "galaxy store": ["com.sec.android.app.samsungapps"],
    ]

    static func bestMatch(for name: String, in components: [String]) -> String? {
        let words = name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard !words.isEmpty else { return nil }
        for package in knownPackages[words.joined(separator: " ")] ?? [] {
            if let component = components.first(where: { $0.hasPrefix(package + "/") }) { return component }
        }
        func score(_ component: String) -> Int {
            let segments = component.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            var total = 0
            for word in words {
                if segments.contains(word) {
                    total += 3
                } else if segments.contains(where: { $0.commonPrefix(with: word).count >= min(5, word.count) }) {
                    total += 2
                } else {
                    return 0
                }
            }
            return total
        }
        let ranked = components.map { ($0, score($0)) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
        return ranked.first?.0
    }

    private static func keyCode(_ name: String) -> Int? {
        let named: [String: Int] = [
            "back": 4, "home": 3, "recents": 187, "app_switch": 187, "overview": 187,
            "enter": 66, "return": 66, "delete": 67, "backspace": 67, "forwarddelete": 112,
            "tab": 61, "escape": 111, "esc": 111, "space": 62, "search": 84, "menu": 82,
            "up": 19, "down": 20, "left": 21, "right": 22,
            "volume_up": 24, "volume_down": 25, "volumeup": 24, "volumedown": 25,
            "ctrl": 113, "control": 113, "shift": 59, "alt": 57, "option": 57, "cmd": 117, "meta": 117,
        ]
        if let code = named[name] { return code }
        if name.count == 1, let scalar = name.unicodeScalars.first {
            if ("a"..."z").contains(name) { return 29 + Int(scalar.value - 97) }
            if ("0"..."9").contains(name) { return 7 + Int(scalar.value - 48) }
        }
        if name.hasPrefix("keycode_") { return Int(name.dropFirst(8)) }
        return Int(name)
    }

    // MARK: Takeover

    /// `getevent` only sees physical input devices; adb-injected events never appear there.
    func startSession(for device: PhoneDevice) -> Bool {
        stopSession()
        guard availableDevice == device, let path = ADB.path else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["-s", device.serial, "shell", "getevent", "-l"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self, weak process] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let text = String(decoding: data, as: UTF8.self)
            guard text.contains("EV_KEY") || text.contains("ABS_MT_TRACKING_ID") || text.contains("BTN_TOUCH") else { return }
            handle.readabilityHandler = nil
            Task { @MainActor [weak self, weak process] in
                guard let process, self?.touchMonitor === process else { return }
                self?.onTouch?()
            }
        }
        do { try process.run() } catch { return false }
        touchMonitor = process
        let serial = device.serial
        controls.start { [weak self] in
            let server = try? await PhoneServer.start(adb: path, serial: serial)
            guard let server else {
                if !Task.isCancelled { log.error("phone server unavailable; using adb input and screencap") }
                return nil
            }
            guard let self, !Task.isCancelled, self.touchMonitor === process else {
                server.stop()
                return nil
            }
            self.server = server
            return server.maps
        }
        return true
    }

    func stopSession() {
        controls.stop()
        server?.stop()
        server = nil
        motion?.stop()
        motion = nil
        action = nil
        session?.close()
        session = nil
        if let touchMonitor, touchMonitor.isRunning { touchMonitor.terminate() }
        touchMonitor = nil
        if let device = connection.device, device.transport == .wifi {
            let next = listing.connection(preferred: device.serial)
            if next != connection { connection = next }
        }
    }
}

private final class UIParser: NSObject, XMLParserDelegate {
    var lines: [String] = []
    private let scale: Double
    private var seen = Set<String>()

    init(scale: Double) { self.scale = scale }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        guard elementName == "node" else { return }
        let text = attributes["text"] ?? "", description = attributes["content-desc"] ?? ""
        let identifier = (attributes["resource-id"] ?? "").split(separator: "/").last.map(String.init) ?? ""
        let tappable = attributes["clickable"] == "true" || attributes["long-clickable"] == "true"
        let label = !text.isEmpty ? text : (!description.isEmpty ? description : (tappable ? identifier : ""))
        guard !label.isEmpty else { return }

        let numbers = (attributes["bounds"] ?? "").split(whereSeparator: { !$0.isNumber }).compactMap { Double($0) }
        guard numbers.count == 4 else { return }
        let x = Int(((numbers[0] + numbers[2]) / 2 * scale).rounded())
        let y = Int(((numbers[1] + numbers[3]) / 2 * scale).rounded())
        var traits = [(attributes["class"] ?? "").split(separator: ".").last.map(String.init) ?? "View"]
        if tappable { traits.append("tappable") }
        if attributes["scrollable"] == "true" { traits.append("scrollable") }
        if attributes["focused"] == "true" { traits.append("focused") }
        if attributes["checked"] == "true" { traits.append("checked") }
        let line = "\"\(label.prefix(60))\" [\(traits.joined(separator: ", "))] at \(x),\(y)"
        if seen.insert(line).inserted { lines.append(line) }
    }
}
