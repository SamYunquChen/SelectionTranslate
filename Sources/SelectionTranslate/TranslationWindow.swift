import AppKit
import SwiftUI
import TranslationCore

@MainActor
final class TranslationWindow: NSObject, NSWindowDelegate {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 820, height: 460),
                                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
    private let document = TranslationDocument()
    private let defaults = UserDefaults.standard
    private var work: Task<Void, Never>?
    private var providerFactory: (() throws -> any TranslationProvider)?

    override init() {
        super.init()
        panel.title = "划词翻译"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.minSize = NSSize(width: 500, height: 260)
        panel.delegate = self
        let host = NSHostingController(rootView: ComparisonView(
            document: document,
            onCopy: { [weak self] in self?.copyTranslation() },
            onCancel: { [weak self] in self?.cancel() },
            onRetry: { [weak self] in self?.translatePending() }
        ))
        host.sizingOptions = []
        panel.contentViewController = host
    }

    func present(_ text: String, model: ModelChoice, provider: @escaping () throws -> any TranslationProvider) {
        work?.cancel()
        providerFactory = provider
        document.model = model.title
        document.rows = []
        document.copied = false
        document.documentID = UUID()

        do {
            let segments = try TranslationText.segments(in: text)
            document.rows = segments.map { TranslationDocument.Row(segment: $0) }
            translatePending()
        } catch {
            document.phase = .failed(error.localizedDescription, canRetry: false)
        }

        if !panel.isVisible {
            let mouse = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
                let available = screen.visibleFrame
                let width = defaults.object(forKey: "readerWidth") as? Double ?? 820
                let height = defaults.object(forKey: "readerHeight") as? Double ?? 460
                let size = NSSize(width: min(max(width, panel.minSize.width), available.width),
                                  height: min(max(height, panel.minSize.height), available.height))
                panel.setFrame(NSRect(x: available.midX - size.width / 2, y: available.midY - size.height / 2,
                                      width: size.width, height: size.height), display: true)
            }
        }
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        panel.makeKeyAndOrderFront(nil)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        defaults.set(panel.frame.width, forKey: "readerWidth")
        defaults.set(panel.frame.height, forKey: "readerHeight")
    }

    func windowWillClose(_ notification: Notification) {
        work?.cancel()
        work = nil
        providerFactory = nil
        document.rows = []
    }

    private func translatePending() {
        work?.cancel()
        guard let providerFactory else { return }
        let pending = document.rows.filter { $0.translation == nil }.map(\.segment)
        guard !pending.isEmpty else {
            document.phase = .finished
            return
        }
        let provider: any TranslationProvider
        do {
            provider = try providerFactory()
        } catch {
            document.phase = .failed(error.localizedDescription, canRetry: true)
            return
        }
        document.phase = .translating
        work = Task { [weak self] in
            do {
                for batch in TranslationText.batches(pending) {
                    try Task.checkCancellation()
                    let result = try await provider.translate(batch)
                    try Task.checkCancellation()
                    guard let self else { return }
                    guard batch.allSatisfy({ result[$0.id] != nil }) else { throw TranslationError.incompleteResponse }
                    var rows = self.document.rows
                    for segment in batch { rows[segment.id].translation = result[segment.id] }
                    self.document.rows = rows
                }
                self?.document.phase = .finished
            } catch {
                guard !Task.isCancelled else { return }
                let message: String
                if let networkError = error as? URLError, networkError.code == .timedOut {
                    message = "模型响应超时，可以重试。"
                } else if error is URLError {
                    message = "无法连接模型服务，请检查网络连接后重试。"
                } else {
                    message = error.localizedDescription
                }
                self?.document.phase = .failed(message, canRetry: true)
            }
        }
    }

    private func cancel() {
        work?.cancel()
        document.phase = .cancelled
    }

    private func copyTranslation() {
        let text = document.rows.compactMap(\.translation).joined(separator: "\n\n")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        document.copied = NSPasteboard.general.setString(text, forType: .string)
    }
}

@MainActor
private final class TranslationDocument: ObservableObject {
    struct Row: Identifiable {
        let segment: TranslationSegment
        var translation: String?
        var id: Int { segment.id }
    }

    enum Phase {
        case translating
        case finished
        case failed(String, canRetry: Bool)
        case cancelled
    }

    @Published var rows: [Row] = []
    @Published var phase: Phase = .finished
    @Published var model = ""
    @Published var documentID = UUID()
    @Published var copied = false
}

private struct ComparisonView: View {
    @ObservedObject var document: TranslationDocument
    let onCopy: () -> Void
    let onCancel: () -> Void
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(document.model)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: onCopy) {
                    Label(document.copied ? "已复制" : "复制译文", systemImage: document.copied ? "checkmark" : "doc.on.doc")
                }
                .disabled(!canCopy)
            }
            .padding(.horizontal, 19)
            .frame(height: 41)
            Divider()
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                        Color.clear.frame(height: 0).id("documentTop").accessibilityHidden(true)
                        Section {
                            ForEach(document.rows) { row in
                                HStack(alignment: .top, spacing: 0) {
                                    cell(row.segment.text)
                                    cell(row.translation ?? "")
                                }
                                .overlay { columnDivider }
                                Divider()
                            }
                        } header: {
                            headers
                        }
                    }
                }
                .id(document.documentID)
                .onChange(of: document.documentID) { _ in scroll.scrollTo("documentTop", anchor: .top) }
                .background(Color(nsColor: .textBackgroundColor))
            }
            statusBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var headers: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("英文原文").padding(.horizontal, 20).frame(maxWidth: .infinity, alignment: .leading)
                Text("中文译文").foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 20).frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 12, weight: .semibold))
            .frame(height: 34)
            .overlay { columnDivider }
            Divider()
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var columnDivider: some View {
        Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func cell(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 14))
            .lineSpacing(5)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(.horizontal, 20)
            .padding(.vertical, 15)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
    }

    private var canCopy: Bool {
        if case .finished = document.phase { return !document.rows.isEmpty }
        return false
    }

    @ViewBuilder private var statusBar: some View {
        switch document.phase {
        case .translating:
            footer("正在翻译 · \(document.rows.filter { $0.translation != nil }.count)/\(document.rows.count)",
                   spinning: true, actionTitle: "取消", action: onCancel)
        case .failed(let message, let canRetry):
            footer(message, actionTitle: canRetry ? "重试" : nil, action: onRetry)
        case .cancelled:
            footer("翻译已取消", actionTitle: "继续翻译", action: onRetry)
        case .finished:
            EmptyView()
        }
    }

    private func footer(_ message: String, spinning: Bool = false,
                        actionTitle: String?, action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 9) {
                if spinning { ProgressView().controlSize(.small) }
                Text(message).foregroundStyle(.secondary)
                Spacer()
                if let actionTitle { Button(actionTitle, action: action) }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 19)
            .padding(.vertical, 9)
        }
    }
}
