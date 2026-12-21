import AppKit

/// ⌘V/⌘C/⌘X/⌘A/⌘Z for text inputs: accessory apps have no main menu to route these shortcuts.
@MainActor
func editShortcut(_ event: NSEvent, from sender: Any?) -> Bool {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    guard event.type == .keyDown, flags.contains(.command) else { return false }
    let action: Selector? = switch event.charactersIgnoringModifiers?.lowercased() {
    case "v": #selector(NSText.paste(_:))
    case "c": #selector(NSText.copy(_:))
    case "x": #selector(NSText.cut(_:))
    case "a": #selector(NSText.selectAll(_:))
    case "z": flags.contains(.shift) ? Selector(("redo:")) : Selector(("undo:"))
    default: nil
    }
    return action.map { NSApp.sendAction($0, to: nil, from: sender) } ?? false
}

final class EditableTextField: NSTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        (currentEditor() != nil && editShortcut(event, from: self)) || super.performKeyEquivalent(with: event)
    }
}

final class EditableTextView: NSTextView {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        (window?.firstResponder === self && editShortcut(event, from: self)) || super.performKeyEquivalent(with: event)
    }
}

@MainActor
enum Prompt {
    @MainActor private final class Actions: NSObject {
        @objc func ok() { NSApp.stopModal(withCode: .OK) }
        @objc func cancel() { NSApp.stopModal(withCode: .cancel) }
    }

    static func ask(
        title: String,
        message: String,
        symbol: String,
        initial: String = "",
        placeholder: String = "",
        confirm: String = "Save",
        multiline: Bool = false
    ) -> String? {
        let width: CGFloat = 440
        let inset: CGFloat = 20
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 160),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = title
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .modalPanel
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }

        let actions = Actions()

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 20, weight: .medium))
        icon.contentTintColor = .controlAccentColor
        icon.setContentHuggingPriority(.required, for: .horizontal)

        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        let detail = NSTextField(wrappingLabelWithString: message)
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.preferredMaxLayoutWidth = width - 2 * inset - 40
        let texts = NSStackView(views: [heading, detail])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        let header = NSStackView(views: [icon, texts])
        header.alignment = .centerY
        header.spacing = 12

        let field = EditableTextField(string: initial)
        field.placeholderString = placeholder
        field.font = .systemFont(ofSize: 13)
        field.bezelStyle = .roundedBezel
        field.controlSize = .large
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.lineBreakMode = .byTruncatingMiddle

        let editor = EditableTextView()
        editor.string = initial
        editor.font = .systemFont(ofSize: 13)
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.textContainerInset = NSSize(width: 6, height: 8)
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        let scroll = NSScrollView()
        scroll.documentView = editor
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(equalToConstant: 150).isActive = true
        let input: NSView = multiline ? scroll : field

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let cancel = NSButton(title: "Cancel", target: actions, action: #selector(Actions.cancel))
        cancel.keyEquivalent = "\u{1b}"
        cancel.controlSize = .large
        let ok = NSButton(title: confirm, target: actions, action: #selector(Actions.ok))
        ok.keyEquivalent = "\r"
        // Return must insert a newline in the editor, so saving takes ⌘Return there.
        if multiline { ok.keyEquivalentModifierMask = .command }
        ok.controlSize = .large
        let row = NSStackView(views: [spacer, cancel, ok])
        row.spacing = 8

        let stack = NSStackView(views: [header, input, row])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: inset + 8, left: inset, bottom: inset, right: inset)
        stack.setCustomSpacing(20, after: input)
        for view in [header, input, row] {
            view.widthAnchor.constraint(equalToConstant: width - 2 * inset).isActive = true
        }

        panel.contentView = stack
        panel.setContentSize(NSSize(width: width, height: stack.fittingSize.height))
        panel.center()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(multiline ? editor : field)
        let response = NSApp.runModal(for: panel)
        panel.orderOut(nil)
        withExtendedLifetime(actions) {}

        guard response == .OK else { return nil }
        return (multiline ? editor.string : field.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
