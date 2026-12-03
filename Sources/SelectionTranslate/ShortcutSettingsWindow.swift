import AppKit
import Carbon

@MainActor
final class ShortcutSettingsWindow: NSObject, NSWindowDelegate {
    struct Binding {
        let shortcut: Shortcut?
        let isRegistered: Bool
    }

    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 430, height: 190),
                                styleMask: [.titled, .closable], backing: .buffered, defer: true)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let change: (ConfigurableShortcut, Shortcut?) -> String?
    private var buttons: [ConfigurableShortcut: (key: NSButton, clear: NSButton)] = [:]
    private var bindings: [ConfigurableShortcut: Binding] = [:]
    private var recording: ConfigurableShortcut?
    private var recorder: Any?

    init(change: @escaping (ConfigurableShortcut, Shortcut?) -> String?) {
        self.change = change
        super.init()
        panel.title = "设置快捷键"
        panel.titlebarSeparatorStyle = .none
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self

        let rows: [[NSView]] = ConfigurableShortcut.allCases.enumerated().map { index, kind in
            let label = NSTextField(labelWithString: kind.title)
            let key = NSButton(title: "未设置", target: self, action: #selector(beginRecording(_:)))
            let clear = NSButton(title: "清除", target: self, action: #selector(clearShortcut(_:)))
            key.tag = index
            clear.tag = index
            clear.setAccessibilityLabel("清除\(kind.title)快捷键")
            key.widthAnchor.constraint(greaterThanOrEqualToConstant: 145).isActive = true
            buttons[kind] = (key, clear)
            return [label, key, clear]
        }
        let grid = NSGridView(views: rows)
        grid.columnSpacing = 12
        grid.rowSpacing = 9
        grid.yPlacement = .center
        grid.column(at: 0).xPlacement = .leading
        grid.column(at: 1).xPlacement = .fill
        grid.column(at: 2).xPlacement = .trailing

        message.font = .systemFont(ofSize: 12)
        let content = NSView()
        for view in [grid, message] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 17),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 21),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -21),
            message.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 13),
            message.leadingAnchor.constraint(equalTo: grid.leadingAnchor),
            message.trailingAnchor.constraint(equalTo: grid.trailingAnchor),
            message.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -12)
        ])
        panel.contentView = content
        setMessage("点击快捷键后，按下组合键或 F1–F20。")
    }

    func show(bindings: [ConfigurableShortcut: Binding]) {
        update(bindings: bindings)
        if !panel.isVisible { panel.center() }
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        panel.makeKeyAndOrderFront(nil)
    }

    func update(bindings: [ConfigurableShortcut: Binding]) {
        self.bindings = bindings
        refreshButtons()
    }

    func dismiss() {
        if panel.isVisible { panel.close() }
    }

    func handleRegisteredShortcut(_ shortcut: Shortcut) -> Bool {
        guard recording != nil else { return panel.isKeyWindow }
        record(shortcut)
        return true
    }

    func windowDidResignKey(_ notification: Notification) { endRecording() }
    func windowWillClose(_ notification: Notification) { endRecording() }

    private func refreshButtons() {
        for (kind, row) in buttons {
            let binding = bindings[kind]
            let label: String
            if recording == kind {
                label = "请按快捷键…"
            } else if let shortcut = binding?.shortcut {
                label = shortcut.label + (binding?.isRegistered == true ? "" : "（未启用）")
            } else {
                label = "未设置"
            }
            row.key.title = label
            row.key.setAccessibilityLabel("\(kind.title)快捷键，\(label)")
            row.clear.isEnabled = binding?.shortcut != nil
        }
    }

    @objc private func beginRecording(_ sender: NSButton) {
        recording = ConfigurableShortcut.allCases[sender.tag]
        refreshButtons()
        setMessage("按下新的快捷键，按 Esc 取消录入。")
        guard recorder == nil else { return }
        recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.captureKey(event) == true }
            return consumed ? nil : event
        }
    }

    @objc private func clearShortcut(_ sender: NSButton) {
        endRecording()
        _ = change(ConfigurableShortcut.allCases[sender.tag], nil)
    }

    private func captureKey(_ event: NSEvent) -> Bool {
        guard recording != nil, event.window === panel else { return false }
        if event.isARepeat { return true }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if Int(event.keyCode) == kVK_Escape && modifiers.isEmpty {
            endRecording()
        } else if let shortcut = Shortcut(event: event) {
            record(shortcut)
        } else {
            setMessage("请按组合键或 F1–F20。按 Esc 取消。")
        }
        return true
    }

    private func record(_ shortcut: Shortcut) {
        guard let recording else { return }
        if let error = change(recording, shortcut) {
            setMessage(error, error: true)
        } else {
            endRecording()
        }
    }

    private func endRecording() {
        if let recorder { NSEvent.removeMonitor(recorder) }
        recorder = nil
        recording = nil
        refreshButtons()
        setMessage("点击快捷键后，按下组合键或 F1–F20。")
    }

    private func setMessage(_ text: String, error: Bool = false) {
        message.stringValue = text
        message.textColor = error ? .systemRed : .secondaryLabelColor
    }
}
