import AppKit
import TranslationCore

@MainActor
final class APIKeyTestView: NSView {
    private let makeProvider: () throws -> any TranslationProvider
    private let button = NSButton(title: "测试 API", target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "")
    private var task: Task<Void, Never>?

    init(frame: NSRect, makeProvider: @escaping () throws -> any TranslationProvider) {
        self.makeProvider = makeProvider
        super.init(frame: frame)
        button.target = self
        button.action = #selector(testAPI)
        button.frame = NSRect(x: 0, y: 37, width: 92, height: 26)
        addSubview(button)
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 2
        status.frame = NSRect(x: 0, y: 0, width: frame.width, height: 31)
        status.autoresizingMask = [.width]
        addSubview(status)
        autoresizingMask = [.width]
    }

    required init?(coder: NSCoder) { nil }

    @objc private func testAPI() {
        guard task == nil else { return }
        let provider: any TranslationProvider
        do { provider = try makeProvider() }
        catch {
            status.stringValue = error.localizedDescription
            return
        }
        button.isEnabled = false
        status.stringValue = "正在发送测试句…"
        task = Task.detached { [weak self] in
            let message: String
            do {
                _ = try await provider.testConnection()
                message = "API 正常，已收到测试译文。"
            } catch let error as URLError {
                message = error.code == .timedOut ? "API 响应超时。" : "无法连接 API，请检查网络。"
            } catch {
                message = error.localizedDescription
            }
            guard !Task.isCancelled else { return }
            // NSAlert runs a nested modal loop. Deliver the update in that mode as well.
            RunLoop.main.perform(inModes: [.default, .modalPanel]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.task != nil else { return }
                    self.status.stringValue = message
                    self.button.isEnabled = true
                    self.task = nil
                }
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
