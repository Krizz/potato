import Foundation

extension URL {
    var sourceDomain: String? {
        guard let host, !host.isEmpty, user == nil, password == nil,
              ["http", "https"].contains(scheme?.lowercased()) else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

struct ResultCard: Decodable {
    enum Layout: String, CaseIterable, Decodable {
        case answer, list, comparison, steps, code
    }

    struct Item: Decodable {
        var label: String
        var detail: String?
        var value: String?
        var url: String?

        func display(literal: Bool) -> (label: String, links: [URL]) {
            var urls: [URL] = []
            if let url, let link = URL(string: url), link.sourceDomain != nil { urls.append(link) }
            guard !literal, label.contains("](") || label.contains("**"),
                  let parsed = try? AttributedString(markdown: label, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            else { return (label, urls) }
            var text = ""
            for (link, range) in parsed.runs[\.link] {
                let part = String(parsed[range].characters)
                if let link, let domain = link.sourceDomain {
                    if !urls.contains(link) { urls.append(link) }
                    if [domain, "www." + domain, link.absoluteString].contains(part) { continue }
                }
                text += part
            }
            let clean = text.replacingOccurrences(of: #"\s*\(\s*\)"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (clean.isEmpty ? String(parsed.characters) : clean, urls)
        }
    }

    let layout: Layout
    let title: String
    let subtitle: String?
    let items: [Item]

    var summary: String {
        ([title, subtitle].compactMap { $0 } + items.map {
            [$0.label, $0.value, $0.detail].compactMap { $0 }.joined(separator: " · ")
        }).joined(separator: "\n")
    }

    init?(arguments: String) {
        guard let data = try? JSONDecoder().decode(Self.self, from: Data(arguments.utf8)),
              !data.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (1...20).contains(data.items.count),
              data.items.allSatisfy({ !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
        self = data
    }

    init?(markdown: String) {
        var lines = markdown.components(separatedBy: "\n")
        if let start = lines.firstIndex(where: { $0.hasPrefix("~~~") || $0.hasPrefix("```") }),
           lines.last == String(lines[start].prefix(3)), start + 2 < lines.count,
           !lines[(start + 1)..<(lines.count - 1)].contains(where: { $0.hasPrefix(String(lines[start].prefix(3))) }) {
            layout = .code
            title = start == 0 ? "Code" : lines[..<start].joined(separator: " ").trimmingCharacters(in: .whitespaces)
            subtitle = String(lines[start].dropFirst(3))
            items = [Item(label: lines[(start + 1)..<(lines.count - 1)].joined(separator: "\n"))]
            return
        }
        lines = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let bullet = #"^[-*•]\s+"#
        let number = #"^\d+[.)]\s+"#
        func prefix(_ line: String) -> String? {
            [bullet, number].first { line.range(of: $0, options: .regularExpression) != nil }
        }
        guard let first = lines.firstIndex(where: { prefix($0) != nil }), first <= 1,
              let marker = prefix(lines[first]), lines.count - first >= 2 else { return nil }
        var entries: [Item] = []
        for line in lines[first...] {
            if let range = line.range(of: marker, options: .regularExpression) {
                entries.append(Item(label: String(line[range.upperBound...])))
            } else if line.hasPrefix("(") && line.contains("](") {
                entries[entries.count - 1].label += " " + line
            } else if marker == bullet && entries.count >= 2 {
                entries.append(Item(label: line))
            } else {
                return nil
            }
        }
        guard entries.count >= 2 else { return nil }
        layout = marker == number ? .steps : .list
        title = first == 0 ? (layout == .steps ? "Steps" : "Results")
            : lines[0].replacingOccurrences(of: #"^#+\s+"#, with: "", options: .regularExpression)
        subtitle = nil
        items = entries
    }
}
