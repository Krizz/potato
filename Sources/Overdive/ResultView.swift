import SwiftUI

struct ResultView: View {
    let card: ResultCard
    let citations: [URL]
    let expanded: Bool
    let toggle: () -> Void
    @State private var completed: Set<Int> = []
    @State private var copied = false

    private var visibleCount: Int {
        expanded || ![.list, .comparison].contains(card.layout) ? card.items.count : min(3, card.items.count)
    }

    var body: some View {
        let items = card.items.prefix(visibleCount).map { $0.display(literal: card.layout == .code) }
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(card.title).font(.system(size: 19, weight: .semibold))
                Spacer(minLength: 0)
                if let subtitle = card.subtitle {
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(.white.opacity(0.68))
                }
            }
            ForEach(0..<visibleCount, id: \.self) { i in
                if i > 0 { Divider() }
                row(items[i].label, links: items[i].links, index: i)
            }
            if visibleCount == card.items.count {
                let shown = Set(items.flatMap(\.links))
                sources(citations.filter { !shown.contains($0) })
            }
            if card.items.count > 3 && [.list, .comparison].contains(card.layout) {
                control(expanded ? "Show less" : "Show \(card.items.count - 3) more",
                        icon: expanded ? "chevron.up" : "chevron.down", action: toggle)
            }
            if card.layout == .code || card.layout == .answer {
                control(copied ? "Copied" : "Copy", icon: copied ? "checkmark" : "doc.on.doc") {
                    let text = card.items.map(\.label).joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(text, forType: .string)
                }
            }
        }
        .font(.system(size: 14))
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func row(_ label: String, links: [URL], index: Int) -> some View {
        let item = card.items[index]
        HStack(alignment: .top, spacing: 10) {
            if card.layout == .steps {
                let checked = completed.contains(index)
                Button {
                    if !completed.insert(index).inserted { completed.remove(index) }
                } label: {
                    Text(checked ? "✓" : "\(index + 1)")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 23, height: 23)
                        .foregroundStyle(checked ? .green : .white)
                        .background(checked ? Color.green.opacity(0.18) : Color.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Step \(index + 1)")
                .accessibilityValue(checked ? "Complete" : "Incomplete")
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if card.layout == .code {
                        Text(verbatim: label)
                            .font(.system(size: 13, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                    } else {
                        Text(label)
                            .font(.system(size: card.layout == .answer ? 21 : 14,
                                          weight: card.layout == .comparison ? .semibold : .medium))
                            .foregroundStyle(completed.contains(index) ? .secondary : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let value = item.value {
                        Text(value).fontWeight(.semibold).monospacedDigit()
                    }
                }
                if let detail = item.detail {
                    Text(detail).font(.system(size: 13)).foregroundStyle(.white.opacity(0.68))
                }
                sources(links)
            }
        }
    }

    private func sources(_ urls: [URL]) -> some View {
        ForEach(urls, id: \.self) { url in
            if let domain = url.sourceDomain {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    HStack(spacing: 3) {
                        Text(domain)
                        Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(red: 64/255, green: 156/255, blue: 1))
                }
                .buttonStyle(.plain)
                .help(url.absoluteString)
                .accessibilityAddTraits(.isLink)
            }
        }
    }

    private func control(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                Image(systemName: icon).font(.system(size: 11))
            }
            .font(.system(size: 13, weight: .semibold))
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
