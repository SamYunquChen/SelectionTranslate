import AppKit
import Carbon
import TranslationCore

@MainActor
final class ClipboardSelection {
    static let eventTag: Int64 = 0x53544C415445
    private var isCopying = false

    func capture(from source: SourceApplication) async throws -> String {
        guard !isCopying, isFrontmost(source), !IsSecureEventInputEnabled() else { throw CopyError.unavailable }
        isCopying = true
        defer { isCopying = false }

        let board = NSPasteboard.general
        let initial = board.changeCount
        let saved = try snapshot(board)
        guard board.changeCount == initial, isFrontmost(source),
              let eventSource = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: eventSource, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
              let up = CGEvent(keyboardEventSource: eventSource, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false) else {
            throw CopyError.unavailable
        }
        for event in [down, up] {
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
            event.postToPid(source.pid)
        }

        // Finish the pasteboard transaction even if the selection window is dismissed.
        for _ in 0..<22 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) { continuation.resume() }
            }
            let copied = board.changeCount
            if copied == initial { continue }
            guard isFrontmost(source) else { throw CopyError.unavailable }
            let text = board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if board.changeCount == copied {
                board.clearContents()
                if !saved.isEmpty { board.writeObjects(saved) }
            }
            guard let text, TranslationText.hasEnglishLetters(text) else { throw CopyError.noText }
            return text
        }
        throw CopyError.noText
    }

    private func snapshot(_ board: NSPasteboard) throws -> [NSPasteboardItem] {
        var totalBytes = 0
        return try (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type) else { throw CopyError.clipboardFormat }
                totalBytes += data.count
                guard totalBytes <= 16_000_000, copy.setData(data, forType: type) else {
                    throw CopyError.clipboardFormat
                }
            }
            return copy
        }
    }

    private func isFrontmost(_ source: SourceApplication) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == source.pid
    }

    enum CopyError: LocalizedError {
        case unavailable, noText, clipboardFormat

        var errorDescription: String? {
            switch self {
            case .unavailable: return "请回到原应用，选中英文后再试一次。"
            case .noText: return "这个位置没有可复制的英文选区。也可以先复制文字，然后从菜单栏选择「翻译剪贴板」。"
            case .clipboardFormat: return "当前剪贴板内容无法可靠恢复。请先复制要翻译的文字，再从菜单栏选择「翻译剪贴板」。"
            }
        }
    }
}
