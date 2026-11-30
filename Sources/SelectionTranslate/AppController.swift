import AppKit
import ApplicationServices
import ServiceManagement
import TranslationCore

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings = ModelSettings()
    private let window = TranslationWindow()
    private let offer = SelectionButton()
    private let monitor = SelectionMonitor()
    private let clipboard = ClipboardSelection()
    private let login = SMAppService.mainApp
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var permissionTimer: Timer?
    private var clipboardRequest: Task<Void, Never>?
    private var monitoring = false
    private var permissionItem: NSMenuItem!
    private var loginItem: NSMenuItem!
    private var shortcutItem: NSMenuItem!
    private var modelItems: [ModelChoice: NSMenuItem] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureMenu()
        monitor.onOffer = { [weak self] candidate, point in self?.offer.show(candidate, near: point) }
        monitor.onDismiss = { [weak self] in self?.offer.hide() }
        monitor.onTranslate = { [weak self] candidate in self?.translate(candidate) }
        monitor.onShortcutUnavailable = { [weak self] in self?.showMessage("没有可翻译的英文选区。") }
        offer.onTranslate = { [weak self] candidate in self?.translate(candidate) }
        updateMonitoring()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMonitoring() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        monitor.stop()
    }

    private func configureMenu() {
        let menu = NSMenu()
        menu.delegate = self
        for model in ModelChoice.allCases {
            let item = menu.addItem(withTitle: model.title, action: #selector(selectModel(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = model.rawValue
            modelItems[model] = item
        }
        menu.addItem(.separator())
        let key = menu.addItem(withTitle: "设置当前模型的 API 密钥…", action: #selector(configureKey), keyEquivalent: "")
        key.target = self
        let copy = menu.addItem(withTitle: "翻译剪贴板", action: #selector(translateClipboard), keyEquivalent: "")
        copy.target = self
        shortcutItem = menu.addItem(withTitle: "翻译选区快捷键  ⌥⇧T", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        permissionItem = menu.addItem(withTitle: "开启辅助功能权限…", action: #selector(openAccessibility), keyEquivalent: "")
        permissionItem.target = self
        loginItem = menu.addItem(withTitle: "登录时自动启动", action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "退出划词翻译", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        statusItem.menu = menu
        updateModelIcon()
    }

    func menuWillOpen(_ menu: NSMenu) {
        window.dismiss()
        monitor.cancelOffer()
        updateMonitoring()
        permissionItem.title = monitoring ? "辅助功能权限已开启" : "开启辅助功能权限…"
        permissionItem.action = monitoring ? nil : #selector(openAccessibility)
        shortcutItem.title = monitor.shortcutIsRegistered ? "翻译选区快捷键  ⌥⇧T" : "翻译选区快捷键未启用"
        loginItem.title = login.status == .requiresApproval ? "在系统设置中允许自动启动…" : "登录时自动启动"
        loginItem.state = login.status == .enabled ? .on : .off
        for (model, item) in modelItems { item.state = model == settings.model ? .on : .off }
    }

    @objc private func selectModel(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let model = ModelChoice(rawValue: id) else { return }
        settings.model = model
        updateModelIcon()
    }

    private func updateModelIcon() {
        let model = settings.model
        let image = NSImage(size: NSSize(width: 19, height: 19), flipped: false) { rect in
            NSColor.black.setStroke()
            let border = NSBezierPath(roundedRect: rect.insetBy(dx: 1.4, dy: 1.4), xRadius: 4, yRadius: 4)
            border.lineWidth = 1.25
            border.stroke()
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.black
            ]
            let symbol = NSAttributedString(string: model.letter, attributes: attributes)
            let size = symbol.size()
            symbol.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2 - 0.1))
            return true
        }
        image.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.toolTip = "划词翻译 · \(model.title)"
        statusItem.button?.setAccessibilityLabel("划词翻译，\(model.title)")
    }

    private func updateMonitoring() {
        let allowed = AXIsProcessTrusted()
        guard allowed != monitoring else { return }
        monitoring = allowed
        if allowed { monitor.start() } else { monitor.stop() }
    }

    @objc private func openAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        if AXIsProcessTrustedWithOptions(options as CFDictionary) { updateMonitoring() }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func toggleLogin() {
        do {
            switch login.status {
            case .enabled: try login.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default:
                try login.register()
                if login.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch {
            showMessage("无法设置登录时启动。", details: error.localizedDescription)
        }
    }

    @objc private func translateClipboard() {
        if let text = NSPasteboard.general.string(forType: .string), TranslationText.hasEnglishLetters(text) {
            translate(.text(text))
        } else {
            showMessage("剪贴板里没有可翻译的英文。")
        }
    }

    private func translate(_ candidate: SelectionMonitor.Candidate) {
        monitor.cancelOffer()
        clipboardRequest?.cancel()
        clipboardRequest = nil
        let model = settings.model
        switch candidate {
        case .text(let text): present(text, model: model)
        case .copy(let source):
            clipboardRequest = Task { [weak self] in
                guard let self else { return }
                do {
                    let text = try await self.clipboard.capture(from: source)
                    if !Task.isCancelled { self.present(text, model: model) }
                } catch {
                    if !Task.isCancelled { self.showMessage(error.localizedDescription) }
                }
            }
        }
    }

    private func present(_ text: String, model: ModelChoice) {
        window.present(text) { [settings] in
            guard let key = try settings.key(for: model) else { throw MissingKey(model: model) }
            return model.provider(apiKey: key, kimiMainland: settings.kimiMainland)
        }
    }

    @objc private func configureKey() {
        let model = settings.model
        let existing: Bool
        do { existing = try settings.key(for: model) != nil }
        catch { showMessage(error.localizedDescription); return }

        let alert = NSAlert()
        alert.messageText = model.title
        alert.informativeText = existing ? "已保存密钥。输入新值可以替换密钥。" : "输入 API 密钥。密钥存入 macOS 钥匙串。"
        let fieldWidth: CGFloat = 268
        let fieldHeight: CGFloat = 26
        let regionHeight: CGFloat = model == .kimi ? 36 : 0
        // NSAlert sizes its accessory from its frame before the alert is shown.
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: fieldWidth, height: fieldHeight + regionHeight))
        let field = APIKeyField(frame: NSRect(x: 0, y: regionHeight, width: fieldWidth, height: fieldHeight))
        field.placeholderString = existing ? "输入新密钥" : "API 密钥"
        field.setAccessibilityLabel("API 密钥")
        field.autoresizingMask = [.width]
        accessory.addSubview(field)

        let regions: NSPopUpButton?
        if model == .kimi {
            let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: fieldWidth, height: 26))
            popup.addItems(withTitles: ["中国大陆 API", "国际 API"])
            popup.selectItem(at: settings.kimiMainland ? 0 : 1)
            popup.autoresizingMask = [.width]
            accessory.addSubview(popup)
            regions = popup
        } else {
            regions = nil
        }
        alert.accessoryView = accessory
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        if existing { alert.addButton(withTitle: "删除密钥") }
        alert.layout()
        alert.window.initialFirstResponder = field
        activate()
        do {
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty {
                    guard key.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }) else {
                        showMessage("密钥必须是没有空格的 API 密钥。")
                        return
                    }
                    try settings.setKey(key, for: model)
                }
                if let regions { settings.kimiMainland = regions.indexOfSelectedItem == 0 }
            case .alertThirdButtonReturn where existing:
                try settings.removeKey(for: model)
            default:
                break
            }
        } catch {
            showMessage(error.localizedDescription)
        }
    }

    private func activate() {
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
    }

    private func showMessage(_ message: String, details: String = "") {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = details
        alert.addButton(withTitle: "好")
        activate()
        alert.runModal()
    }

    private struct MissingKey: LocalizedError {
        let model: ModelChoice
        var errorDescription: String? { "请从菜单栏为 \(model.title) 设置 API 密钥。" }
    }
}

private final class APIKeyField: NSSecureTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers == .command, let editor = currentEditor() else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "v":
            editor.paste(nil)
            return true
        case "a":
            editor.selectAll(nil)
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }
}
