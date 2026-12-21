import AppKit
import SwiftUI

extension Question {
    var hasSources: Bool { !citations.isEmpty || text.contains("](") }

    func linkedText(font: NSFont) -> NSAttributedString {
        let parsed = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        let result = NSMutableAttributedString()
        var linked = Set<URL>()
        func append(_ label: String, url: URL?) {
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
            if let url, let host = url.sourceDomain {
                linked.insert(url)
                attributes[.link] = url
                attributes[.foregroundColor] = NSColor.systemBlue
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                let title = label.isEmpty ? " \(host)" : ([host, url.host, url.absoluteString].contains(label) ? host : "\(label) (\(host))")
                result.append(NSAttributedString(string: title, attributes: attributes))
            } else {
                result.append(NSAttributedString(string: label, attributes: attributes))
            }
        }
        for (link, range) in parsed.runs[\.link] {
            append(String(parsed[range].characters), url: link)
        }
        for url in citations where !linked.contains(url) { append("", url: url) }
        return result
    }
}

/// A Dynamic Island–style card that grows out of the notch to ask the user something,
/// with a crop of the screen the question is about and tappable answers.
@MainActor
final class QuestionCard: NSObject {
    var onAnswer: (String) -> Void = { _ in }
    var isVisible: Bool { panel.isVisible }

    private let panel = NotchPanel(interactive: true)
    private var island: Island?
    private var hideTask: Task<Void, Never>?
    /// Bumped on every show, so a hide animation that finishes late can't close a newer card.
    private var generation = 0
    private let side: CGFloat = 20
    private let gap: CGFloat = 12

    override init() {
        super.init()
        panel.appearance = NSAppearance(named: .darkAqua)
    }

    /// Questions wait for an answer; plain replies close on their own after a reading-length pause.
    func show(_ question: Question, expanded: Bool = false) {
        let waits = !question.options.isEmpty || question.text.hasSuffix("?")
        let words = question.text.split(separator: " ").count
        let interactive = question.result != nil || question.hasSources || question.image != nil || !question.options.isEmpty
        let autoHide = waits ? 90 : interactive ? 20 : min(max(4, Double(words) / 3), 12)
        let wasVisible = panel.isVisible
        generation += 1
        let notch = NotchGlow.housing.anchor
        let screen = NSScreen.screens.first { $0.frame.intersects(notch) } ?? NSScreen.main
        let zoomed = expanded && question.image != nil && question.options.isEmpty
        let width: CGFloat = zoomed ? min(680, (screen?.frame.width ?? 720) - 40) : 372
        let inner = width - 2 * side
        let header = makeHeader(width: inner, height: notch.height)
        let limit = (screen?.frame.height ?? 900) / 2 - notch.height - 6 - side
        let content = makeBody(question, width: inner, expanded: expanded)
        let body = Self.constrained(content, height: limit)
        let height = notch.height + 6 + body.frame.height + side
        let final = NSRect(x: notch.midX - width / 2, y: notch.maxY - height, width: width, height: height)

        let island = Island(frame: NSRect(origin: .zero, size: final.size))
        island.topInset = notch.height + 6
        island.notchHeight = notch.height
        header.alphaValue = 0
        body.alphaValue = 0
        island.header = header
        island.body = body
        if !interactive {
            island.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(hide)))
        }
        self.island = island

        panel.contentView = island
        // A card replacing a visible one reshapes from where it is instead of collapsing into the notch first.
        if !wasVisible { panel.setFrame(notch, display: false) }
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.45
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.2, 1)
            panel.animator().setFrame(final, display: true)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.35
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            header.animator().alphaValue = 1
            body.animator().alphaValue = 1
        }

        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(autoHide))
            while !waits, !Task.isCancelled, self?.panel.frame.contains(NSEvent.mouseLocation) == true {
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    @objc func hide() {
        hideTask?.cancel()
        guard panel.isVisible else { return }
        let notch = NotchGlow.housing.anchor
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            island?.header?.animator().alphaValue = 0
            island?.body?.animator().alphaValue = 0
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.32
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.6, 1)
            panel.animator().setFrame(notch, display: true)
        }, completionHandler: { [weak self, generation] in
            Task { @MainActor in
                guard let self, self.generation == generation else { return }
                self.panel.orderOut(nil)
                self.panel.contentView = nil
                self.island = nil
            }
        })
    }

    // MARK: Layout

    private func makeHeader(width: CGFloat, height: CGFloat) -> NSView {
        let header = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let close = CloseButton(target: self, action: #selector(hide))
        close.setFrameOrigin(NSPoint(x: width - close.frame.width + 4, y: ((height - close.frame.height) / 2).rounded()))
        header.addSubview(close)
        return header
    }

    static func constrained(_ content: NSView, height: CGFloat) -> NSView {
        guard content.frame.height > height else { return content }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: content.frame.width, height: height))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = content
        content.scroll(NSPoint(x: 0, y: content.isFlipped ? 0 : content.frame.height - height))
        return scroll
    }

    func makeBody(_ question: Question, width: CGFloat, expanded: Bool) -> NSView {
        if let result = question.result {
            let view = ResultView(card: result, citations: question.citations, expanded: expanded) { [weak self] in
                self?.show(question, expanded: !expanded)
            }
            let host = NSHostingView(rootView: view.frame(width: width))
            host.frame.size = host.fittingSize
            return host
        }
        let title = NSTextField(wrappingLabelWithString: question.text)
        // Longer replies read better a little smaller and lighter than a short question.
        let long = question.text.count > 110 && question.image == nil && question.options.isEmpty
        let font = NSFont.systemFont(ofSize: long ? 14 : 16, weight: long ? .regular : .semibold)
        title.font = font
        title.textColor = .white
        title.preferredMaxLayoutWidth = width
        if question.hasSources {
            title.allowsEditingTextAttributes = true
            title.isSelectable = true
            title.attributedStringValue = question.linkedText(font: font)
        }

        var rows: [NSView] = [title]
        let image = question.image
        let tall = image.map { CGFloat($0.height) / CGFloat($0.width) > 0.9 } ?? false

        if let image, question.options.isEmpty {
            rows.append(Self.picture(image, maxWidth: width, maxHeight: expanded ? 440 : 206))
            rows.append(OptionButton(title: expanded ? "Show smaller" : "Enlarge", width: width) { [weak self] in
                self?.show(question, expanded: !expanded)
            })
        } else if let image, tall {
            // Tall crops (lists, menus) sit beside the answers instead of floating in empty black.
            let picture = Self.picture(image, maxWidth: 132, maxHeight: 236)
            let columnWidth = width - picture.frame.width - gap
            let answers = answerGrid(question.options, width: columnWidth, columns: 1)
            let row = NSStackView(views: answers.map { [picture, $0] } ?? [picture])
            row.alignment = .centerY
            row.spacing = gap
            rows.append(row)
        } else {
            if let image { rows.append(Self.picture(image, maxWidth: width, maxHeight: 200)) }
            if let answers = answerGrid(question.options, width: width, columns: nil) { rows.append(answers) }
        }

        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: width).isActive = true
        let size = stack.fittingSize

        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        container.frame.size = size
        return container
    }

    /// Equal-width answers: two columns when every label fits, otherwise one per row.
    private func answerGrid(_ options: [String], width: CGFloat, columns: Int?) -> NSView? {
        guard !options.isEmpty else { return nil }
        let half = (width - 8) / 2
        let fitsTwo = options.count > 1 && options.allSatisfy { OptionButton.naturalWidth($0) <= half }
        let count = columns ?? (fitsTwo ? 2 : 1)
        let buttonWidth = count == 2 ? half : width
        let buttons = options.map { option in
            OptionButton(title: option, width: buttonWidth) { [weak self] in
                self?.hide()
                self?.onAnswer(option)
            }
        }
        let lines = stride(from: 0, to: buttons.count, by: count).map { start -> NSView in
            let line = NSStackView(views: Array(buttons[start..<min(start + count, buttons.count)]))
            line.spacing = 8
            return line
        }
        let grid = NSStackView(views: lines)
        grid.orientation = .vertical
        grid.alignment = .leading
        grid.distribution = .fill
        grid.spacing = 8
        // Pinned to its natural height so a taller neighbour (the picture) can't stretch the gaps.
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.heightAnchor.constraint(equalToConstant: grid.fittingSize.height).isActive = true
        return grid
    }

    private static func picture(_ image: CGImage, maxWidth: CGFloat, maxHeight: CGFloat) -> NSView {
        let scale = min(maxWidth / CGFloat(image.width), maxHeight / CGFloat(image.height), 1.5)
        let size = CGSize(width: (CGFloat(image.width) * scale).rounded(), height: (CGFloat(image.height) * scale).rounded())
        let view = NSImageView(image: NSImage(cgImage: image, size: size))
        view.imageScaling = .scaleProportionallyUpOrDown
        view.wantsLayer = true
        view.layer?.cornerRadius = 14
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        // Dark app screens otherwise melt into the black island.
        view.layer?.borderWidth = 0.5
        view.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: size.width).isActive = true
        view.heightAnchor.constraint(equalToConstant: size.height).isActive = true
        view.frame.size = size
        return view
    }
}

/// Black island; keeps the header in the notch row and the body below it, centred at every window size,
/// so growing out of the notch reveals the content rather than squashing it.
private final class Island: NSView {
    var topInset: CGFloat = 0
    var notchHeight: CGFloat = 0
    var header: NSView? { didSet { replace(oldValue, with: header) } }
    var body: NSView? { didSet { replace(oldValue, with: body) } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.cornerRadius = 30
        layer?.cornerCurve = .continuous
        // Only the bottom corners round; the top stays flush with the screen edge, like the notch.
        layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        layer?.masksToBounds = true
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { nil }

    private func replace(_ old: NSView?, with new: NSView?) {
        old?.removeFromSuperview()
        if let new { addSubview(new) }
        place()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) { place() }

    override func layout() {
        super.layout()
        place()
    }

    private func place() {
        if let header {
            header.setFrameOrigin(NSPoint(x: ((bounds.width - header.frame.width) / 2).rounded(), y: bounds.height - notchHeight))
        }
        if let body {
            let size = body.frame.size
            body.setFrameOrigin(NSPoint(x: ((bounds.width - size.width) / 2).rounded(), y: bounds.height - topInset - size.height))
        }
    }
}

private class HoverButton: NSButton {
    private var tracking: NSTrackingArea?

    func hoverChanged(_ hovered: Bool) {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hoverChanged(true) }
    override func mouseExited(with event: NSEvent) { hoverChanged(false) }
}

private final class OptionButton: HoverButton {
    private let handler: () -> Void
    private static let font = NSFont.systemFont(ofSize: 13, weight: .semibold)

    static func naturalWidth(_ title: String) -> CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: font]).width) + 28
    }

    init(title: String, width: CGFloat, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 34))
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        hoverChanged(false)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = .center
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: Self.font, .foregroundColor: NSColor.white, .paragraphStyle: paragraph,
        ])
        target = self
        action = #selector(fire)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 34).isActive = true
        widthAnchor.constraint(equalToConstant: width).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func hoverChanged(_ hovered: Bool) {
        layer?.backgroundColor = NSColor.white.withAlphaComponent(hovered ? 0.22 : 0.11).cgColor
    }

    @objc private func fire() { handler() }
}

private final class CloseButton: HoverButton {
    init(target: AnyObject, action: Selector) {
        super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")!
            .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
        imagePosition = .imageOnly
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 12
        hoverChanged(false)
        self.target = target
        self.action = action
    }

    required init?(coder: NSCoder) { nil }

    override func hoverChanged(_ hovered: Bool) {
        contentTintColor = NSColor.white.withAlphaComponent(hovered ? 0.85 : 0.4)
        layer?.backgroundColor = hovered ? NSColor.white.withAlphaComponent(0.1).cgColor : NSColor.clear.cgColor
    }
}
