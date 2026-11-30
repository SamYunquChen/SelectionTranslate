import AppKit
import SwiftUI
import TranslationCore

@MainActor
final class UsageStatisticsStore: ObservableObject {
    @Published private(set) var statistics: UsageStatistics
    @Published private(set) var storageError: String?
    private let file: URL
    private let mayWrite: Bool

    init(file: URL = URL.applicationSupportDirectory.appending(path: "SelectionTranslate/usage.json")) {
        self.file = file
        do {
            statistics = try JSONDecoder().decode(UsageStatistics.self, from: Data(contentsOf: file))
            mayWrite = true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            statistics = UsageStatistics()
            mayWrite = true
        } catch {
            statistics = UsageStatistics()
            mayWrite = false
            storageError = "无法读取历史统计。当前仅显示本次运行的数据。"
        }
    }

    nonisolated func record(_ sample: APIUsageSample) async {
        await withCheckedContinuation { continuation in
            // The API test can complete while the key dialog is running a modal loop.
            RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking]) {
                MainActor.assumeIsolated {
                    self.statistics.record(sample)
                    self.save()
                }
                continuation.resume()
            }
        }
    }

    func recordFirstDisplay(apiHost: String, modelID: String, durationNanoseconds: UInt64) {
        statistics.recordFirstDisplay(apiHost: apiHost, modelID: modelID, durationNanoseconds: durationNanoseconds)
        save()
    }

    private func save() {
        guard mayWrite else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(statistics).write(to: file, options: .atomic)
            if storageError != nil { storageError = nil }
        } catch {
            storageError = "未能保存最新统计。"
        }
    }
}

@MainActor
final class UsageStatisticsWindow {
    private let panel: NSPanel

    init(store: UsageStatisticsStore) {
        let contentSize = NSSize(width: 640, height: 460)
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: contentSize),
                        styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.title = "使用统计"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.minSize = NSSize(width: 520, height: 300)
        let host = NSHostingController(rootView: UsageStatisticsView(store: store))
        host.sizingOptions = []
        panel.contentViewController = host
        panel.setContentSize(contentSize)
    }

    func show() {
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        if !panel.isVisible || !panel.isOnActiveSpace { panel.center() }
        panel.orderFrontRegardless()
    }
}

private struct UsageStatisticsView: View {
    @ObservedObject var store: UsageStatisticsStore
    private static let apiTitles = [
        "api.deepseek.com": "DeepSeek",
        "api.moonshot.cn": "Kimi 开放平台（中国大陆）",
        "api.moonshot.ai": "Kimi 开放平台（国际）",
        "api.kimi.com": "Kimi Coding Plan（中国大陆）",
        SubscriptionService.codex.usageID: SubscriptionService.codex.title,
        SubscriptionService.claude.usageID: SubscriptionService.claude.title
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text(store.statistics.totalTokens.formatted())
                        .font(.system(size: 32, weight: .semibold)).monospacedDigit()
                    Text("累计 token").foregroundStyle(.secondary)
                }
                apiTable
                if store.statistics.models.isEmpty {
                    Text("还没有模型调用记录。").foregroundStyle(.secondary)
                } else {
                    modelTable
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("token 按各服务报告的用量累计，含「测试 API」。")
                    Text("耗时从触发翻译到首段译文显示，每次翻译只计一次。")
                    let missing = store.statistics.requestsWithoutUsage
                    if missing > 0 {
                        Text("\(missing.formatted()) 次请求缺少 token 用量回报。")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if let message = store.storageError {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(22)
        }
    }

    private var apiTable: some View {
        let totals = Dictionary(uniqueKeysWithValues: store.statistics.apis.map { ($0.apiHost, $0.totalTokens) })
        let hosts = Set(Self.apiTitles.keys).union(totals.keys).sorted { apiTitle($0) < apiTitle($1) }
        return VStack(alignment: .leading, spacing: 10) {
            Text("各服务用量").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 9) {
                GridRow {
                    Text("服务")
                    Text("token").gridColumnAlignment(.trailing)
                }
                .font(.caption).foregroundStyle(.secondary)
                ForEach(hosts, id: \.self) { host in
                    GridRow {
                        Text(apiTitle(host))
                        Text((totals[host] ?? 0).formatted()).monospacedDigit()
                    }
                }
            }
        }
    }

    private var modelTable: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("模型平均首段译文耗时").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 9) {
                GridRow {
                    Text("模型")
                    Text("服务")
                    Text("翻译次数").gridColumnAlignment(.trailing)
                    Text("平均耗时").gridColumnAlignment(.trailing)
                }
                .font(.caption).foregroundStyle(.secondary)
                ForEach(store.statistics.models.sorted { ($0.apiHost, $0.modelID) < ($1.apiHost, $1.modelID) }) { model in
                    GridRow {
                        Text(modelTitle(model.modelID))
                        Text(apiTitle(model.apiHost)).foregroundStyle(.secondary)
                        Text(model.displayedTranslations.formatted()).monospacedDigit()
                        Text(model.averageFirstDisplayMilliseconds.map { "\($0.formatted()) ms" } ?? "—").monospacedDigit()
                    }
                }
            }
        }
    }

    private func apiTitle(_ host: String) -> String {
        Self.apiTitles[host] ?? host
    }

    private func modelTitle(_ id: String) -> String {
        switch id {
        case ChatModel.deepSeekFlash.id: ModelChoice.deepSeek.title
        case "kimi-k3.1-pro": "K3.1 Pro"
        default: SubscriptionModel(rawValue: id)?.title ?? KimiCodingModel(rawValue: id)?.title ?? id
        }
    }
}
