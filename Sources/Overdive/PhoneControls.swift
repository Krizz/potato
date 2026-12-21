import Foundation

struct PhoneMap: Decodable, Sendable {
    struct Control: Decodable, Sendable {
        let id: Int32
        let label, role, state: String
        let focused: Bool
        let x, y: Int
    }

    struct Line: Decodable, Sendable {
        let text: String
        let x, y: Int

        init(from decoder: Decoder) throws {
            var values = try decoder.unkeyedContainer()
            text = try values.decode(String.self)
            x = try values.decode(Int.self)
            y = try values.decode(Int.self)
        }
    }

    let app: String
    let controls: [Control]
    let lines: [Line]
    let truncated: Bool

    var enoughText: Bool {
        !truncated && !controls.isEmpty && lines.count + controls.filter { !$0.label.isEmpty }.count >= 5
    }

    func describe(_ shot: Shot, preview: Bool = false) -> String {
        func point(_ x: Int, _ y: Int) -> String {
            let px = Int((Double(x) * Double(shot.width) / shot.frame.width).rounded())
            let py = Int((Double(y) * Double(shot.height) / shot.frame.height).rounded())
            return "@\(px),\(py)"
        }
        let items = controls.enumerated().map { index, c in
            let detail = [c.role, c.state, c.focused ? "focused" : ""].filter { !$0.isEmpty }.joined(separator: " ")
            let label = "[\(index)] \(detail) “\(c.label)”"
            return preview ? label : "\(label) \(point(c.x, c.y))"
        }
        if preview { return items.joined(separator: "\n") }
        return (items + lines.map { "\($0.text) \(point($0.x, $0.y))" }).joined(separator: "\n")
    }
}

enum PhoneStep: Equatable {
    case press(Int)
    case pressLabel(String)
    case waitFor(String)
    case type(String)

    static func parse(_ raw: Any?) -> [PhoneStep]? {
        guard let items = raw as? [[String: Any]], (1...6).contains(items.count) else { return nil }
        var result: [PhoneStep] = []
        for item in items {
            guard item.count == 1 else { return nil }
            if result.isEmpty {
                guard let number = item["control"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      let index = Int(exactly: number), (0..<80).contains(index) else { return nil }
                result.append(.press(index))
            } else if let value = item["type"] as? String, !value.isEmpty, value.utf8.count <= 256,
                      value.utf8.allSatisfy({ (32...126).contains($0) }), result.last?.isPress == true {
                result.append(.type(value))
            } else if let label = (item["press"] ?? item["wait_for"]) as? String,
                      !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, label.count <= 96 {
                result.append(item["press"] != nil ? .pressLabel(label) : .waitFor(label))
            } else {
                return nil
            }
        }
        return result
    }

    private var isPress: Bool {
        switch self {
        case .press, .pressLabel: true
        default: false
        }
    }
}

enum PhoneUIEvent: Sendable {
    case refreshing, reset
    case snapshot(PhoneMap), preview(PhoneMap)
}

@MainActor
final class PhoneControls {
    private var listener: Task<Void, Never>?
    var isListening: Bool { listener != nil }
    private var sleeper: Task<Void, Never>?
    private(set) var current: PhoneMap?
    private var preview: (map: PhoneMap, expires: ContinuousClock.Instant)?
    private(set) var changedAt: ContinuousClock.Instant?
    private var revision = 0

    func recent(at time: ContinuousClock.Instant = .now) -> PhoneMap? {
        guard let preview, time < preview.expires else { return nil }
        return preview.map
    }

    func start(_ connect: @escaping @MainActor () async -> AsyncStream<PhoneUIEvent>?) {
        stop()
        listener = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let events = await connect()
            guard !Task.isCancelled else { return }
            guard let maps = events else { self?.stop(); return }
            for await event in maps {
                guard let self, !Task.isCancelled else { return }
                self.receive(event)
                self.sleeper?.cancel()
            }
            if !Task.isCancelled { self?.stop() }
        }
    }

    private func receive(_ event: PhoneUIEvent) {
        switch event {
        case .snapshot(let map):
            preview = nil
            current = map.app.isEmpty ? nil : map
            revision += 1
        case .reset:
            changedAt = .now
            preview = nil
            current = nil
        case .refreshing:
            changedAt = .now
            if let current, !current.controls.isEmpty {
                preview = (current, .now + .milliseconds(750))
            }
            current = nil
        case .preview(let map):
            preview = map.controls.isEmpty ? nil : (map, .now + .milliseconds(750))
            current = nil
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        sleeper?.cancel()
        sleeper = nil
        current = nil
        preview = nil
        revision = 0
        changedAt = nil
    }

    func waitForObservation() async throws {
        _ = try await snapshot(timeout: revision == 0 && recent() == nil ? .milliseconds(450) : .milliseconds(140))
    }

    func snapshot(timeout: Duration) async throws -> PhoneMap? {
        try await wait(until: .now + timeout) { _ in true }
    }

    private func wait(until deadline: ContinuousClock.Instant, matching: (PhoneMap) throws -> Bool) async throws -> PhoneMap? {
        while listener != nil {
            try Task.checkCancellation()
            if let current, try matching(current) { return current }
            guard ContinuousClock.now < deadline else { break }
            let timer = Task<Void, Never> { try? await Task.sleep(until: deadline) }
            sleeper = timer
            await withTaskCancellationHandler { await timer.value } onCancel: { timer.cancel() }
            sleeper = nil
        }
        return nil
    }

    enum Failure: String, LocalizedError {
        case changed = "Phone target changed or is no longer available"
        case ambiguous = "Several phone controls match this label"
        case missing = "Expected phone control did not appear"
        case field = "Typing requires a focused text field"
        case rejected = "Android could not confirm the action"
        var errorDescription: String? { rawValue }
    }

    func run(_ steps: [PhoneStep], seen: PhoneMap,
             act: (Int32, String?) async throws -> Bool) async throws -> String {
        var after = -1
        var field: Int32?
        for (index, step) in steps.enumerated() {
            do {
                try Task.checkCancellation()
                var target: PhoneMap.Control?
                let snapshot = try await wait(until: .now + .seconds(2)) { map in
                    guard map.app == seen.app, !map.app.isEmpty else { throw Failure.changed }
                    guard revision > after else { return false }
                    switch step {
                    case .press(let number):
                        guard seen.controls.indices.contains(number) else { throw Failure.changed }
                        target = map.controls.first { $0.id == seen.controls[number].id }
                        guard target != nil else { throw Failure.changed }
                    case .pressLabel(let label), .waitFor(let label):
                        guard !map.truncated else { throw Failure.changed }
                        let matches = map.controls.filter { $0.label.caseInsensitiveCompare(label) == .orderedSame }
                        guard matches.count <= 1 else { throw Failure.ambiguous }
                        target = matches.first
                    case .type:
                        guard let field else { throw Failure.changed }
                        target = map.controls.first { $0.id == field && $0.role == "field" && $0.focused }
                    }
                    return target != nil
                }
                guard snapshot != nil, let target else { throw Failure.missing }
                if case .waitFor = step { continue }
                if index + 1 < steps.count, case .type = steps[index + 1], target.role != "field" {
                    throw Failure.field
                }
                try Task.checkCancellation()
                after = revision
                field = target.role == "field" ? target.id : nil
                let text: String?
                if case let .type(value) = step { text = value } else { text = nil }
                guard try await act(target.id, text) else { throw Failure.rejected }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return "error: stopped at step \(index + 1) of \(steps.count). \(error.localizedDescription). Check the new screenshot before continuing."
            }
        }
        return "ok"
    }
}
