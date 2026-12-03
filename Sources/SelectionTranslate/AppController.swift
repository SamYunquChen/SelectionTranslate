import AppKit
import ApplicationServices
import ServiceManagement
import TranslationCore

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings = ModelSettings()
    private let window = TranslationWindow()
    private let inputWindow = TextInputWindow()
    private let offer = SelectionButton()
    private let monitor = SelectionMonitor()
    private let clipboard = ClipboardSelection()
    private let usageStore = UsageStatisticsStore()
    private lazy var usageWindow = UsageStatisticsWindow(store: usageStore)
    private let login = SMAppService.mainApp
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let statusMenu = NSMenu()
    private var permissionTimer: Timer?
    private var clipboardRequest: Task<Void, Never>?
    private var configuredShortcuts: [ConfigurableShortcut: GlobalShortcut] = [:]
    private var capturingScreenshot = false
    private var editingShortcut = false
    private var monitoring = false
    private var promptedForAccessibility = false
    private var permissionItem: NSMenuItem!
    private var loginItem: NSMenuItem!
    private var shortcutItem: NSMenuItem!
    private var shortcutItems: [ConfigurableShortcut: (entry: NSMenuItem, settings: NSMenuItem)] = [:]
    private var credentialsItem: NSMenuItem!
    private var currentModelItem: NSMenuItem!
    private var brandItems: [ModelChoice: NSMenuItem] = [:]
    private var modelItems: [MenuModelChoice: NSMenuItem] = [:]
    private var reasoningItems: [ReasoningEffort: NSMenuItem] = [:]
    private var fixedReasoningItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureMenu()
        for kind in ConfigurableShortcut.allCases {
            if let shortcut = settings[shortcut: kind] { _ = registerShortcut(shortcut, for: kind) }
        }
        inputWindow.onSubmit = { [weak self] text, startedAt in
            self?.translate(.text(text), startedAt: startedAt, title: "输入翻译")
        }
        monitor.onOffer = { [weak self] candidate, point in
            self?.offer.show(near: point, accessibilityLabel: "翻译选中文字") { [weak self] startedAt in
                self?.translate(candidate, startedAt: startedAt)
            }
        }
        monitor.onDismiss = { [weak self] in self?.offer.hide() }
        monitor.onTranslate = { [weak self] candidate, startedAt in self?.translate(candidate, startedAt: startedAt) }
        monitor.onShortcutUnavailable = { [weak self] in self?.showMessage("没有可翻译的英文选区。") }
        updateMonitoring()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMonitoring() }
        }
        DispatchQueue.main.async { [weak self] in self?.promptForAccessibilityIfNeeded() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        monitor.stop()
        configuredShortcuts.values.forEach { $0.unregister() }
    }

    private func configureMenu() {
        let menu = statusMenu
        menu.delegate = self
        currentModelItem = menu.addItem(withTitle: currentModelTitle, action: nil, keyEquivalent: "")
        currentModelItem.isEnabled = false

        let models = NSMenu(title: "模型")
        let deepSeekMenu = NSMenu(title: "DeepSeek")
        addModel(.deepSeek, to: deepSeekMenu)

        let kimiMenu = NSMenu(title: "Kimi")
        addModel(.kimiOpenPlatform(.openPlatformChina), to: kimiMenu)
        addModel(.kimiOpenPlatform(.openPlatformInternational), to: kimiMenu)
        kimiMenu.addItem(.separator())
        let header = kimiMenu.addItem(withTitle: "Coding Plan（中国大陆）", action: nil, keyEquivalent: "")
        header.isEnabled = false
        for model in KimiCodingModel.allCases { addModel(.kimiCodingPlan(model), to: kimiMenu) }
        brandItems[.kimi] = addSubmenu(kimiMenu, to: models)
        brandItems[.deepSeek] = addSubmenu(deepSeekMenu, to: models)
        for service in [SubscriptionService.codex, .claude] {
            let brand = service == .codex ? ModelChoice.codex : .claude
            let submenu = NSMenu(title: service.title)
            for model in SubscriptionModel.allCases where model.service == service {
                addModel(.subscription(model), to: submenu)
            }
            brandItems[brand] = addSubmenu(submenu, to: models)
        }
        addSubmenu(models, to: menu)

        let reasoning = NSMenu(title: "推理程度")
        reasoning.autoenablesItems = false
        fixedReasoningItem = reasoning.addItem(withTitle: "推理由服务端固定开启", action: nil, keyEquivalent: "")
        fixedReasoningItem.isEnabled = false
        for effort in ReasoningEffort.allCases {
            let item = reasoning.addItem(withTitle: effort.menuTitle, action: #selector(selectReasoningEffort(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = effort.rawValue
            reasoningItems[effort] = item
        }
        addSubmenu(reasoning, to: menu)

        menu.addItem(.separator())
        credentialsItem = menu.addItem(withTitle: "设置当前模型的 API 密钥…", action: #selector(configureCredentials), keyEquivalent: "")
        credentialsItem.target = self
        let copy = menu.addItem(withTitle: "翻译剪贴板", action: #selector(translateClipboard), keyEquivalent: "")
        copy.target = self
        let input = menu.addItem(withTitle: "输入翻译…", action: #selector(showTextInput), keyEquivalent: "")
        input.target = self
        let screenshot = menu.addItem(withTitle: "截图翻译…", action: #selector(captureScreenshot), keyEquivalent: "")
        screenshot.target = self
        let usage = menu.addItem(withTitle: "使用统计…", action: #selector(showUsageStatistics), keyEquivalent: "")
        usage.target = self
        shortcutItem = menu.addItem(withTitle: "翻译选区快捷键  ⌥⇧T", action: nil, keyEquivalent: "")
        for (kind, entry) in [(ConfigurableShortcut.input, input), (.screenshot, screenshot)] {
            let item = menu.addItem(withTitle: kind.settingsTitle + "…", action: #selector(configureShortcut(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = kind
            shortcutItems[kind] = (entry, item)
        }
        menu.addItem(.separator())
        permissionItem = menu.addItem(withTitle: "开启辅助功能权限…", action: #selector(openAccessibility), keyEquivalent: "")
        permissionItem.target = self
        loginItem = menu.addItem(withTitle: "登录时自动启动", action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "退出划词翻译", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked(_:))
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        updateModelMenuChecks()
        updateReasoningMenu()
        updateModelIcon()
    }

    @objc private func statusItemClicked(_ button: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            captureScreenshot()
            return
        }
        button.highlight(true)
        defer { button.highlight(false) }
        let edge = button.isFlipped ? button.bounds.maxY : button.bounds.minY
        statusMenu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: edge), in: button)
    }

    @discardableResult
    private func addSubmenu(_ submenu: NSMenu, to menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: submenu.title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    private func addModel(_ choice: MenuModelChoice, to menu: NSMenu) {
        let item = menu.addItem(withTitle: choice.title, action: #selector(selectModel(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = choice
        modelItems[choice] = item
    }

    func menuWillOpen(_ menu: NSMenu) {
        window.dismiss()
        monitor.cancelOffer()
        updateMonitoring()
        shortcutItem.title = monitor.shortcutIsRegistered ? "翻译选区快捷键  ⌥⇧T" : "翻译选区快捷键未启用"
        for (kind, items) in shortcutItems {
            let saved = settings[shortcut: kind]
            let installed = configuredShortcuts[kind] != nil
            items.entry.title = kind.menuTitle + "…" + (installed ? saved.map { "  \($0.label)" } ?? "" : "")
            items.settings.title = kind.settingsTitle + (saved != nil && !installed ? "（未启用）…" : "…")
        }
        loginItem.title = login.status == .requiresApproval ? "在系统设置中允许自动启动…" : "登录时自动启动"
        loginItem.state = login.status == .enabled ? .on : .off
        updateModelMenuChecks()
        updateReasoningMenu()
    }

    @objc private func selectModel(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? MenuModelChoice else { return }
        switch choice {
        case .deepSeek:
            settings.model = .deepSeek
        case .kimiOpenPlatform(let endpoint):
            settings.kimiEndpoint = endpoint
            settings.model = .kimi
        case .kimiCodingPlan(let model):
            settings.kimiCodingModel = model
            settings.kimiEndpoint = .codingPlanChina
            settings.model = .kimi
        case .subscription(let model):
            settings.setSubscriptionModel(model)
            settings.model = model.service == .codex ? .codex : .claude
        }
        updateModelMenuChecks()
        updateReasoningMenu()
        updateModelIcon()
    }

    @objc private func selectReasoningEffort(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String, let effort = ReasoningEffort(rawValue: value) else { return }
        let choice = currentMenuModel
        if let http = choice.chatModel { settings.setReasoningEffort(effort, for: http) }
        if case .subscription(let model) = choice { settings.setReasoningEffort(effort, for: model) }
        updateReasoningMenu()
    }

    private func updateReasoningMenu() {
        let choice = currentMenuModel
        let available: [ReasoningEffort]
        let selected: ReasoningEffort?
        if case .subscription(let model) = choice {
            available = model.availableReasoningEfforts
            selected = settings.reasoningEffort(for: model)
            credentialsItem.title = "检查订阅登录…"
        } else if let model = choice.chatModel {
            available = model.availableReasoningEfforts
            selected = settings.reasoningEffort(for: model)
            credentialsItem.title = "设置当前模型的 API 密钥…"
        } else {
            return
        }
        let summary = selected?.menuTitle ?? "固定开启"
        currentModelItem.title = "\(currentModelTitle) · 推理 \(summary)"
        fixedReasoningItem.isHidden = !available.isEmpty
        for (effort, item) in reasoningItems {
            item.isEnabled = available.contains(effort)
            item.state = effort == selected ? .on : .off
        }
    }

    private var currentMenuModel: MenuModelChoice {
        menuModel(for: settings.model)
    }

    private func menuModel(for brand: ModelChoice) -> MenuModelChoice {
        switch brand {
        case .deepSeek: return .deepSeek
        case .kimi:
            let endpoint = settings.kimiEndpoint
            return endpoint == .codingPlanChina ? .kimiCodingPlan(settings.kimiCodingModel) : .kimiOpenPlatform(endpoint)
        case .codex: return .subscription(settings.subscriptionModel(for: .codex))
        case .claude: return .subscription(settings.subscriptionModel(for: .claude))
        }
    }

    private func updateModelMenuChecks() {
        let selected = currentMenuModel
        let brand = settings.model
        for (choice, item) in brandItems { item.state = choice == brand ? .on : .off }
        for (choice, item) in modelItems { item.state = choice == selected ? .on : .off }
    }

    private var currentModelTitle: String {
        let choice = currentMenuModel
        switch choice {
        case .kimiOpenPlatform, .kimiCodingPlan: return "Kimi \(choice.title)"
        case .deepSeek, .subscription: return choice.title
        }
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
        statusItem.button?.toolTip = "划词翻译 · \(currentModelTitle) · 右键截图翻译"
        statusItem.button?.setAccessibilityLabel("划词翻译，\(currentModelTitle)")
    }

    private func updateMonitoring() {
        let allowed = AXIsProcessTrusted()
        permissionItem.title = allowed ? "辅助功能权限" : "开启辅助功能权限…"
        permissionItem.state = allowed ? .on : .off
        guard allowed != monitoring else { return }
        monitoring = allowed
        if allowed {
            monitor.start()
            promptedForAccessibility = false
        } else {
            monitor.stop()
            DispatchQueue.main.async { [weak self] in self?.promptForAccessibilityIfNeeded() }
        }
    }

    private func promptForAccessibilityIfNeeded() {
        guard !promptedForAccessibility, !AXIsProcessTrusted() else { return }
        promptedForAccessibility = true
        let alert = NSAlert()
        alert.messageText = "开启辅助功能权限"
        alert.informativeText = "划词按钮需要此权限。请在「系统设置 → 隐私与安全性 → 辅助功能」中允许划词翻译。若设置已开启而菜单未勾选，请移除旧条目并重新添加当前版本。"
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")
        activate()
        if alert.runModal() == .alertFirstButtonReturn { openAccessibility() }
    }

    @objc private func openAccessibility() {
        promptedForAccessibility = true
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
        let startedAt = DispatchTime.now()
        if let text = NSPasteboard.general.string(forType: .string), TranslationText.hasEnglishLetters(text) {
            translate(.text(text), startedAt: startedAt)
        } else {
            showMessage("剪贴板里没有可翻译的英文。")
        }
    }

    @objc private func showTextInput() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.capturingScreenshot, !self.editingShortcut else { return }
            self.monitor.cancelOffer()
            self.clipboardRequest?.cancel()
            self.clipboardRequest = nil
            self.window.dismiss()
            self.inputWindow.show()
        }
    }

    @objc private func captureScreenshot() {
        guard !capturingScreenshot, !editingShortcut else { return }
        capturingScreenshot = true
        monitor.isSuspended = true
        inputWindow.dismiss()
        window.dismiss()
        let pendingClipboard = clipboardRequest
        pendingClipboard?.cancel()
        clipboardRequest = nil
        Task { [self] in
            guard let png = await selectScreenshot(after: pendingClipboard) else { return }
            offer.show(near: NSEvent.mouseLocation, accessibilityLabel: "翻译截图") { [weak self] startedAt in
                self?.translateScreenshot(png, startedAt: startedAt)
            }
        }
    }

    private func selectScreenshot(after pendingClipboard: Task<Void, Never>?) async -> Data? {
        defer {
            capturingScreenshot = false
            monitor.isSuspended = false
        }
        await pendingClipboard?.value
        // Give the menu and translation panel time to leave the screen before selecting a region.
        try? await Task.sleep(for: .milliseconds(180))
        do {
            return try await ScreenCapture.selectRegion()
        } catch ScreenCapture.Failure.permissionRequired {
            let alert = NSAlert()
            alert.messageText = "开启屏幕录制权限"
            alert.informativeText = "请在「系统设置 → 隐私与安全性 → 屏幕录制」中允许划词翻译，再重试截图。根据 macOS 版本，该设置也可能叫「屏幕与系统音频录制」。"
            alert.addButton(withTitle: "打开系统设置")
            alert.addButton(withTitle: "稍后")
            activate()
            if alert.runModal() == .alertFirstButtonReturn,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        } catch {
            showMessage(error.localizedDescription)
        }
        return nil
    }

    private func translateScreenshot(_ png: Data, startedAt: DispatchTime) {
        let choice = menuModel(for: settings.screenshotModel)
        guard let model = choice.chatModel else { return }
        window.presentScreenshot(png, startedAt: startedAt,
                                 onFirstDisplay: recordFirstDisplay(host: model.apiHost, modelID: model.id),
                                 provider: apiProvider(for: choice, model: model))
    }

    @objc private func configureShortcut(_ sender: NSMenuItem) {
        guard let kind = sender.representedObject as? ConfigurableShortcut, !editingShortcut, !capturingScreenshot else { return }
        editingShortcut = true
        monitor.isSuspended = true
        defer {
            editingShortcut = false
            monitor.isSuspended = false
        }

        var candidate = settings[shortcut: kind]
        let alert = NSAlert()
        alert.messageText = kind.settingsTitle
        alert.informativeText = "按下组合键或 F1–F20，再点保存。"
        let label = NSTextField(labelWithString: candidate?.label ?? "未设置")
        label.frame = NSRect(x: 0, y: 0, width: 248, height: 26)
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.setAccessibilityLabel("快捷键")
        alert.accessoryView = label
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清除快捷键")
        alert.layout()
        let dialog = alert.window
        let recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let captured = MainActor.assumeIsolated {
                guard event.window === dialog, let shortcut = Shortcut(event: event) else { return false }
                candidate = shortcut
                label.stringValue = shortcut.label
                return true
            }
            return captured ? nil : event
        }
        activate()
        let result = alert.runModal()
        if let recorder { NSEvent.removeMonitor(recorder) }
        switch result {
        case .alertFirstButtonReturn:
            guard let candidate else { return }
            if let existing = settings[shortcut: kind], existing.matches(candidate), configuredShortcuts[kind] != nil { return }
            if registerShortcut(candidate, for: kind) {
                settings[shortcut: kind] = candidate
            } else {
                showMessage("无法启用这个快捷键。", details: "请选择另一个组合键。")
            }
        case .alertThirdButtonReturn:
            configuredShortcuts.removeValue(forKey: kind)?.unregister()
            settings[shortcut: kind] = nil
        default:
            break
        }
    }

    private func registerShortcut(_ shortcut: Shortcut, for kind: ConfigurableShortcut) -> Bool {
        guard !shortcut.matches(.translateSelection),
              let registration = GlobalShortcut(shortcut: shortcut, action: kind.action, onPress: { [weak self] in
                  switch kind {
                  case .input: self?.showTextInput()
                  case .screenshot: self?.captureScreenshot()
                  }
              }) else { return false }
        configuredShortcuts.updateValue(registration, forKey: kind)?.unregister()
        return true
    }

    private func translate(_ candidate: SelectionMonitor.Candidate, startedAt: DispatchTime, title: String = "划词翻译") {
        guard !capturingScreenshot else { return }
        monitor.cancelOffer()
        inputWindow.dismiss()
        clipboardRequest?.cancel()
        clipboardRequest = nil
        let model = currentMenuModel
        switch candidate {
        case .text(let text): present(text, model: model, startedAt: startedAt, title: title)
        case .copy(let source):
            clipboardRequest = Task { [weak self] in
                guard let self else { return }
                do {
                    let text = try await self.clipboard.capture(from: source)
                    if !Task.isCancelled { self.present(text, model: model, startedAt: startedAt, title: title) }
                } catch {
                    if !Task.isCancelled { self.showMessage(error.localizedDescription) }
                }
            }
        }
    }

    private func present(_ text: String, model choice: MenuModelChoice, startedAt: DispatchTime, title: String) {
        let host: String
        let modelID: String
        let provider: () throws -> any TranslationProvider
        if case .subscription(let model) = choice {
            host = model.service.usageID
            modelID = model.rawValue
            let effort = settings.reasoningEffort(for: model)
            let recordUsage = self.recordUsage
            provider = { SubscriptionTranslationProvider(model: model, reasoningEffort: effort, recordUsage: recordUsage) }
        } else if let model = choice.chatModel {
            host = model.apiHost
            modelID = model.id
            provider = apiProvider(for: choice, model: model)
        } else {
            return
        }
        window.present(text, startedAt: startedAt, title: title,
                       onFirstDisplay: recordFirstDisplay(host: host, modelID: modelID), provider: provider)
    }

    private var recordUsage: @Sendable (APIUsageSample) async -> Void {
        { [usageStore] sample in await usageStore.record(sample) }
    }

    private func apiProvider(for choice: MenuModelChoice, model: ChatModel) -> () throws -> ChatCompletionsProvider {
        let brand: ModelChoice = choice == .deepSeek ? .deepSeek : .kimi
        let endpoint = choice.kimiEndpoint ?? settings.kimiEndpoint
        let effort = settings.reasoningEffort(for: model)
        let recordUsage = self.recordUsage
        return { [settings] in
            guard let key = try settings.key(for: brand, kimiEndpoint: endpoint) else { throw MissingKey(model: brand) }
            return ChatCompletionsProvider(model: model, apiKey: key, reasoningEffort: effort, recordUsage: recordUsage)
        }
    }

    private func recordFirstDisplay(host: String, modelID: String) -> (UInt64) -> Void {
        { [usageStore] duration in
            usageStore.recordFirstDisplay(apiHost: host, modelID: modelID, durationNanoseconds: duration)
        }
    }

    @objc private func showUsageStatistics() {
        usageWindow.show()
    }

    @objc private func configureCredentials() {
        let choice = currentMenuModel
        if case .subscription(let model) = choice {
            Task { [weak self] in
                do {
                    try await model.service.checkLogin()
                    self?.showMessage("已检测到\(model.service.title)登录。")
                } catch {
                    self?.showMessage(error.localizedDescription)
                }
            }
            return
        }
        guard let chatModel = choice.chatModel else { return }
        let model = settings.model
        let endpoint = choice.kimiEndpoint ?? settings.kimiEndpoint
        let effort = settings.reasoningEffort(for: chatModel)
        let storedKey: String?
        do { storedKey = try settings.key(for: model, kimiEndpoint: endpoint) }
        catch { showMessage(error.localizedDescription); return }
        let existing = storedKey != nil

        let alert = NSAlert()
        alert.messageText = currentModelTitle
        let instructions = existing ? "已保存密钥。输入新值可以替换密钥。" : "输入 API 密钥。密钥存入 macOS 钥匙串。"
        alert.informativeText = model == .kimi && endpoint == .codingPlanChina ? "\(endpoint.title)\n\(instructions)" : instructions
        let fieldWidth: CGFloat = 268
        let fieldHeight: CGFloat = 26
        let testHeight: CGFloat = existing ? 74 : 0
        // NSAlert sizes its accessory from its frame before the alert is shown.
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: fieldWidth, height: fieldHeight + testHeight))
        let field = APIKeyField(frame: NSRect(x: 0, y: testHeight, width: fieldWidth, height: fieldHeight))
        field.placeholderString = existing ? "输入新密钥" : "API 密钥"
        field.setAccessibilityLabel("API 密钥")
        field.autoresizingMask = [.width]
        accessory.addSubview(field)

        var apiTest: APIKeyTestView?
        if let storedKey {
            let view = APIKeyTestView(frame: NSRect(x: 0, y: 0, width: fieldWidth, height: testHeight)) { [usageStore] in
                let entered = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = entered.isEmpty ? storedKey : try Self.validateKey(entered)
                return ChatCompletionsProvider(model: chatModel, apiKey: key, reasoningEffort: effort, recordUsage: { sample in
                    await usageStore.record(sample)
                })
            }
            apiTest = view
            accessory.addSubview(view)
        }
        defer { apiTest?.cancel() }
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
                    try settings.setKey(Self.validateKey(key), for: model, kimiEndpoint: endpoint)
                }
            case .alertThirdButtonReturn where existing:
                try settings.removeKey(for: model, kimiEndpoint: endpoint)
            default:
                break
            }
        } catch {
            showMessage(error.localizedDescription)
        }
    }

    private static func validateKey(_ key: String) throws -> String {
        guard key.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }) else { throw InvalidKey() }
        return key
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

    private enum MenuModelChoice: Hashable {
        case deepSeek
        case kimiOpenPlatform(KimiAPIEndpoint)
        case kimiCodingPlan(KimiCodingModel)
        case subscription(SubscriptionModel)

        var title: String {
            switch self {
            case .deepSeek: ModelChoice.deepSeek.title
            case .kimiOpenPlatform(let endpoint): "K3.1 Pro（\(endpoint.title)）"
            case .kimiCodingPlan(let model): model.title
            case .subscription(let model): model.title
            }
        }

        var kimiEndpoint: KimiAPIEndpoint? {
            switch self {
            case .kimiOpenPlatform(let endpoint): endpoint
            case .kimiCodingPlan: .codingPlanChina
            default: nil
            }
        }

        var chatModel: ChatModel? {
            switch self {
            case .deepSeek: .deepSeekFlash
            case .kimiOpenPlatform(let endpoint): .kimiPro(mainland: endpoint == .openPlatformChina)
            case .kimiCodingPlan(let model): .kimiCodingPlanChina(model)
            case .subscription: nil
            }
        }
    }

    private struct InvalidKey: LocalizedError {
        var errorDescription: String? { "密钥必须是没有空格的 API 密钥。" }
    }
}

private extension ReasoningEffort {
    var menuTitle: String {
        switch self {
        case .off: "关闭"
        case .low: "低"
        case .medium: "中"
        case .high: "高"
        case .xhigh: "极高"
        case .max: "最高"
        }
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
