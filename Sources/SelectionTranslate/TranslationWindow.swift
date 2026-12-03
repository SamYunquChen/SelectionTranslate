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
    private var recognize: (() async throws -> (String, ChatCompletionsProvider))?
    private var firstDisplay: (startedAt: DispatchTime, record: (UInt64) -> Void)?
    private var clickMonitors: [Any] = []

    override init() {
        super.init()
        panel.title = "划词翻译"
        panel.titlebarSeparatorStyle = .none
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.minSize = NSSize(width: 500, height: 260)
        panel.delegate = self
        let host = NSHostingController(rootView: ComparisonView(
            document: document,
            onCancel: { [weak self] in self?.cancel() },
            onRetry: { [weak self] in self?.retry() },
            onTranslationShown: { [weak self] documentID in self?.translationDidAppear(in: documentID) }
        ))
        host.sizingOptions = []
        panel.contentViewController = host
    }

    func present(_ text: String, startedAt: DispatchTime, title: String, onFirstDisplay: @escaping (UInt64) -> Void,
                 provider: @escaping () throws -> any TranslationProvider) {
        reset(title: title, startedAt: startedAt, onFirstDisplay: onFirstDisplay)
        providerFactory = provider
        prepare(text)
        showPanel()
    }

    func presentScreenshot(_ png: Data, startedAt: DispatchTime, onFirstDisplay: @escaping (UInt64) -> Void,
                           provider: @escaping () throws -> ChatCompletionsProvider) {
        reset(title: "截图翻译", startedAt: startedAt, onFirstDisplay: onFirstDisplay)
        recognize = {
            let api = try provider()
            return (try await api.recognizeScreenshot(png), api)
        }
        recognizeScreenshot()
        showPanel()
    }

    private func reset(title: String, startedAt: DispatchTime, onFirstDisplay: @escaping (UInt64) -> Void) {
        work?.cancel()
        work = nil
        recognize = nil
        providerFactory = nil
        firstDisplay = (startedAt, onFirstDisplay)
        panel.title = title
        document.rows = []
        document.entry = nil
        document.word = nil
        document.documentID = UUID()
    }

    private func prepare(_ text: String) {
        document.word = TranslationText.singleEnglishWord(in: text)
        do {
            if document.word == nil {
                let segments = try TranslationText.segments(in: text)
                document.rows = segments.map { TranslationDocument.Row(segment: $0) }
            }
            translatePending()
        } catch {
            document.phase = .failed(error.localizedDescription, canRetry: false)
        }
    }

    private func showPanel() {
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
        monitorOutsideClicks()
    }

    private func recognizeScreenshot() {
        guard let recognize else { return }
        work?.cancel()
        document.phase = .recognizing
        work = Task { [weak self] in
            do {
                let (text, provider) = try await recognize()
                try Task.checkCancellation()
                guard let self else { return }
                self.work = nil
                self.recognize = nil
                self.providerFactory = { provider }
                self.prepare(text)
            } catch {
                guard !Task.isCancelled else { return }
                let recognitionError = error as? TranslationError
                let canRetry = recognitionError != .noEnglishInScreenshot && recognitionError != .screenshotTooLarge
                if !canRetry { self?.recognize = nil }
                self?.document.phase = .failed(Self.failureMessage(error), canRetry: canRetry)
            }
        }
    }

    func dismiss() {
        if panel.isVisible { panel.close() }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        defaults.set(panel.frame.width, forKey: "readerWidth")
        defaults.set(panel.frame.height, forKey: "readerHeight")
    }

    func windowWillClose(_ notification: Notification) {
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors.removeAll()
        work?.cancel()
        work = nil
        recognize = nil
        providerFactory = nil
        firstDisplay = nil
        document.rows = []
        document.word = nil
        document.entry = nil
    }

    private func monitorOutsideClicks() {
        guard clickMonitors.isEmpty else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }) {
            clickMonitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            let windowNumber = event.windowNumber
            MainActor.assumeIsolated {
                if let self, windowNumber != self.panel.windowNumber { self.dismiss() }
            }
            return event
        }) {
            clickMonitors.append(monitor)
        }
    }

    private func translatePending() {
        work?.cancel()
        guard let providerFactory else { return }
        let word = document.word
        let pending = document.rows.filter { $0.translation == nil }.map(\.segment)
        guard document.entry == nil, word != nil || !pending.isEmpty else {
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
        let documentID = document.documentID
        work = Task { [weak self] in
            do {
                if let word {
                    let entry = try await provider.lookupWord(word)
                    try Task.checkCancellation()
                    guard self?.document.documentID == documentID else { return }
                    self?.document.entry = entry
                } else {
                    for batch in TranslationText.batches(pending) {
                        try Task.checkCancellation()
                        try await provider.translateProgressively(batch) { [weak self] segment in
                            guard !Task.isCancelled else { return }
                            await self?.display(segment, in: documentID)
                        }
                    }
                }
                try Task.checkCancellation()
                self?.document.phase = .finished
            } catch {
                guard !Task.isCancelled else { return }
                self?.document.phase = .failed(Self.failureMessage(error), canRetry: true)
            }
        }
    }

    private static func failureMessage(_ error: Error) -> String {
        if let networkError = error as? URLError {
            return networkError.code == .timedOut ? "模型响应超时，可以重试。" : "无法连接模型服务，请检查网络连接后重试。"
        }
        return error.localizedDescription
    }

    private func display(_ segment: TranslationSegment, in documentID: UUID) {
        guard document.documentID == documentID, document.rows.indices.contains(segment.id),
              document.rows[segment.id].translation == nil else { return }
        document.rows[segment.id].translation = segment.text
    }

    private func cancel() {
        work?.cancel()
        document.phase = .cancelled(whileRecognizing: recognize != nil)
    }

    private func retry() {
        if let firstDisplay {
            self.firstDisplay = (.now(), firstDisplay.record)
        }
        if recognize != nil { recognizeScreenshot() } else { translatePending() }
    }

    private func translationDidAppear(in documentID: UUID) {
        guard documentID == document.documentID, panel.isVisible, let firstDisplay else { return }
        self.firstDisplay = nil
        let elapsed = DispatchTime.now().uptimeNanoseconds - firstDisplay.startedAt.uptimeNanoseconds
        Task { firstDisplay.record(elapsed) }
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
        case recognizing
        case translating
        case finished
        case failed(String, canRetry: Bool)
        case cancelled(whileRecognizing: Bool)
    }

    @Published var rows: [Row] = []
    @Published var word: String?
    @Published var entry: WordEntry?
    @Published var phase: Phase = .finished
    @Published var documentID = UUID()
}

private struct ComparisonView: View {
    @ObservedObject var document: TranslationDocument
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onTranslationShown: (UUID) -> Void

    var body: some View {
        let documentID = document.documentID
        VStack(spacing: 0) {
            ScrollView {
                if let word = document.word {
                    WordEntryView(word: word, entry: document.entry) {
                        onTranslationShown(documentID)
                    }
                    .id(documentID)
                } else if !document.rows.isEmpty {
                    LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                        Section {
                            ForEach(document.rows) { row in
                                HStack(alignment: .top, spacing: 0) {
                                    cell(row.segment.text)
                                    if let translation = row.translation, !translation.isEmpty {
                                        cell(translation).id(documentID).onAppear { onTranslationShown(documentID) }
                                    } else {
                                        cell("")
                                    }
                                }
                            }
                        } header: {
                            headers
                        }
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
            statusBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var headers: some View {
        HStack(spacing: 0) {
            columnHeader("英文原文").foregroundStyle(.secondary)
            columnHeader("中文译文").foregroundStyle(Color.accentColor)
        }
        .font(.system(size: 12, weight: .semibold))
        .frame(height: 27)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func columnHeader(_ title: String) -> some View {
        Text(title)
            .padding(.horizontal, 14)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private func cell(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 14))
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private var statusBar: some View {
        switch document.phase {
        case .recognizing:
            footer("正在识别截图…", spinning: true, actionTitle: "取消", action: onCancel)
        case .translating:
            footer(document.word != nil ? "正在查词…" : "正在翻译 · \(document.rows.filter { $0.translation != nil }.count)/\(document.rows.count)",
                   spinning: true, actionTitle: "取消", action: onCancel)
        case .failed(let message, let canRetry):
            footer(message, actionTitle: canRetry ? "重试" : nil, action: onRetry)
        case .cancelled(let whileRecognizing):
            if whileRecognizing {
                footer("截图识别已取消", actionTitle: "重新识别", action: onRetry)
            } else {
                footer(document.word != nil ? "查词已取消" : "翻译已取消",
                       actionTitle: document.word != nil ? "重新查词" : "继续翻译", action: onRetry)
            }
        case .finished:
            EmptyView()
        }
    }

    private func footer(_ message: String, spinning: Bool = false,
                        actionTitle: String?, action: @escaping () -> Void) -> some View {
        HStack(spacing: 9) {
            if spinning { ProgressView().controlSize(.small) }
            Text(message).foregroundStyle(.secondary)
            Spacer()
            if let actionTitle { Button(actionTitle, action: action) }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
    }
}
