import Foundation
import Network

struct WirelessADB {
    enum Failure: Error {
        case unreachable, refused, denied, pairing, connection

        static func diagnose(_ output: String, pairing: Bool, timedOut: Bool = false) -> Self {
            let text = output.lowercased()
            if text.contains("connection refused") { return .refused }
            if text.contains("operation not permitted") || text.contains("permission denied") { return .denied }
            if timedOut || ["timed out", "timeout", "unreachable", "no route to host", "host is down"].contains(where: text.contains) {
                return .unreachable
            }
            return pairing ? .pairing : .connection
        }
    }

    struct QR: Equatable {
        private static func token(_ length: Int) -> String {
            let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
            return String((0..<length).map { _ in alphabet.randomElement()! })
        }

        let name = "studio-" + token(10)
        let password = token(24)
        var payload: String { "WIFI:T:ADB;S:\(name);P:\(password);;" }
    }

    struct Endpoint: Equatable {
        let host: String
        let address: String

        init?(_ value: String) {
            let address = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let separator = address.lastIndex(of: ":") else { return nil }
            let host = String(address[..<separator])
            let port = address[address.index(after: separator)...]
            guard let number = UInt16(port), number > 0, port.allSatisfy(\.isNumber) else { return nil }
            if host.hasPrefix("["), host.hasSuffix("]") {
                guard IPv6Address(String(host.dropFirst().dropLast())) != nil else { return nil }
            } else {
                guard IPv4Address(host) != nil else { return nil }
            }
            self.host = host
            self.address = address
        }

        func matches(_ device: PhoneDevice, guid: String?) -> Bool {
            guard device.transport == .wifi else { return false }
            if let guid, device.serial.lowercased().hasPrefix(guid.lowercased() + "._adb-tls-connect._tcp") { return true }
            return device.serial.hasPrefix(host + ":")
        }

        static func resolved(_ addresses: [Data], port: Int) -> Endpoint? {
            for data in addresses where data.count >= MemoryLayout<sockaddr_in>.size {
                let address = data.withUnsafeBytes { $0.loadUnaligned(as: sockaddr_in.self) }
                guard address.sin_family == AF_INET else { continue }
                var ip = address.sin_addr
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                guard inet_ntop(AF_INET, &ip, &buffer, socklen_t(buffer.count)) != nil else { continue }
                return Endpoint("\(String(cString: buffer)):\(port)")
            }
            return nil
        }
    }

    @MainActor private final class Lookup: NSObject, @preconcurrency NetServiceDelegate {
        let service: NetService
        var result: Endpoint?

        init(name: String, type: String, timeout: TimeInterval) {
            service = NetService(domain: "local.", type: type + ".", name: name)
            super.init()
            service.delegate = self
            service.resolve(withTimeout: timeout)
        }

        func netServiceDidResolveAddress(_ sender: NetService) {
            result = Endpoint.resolved(sender.addresses ?? [], port: sender.port)
        }
    }

    static func pairingEndpoint(in services: String, name: String?) -> Endpoint? {
        endpoint(in: services, service: "_adb-tls-pairing._tcp", name: name)
    }

    private static func endpoint(in services: String, service: String, name: String?) -> Endpoint? {
        let matches = services.split(separator: "\n").compactMap { line -> Endpoint? in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 3, fields[1] == service || fields[1] == service + ".",
                  name.map({ fields[0].lowercased() == $0.lowercased() }) ?? fields[0].hasPrefix("adb-") else { return nil }
            return Endpoint(String(fields[2]))
        }
        return matches.count == 1 ? matches.first : nil
    }

    static func validCode(_ code: String) -> Bool {
        code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) }
    }

    let path: String

    func discover(name: String?) async throws -> Endpoint? {
        let services = try await run(["mdns", "services"], timeoutSeconds: 2)
        return Self.pairingEndpoint(in: services, name: name)
    }

    @MainActor
    func waitForService(name: String, type: String, until deadline: Date) async throws -> Endpoint? {
        guard deadline > Date() else { return nil }
        let lookup = Lookup(name: name, type: type, timeout: deadline.timeIntervalSinceNow)
        defer { lookup.service.stop() }
        while deadline.timeIntervalSinceNow > 0 {
            try Task.checkCancellation()
            if let result = lookup.result { return result }
            let services = try? await run(["mdns", "services"], timeoutSeconds: 2)
            if let services, let endpoint = Self.endpoint(in: services, service: type, name: name) {
                return endpoint
            }
            if let result = lookup.result { return result }
            try await Task.sleep(for: .seconds(min(1, max(0, deadline.timeIntervalSinceNow))))
        }
        return lookup.result
    }

    func pair(_ endpoint: Endpoint, password: String) async throws -> String? {
        let result = try await run(["pair", endpoint.address], input: password)
        guard result.contains("Successfully paired") else { throw Failure.diagnose(result, pairing: true) }
        guard let start = result.range(of: "[guid=")?.upperBound,
              let end = result[start...].firstIndex(of: "]") else { return nil }
        return String(result[start..<end])
    }

    func connect(_ endpoint: Endpoint) async throws {
        let result = try await run(["connect", endpoint.address])
        guard result.split(separator: "\n").contains(where: { $0.hasPrefix("connected to ") || $0.hasPrefix("already connected to ") }) else {
            throw Failure.diagnose(result, pairing: false)
        }
    }

    func connectPairedDevice(guid: String) async throws {
        if let endpoint = try await waitForService(name: guid, type: "_adb-tls-connect._tcp", until: Date().addingTimeInterval(3)) {
            try await connect(endpoint)
        }
    }

    private func run(_ arguments: [String], input: String? = nil, timeoutSeconds: Int = 15) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        // Pairing secrets belong on stdin, never in the process list.
        let pipe = Pipe()
        process.standardInput = pipe
        if let input { try pipe.fileHandleForWriting.write(contentsOf: Data((input + "\n").utf8)) }
        try pipe.fileHandleForWriting.close()
        try Task.checkCancellation()
        let started = ContinuousClock.now
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(timeoutSeconds), execute: timeout)
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            let data = await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    let data = output.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    continuation.resume(returning: data)
                }
            }
            try Task.checkCancellation()
            let result = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard process.terminationStatus == 0 else {
                if arguments.first == "mdns" { throw PhoneError.failed("Wireless debugging unavailable") }
                throw Failure.diagnose(result, pairing: arguments.first == "pair",
                                       timedOut: started.duration(to: .now) >= .seconds(timeoutSeconds))
            }
            return result
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}
