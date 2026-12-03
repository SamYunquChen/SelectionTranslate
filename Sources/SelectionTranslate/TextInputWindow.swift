import AppKit
import Carbon
import TranslationCore

@MainActor
final class TextInputWindow: NSObject, NSTextViewDelegate {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 228),
                                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
    private let editor = InputTranslationEditor()
    private let translateButton = NSButton(title: "翻译", target: nil, action: nil)
    var onSubmit: ((String, DispatchTime) -> Void)?

    override init() {
        super.init()
        panel.title = "输入翻译"
        panel.titlebarSeparatorStyle = .none
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.contentMinSize = NSSize(width: 340, height: 160)

        let label = NSTextField(labelWithString: "输入英文")
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        editor.font = .systemFont(ofSize: 15)
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainerInset = NSSize(width: 6, height: 6)
        editor.delegate = self
        editor.setAccessibilityLabel("输入英文")
        editor.onReturn = { [weak self] in self?.submit() }
        editor.onEscape = { [weak self] in self?.dismiss() }

        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.documentView = editor

        let hint = NSTextField(labelWithString: "⇧↩ 换行")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        translateButton.target = self
        translateButton.action = #selector(submit)
        translateButton.isEnabled = false

        let content = NSView()
        for view in [label, scroll, hint, translateButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            label.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scroll.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 7),
            scroll.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: translateButton.topAnchor, constant: -10),
            hint.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            hint.centerYAnchor.constraint(equalTo: translateButton.centerYAnchor),
            translateButton.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            translateButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12)
        ])
        panel.contentView = content
        panel.initialFirstResponder = editor
        panel.center()
    }

    func show() {
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(editor)
    }

    func dismiss() {
        if panel.isVisible { panel.close() }
    }

    func textDidChange(_ notification: Notification) {
        translateButton.isEnabled = TranslationText.hasEnglishLetters(editor.string)
    }

    @objc private func submit() {
        let startedAt = DispatchTime.now()
        let text = editor.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TranslationText.hasEnglishLetters(text) else { return }
        editor.string = ""
        editor.undoManager?.removeAllActions()
        translateButton.isEnabled = false
        dismiss()
        onSubmit?(text, startedAt)
    }
}

private final class InputTranslationEditor: NSTextView {
    var onReturn: (() -> Void)?
    var onEscape: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers == .command, window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "a": selectAll(nil)
        case "c": copy(nil)
        case "v": paste(nil)
        case "x": cut(nil)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if !hasMarkedText() {
            switch Int(event.keyCode) {
            case kVK_Return, kVK_ANSI_KeypadEnter:
                if modifiers.isEmpty {
                    onReturn?()
                    return
                }
                if modifiers == .shift {
                    insertNewline(nil)
                    return
                }
            case kVK_Escape where modifiers.isEmpty:
                onEscape?()
                return
            default:
                break
            }
        }
        super.keyDown(with: event)
    }
}
