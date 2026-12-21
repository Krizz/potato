import Foundation

struct ScreenHistory {
    enum Decision { case proceed, warn, stop }

    private struct View {
        let id: Int
        let title: String
        let signature: [UInt8]
        let lines: Set<String>
        let excerpt: String

        func matches(title: String, signature: [UInt8], lines: Set<String>) -> Bool {
            if !title.isEmpty, !self.title.isEmpty, title != self.title { return false }
            guard !signature.isEmpty, signature.count == self.signature.count else { return false }
            let difference = zip(self.signature, signature).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            let count = max(self.lines.count, lines.count)
            if count >= 8, !self.lines.isEmpty, !lines.isEmpty {
                let overlap = Double(self.lines.intersection(lines).count) / Double(count)
                if overlap < 0.75 { return false }
                if overlap >= 0.9 { return difference <= 12 * signature.count }
            }
            return difference <= 4 * signature.count
        }
    }

    private var visits: [View] = []
    private var nextID = 1
    private static let longestCycle = 4
    private(set) var decision = Decision.proceed

    mutating func record(title: String, signature: [UInt8], text: String?) {
        let words = (text ?? "").split(separator: "\n").map { line in
            String(line.range(of: " @", options: .backwards).map { line[..<$0.lowerBound] } ?? line)
        }
        let lines = Set(words)
        let match = visits.last { $0.matches(title: title, signature: signature, lines: lines) }
        let id = match?.id ?? nextID
        if match == nil { nextID += 1 }
        let excerpt = String(words.joined(separator: " · ").prefix(900))
        let view = View(id: id, title: title, signature: signature, lines: lines, excerpt: excerpt)
        if visits.last?.id == id { visits.removeLast() }
        visits.append(view)
        if visits.count > 3 * Self.longestCycle + 1 { visits.removeFirst() }

        decision = .proceed
        let ids = visits.map(\.id)
        for period in 2...Self.longestCycle {
            func repeated(_ rounds: Int) -> Bool {
                let length = rounds * period + 1
                return ids.count >= length && ids.suffix(length).dropLast(period).elementsEqual(ids.suffix(length - period))
            }
            if repeated(3) { decision = .stop; return }
            if repeated(2) { decision = .warn }
        }
    }

    var context: String {
        guard let current = visits.last else { return "" }
        var text = "\nCurrent view \(current.id). \(current.title)"
        var seen = Set([current.id])
        for previous in visits.reversed() where seen.insert(previous.id).inserted {
            text += "\nEarlier view \(previous.id) (historical screen text only): \(previous.title) \(previous.excerpt)"
            if seen.count == 3 { break }
        }
        if decision == .warn {
            let path = visits.suffix(9).map { String($0.id) }.joined(separator: " → ")
            text += "\nYou are cycling through views \(path). Stop retracing those steps. Use the earlier text to finish, try a different approach, or explain what is missing."
        }
        return text
    }
}
