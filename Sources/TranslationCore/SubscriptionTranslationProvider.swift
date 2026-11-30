import Foundation

public enum SubscriptionService: String, Sendable {
    case codex, claude

    public var title: String { self == .codex ? "GPT（ChatGPT 订阅）" : "Claude（Claude 订阅）" }
    public var usageID: String { self == .codex ? "codex-cli" : "claude-code-cli" }
    fileprivate var executable: String { self == .codex ? "codex" : "claude" }
    fileprivate var loginCommand: String { self == .codex ? "codex login" : "claude auth login" }

    public func checkLogin() async throws {
        let cli = try LocalCLI(executable: executable)
        try await checkLogin(using: cli)
    }

    fileprivate func checkLogin(using cli: LocalCLI) async throws {
        var output = ""
        let arguments = self == .codex ? ["login", "status"] : ["auth", "status", "--json"]
        let status = try await cli.run(arguments, captureErrors: self == .codex) { output += $0 + "\n" }
        if status == 0 {
            switch self {
            case .codex:
                if output.split(whereSeparator: \.isNewline).contains("Logged in using ChatGPT") { return }
            case .claude:
                if let login = try? JSONDecoder().decode(ClaudeLogin.self, from: Data(output.utf8)),
                   login.loggedIn, login.authMethod == "claude.ai", login.apiProvider == "firstParty",
                   let plan = login.subscriptionType?.lowercased(),
                   plan == "pro" || plan.hasPrefix("max") || plan == "ultra" { return }
            }
        }
        throw LocalCLIError.subscriptionRequired(loginCommand)
    }

    private struct ClaudeLogin: Decodable {
        let loggedIn: Bool
        let authMethod: String?
        let apiProvider: String?
        let subscriptionType: String?
    }
}

public enum SubscriptionModel: String, CaseIterable, Sendable {
    case gptSol = "gpt-6.2-sol"
    case gptAstra = "gpt-6.2-astra"
    case gptLuna = "gpt-6-luna"
    case claudeSonnet = "claude-sonnet-5-5"
    case claudeOpus = "claude-opus-5-5"
    case claudeHaiku = "claude-haiku-5-5"

    public var service: SubscriptionService {
        switch self {
        case .gptSol, .gptAstra, .gptLuna: .codex
        case .claudeSonnet, .claudeOpus, .claudeHaiku: .claude
        }
    }

    public var title: String {
        switch self {
        case .gptSol: "GPT-6.2 Sol"
        case .gptAstra: "GPT-6.2 Astra"
        case .gptLuna: "GPT-6 Luna"
        case .claudeSonnet: "Claude Sonnet 5.5"
        case .claudeOpus: "Claude Opus 5.5"
        case .claudeHaiku: "Claude Haiku 5.5"
        }
    }

    public var availableReasoningEfforts: [ReasoningEffort] {
        [.low, .medium, .high, .xhigh, .max]
    }

    public func resolveReasoningEffort(_ preferred: ReasoningEffort?) -> ReasoningEffort {
        if let preferred, availableReasoningEfforts.contains(preferred) { return preferred }
        return .low
    }
}

public struct SubscriptionTranslationProvider: TranslationProvider {
    private let model: SubscriptionModel
    private let effort: ReasoningEffort
    private let recordUsage: (@Sendable (APIUsageSample) async -> Void)?

    public init(model: SubscriptionModel, reasoningEffort: ReasoningEffort? = nil,
                recordUsage: (@Sendable (APIUsageSample) async -> Void)? = nil) {
        self.model = model
        effort = model.resolveReasoningEffort(reasoningEffort)
        self.recordUsage = recordUsage
    }

    public func translate(_ segments: [TranslationSegment]) async throws -> [Int: String] {
        guard !segments.isEmpty else { return [:] }
        let cli = try LocalCLI(executable: model.service.executable)
        try await model.service.checkLogin(using: cli)
        let rows = try await run(segments, using: cli) { _ in }
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.text) })
    }

    public func translateProgressively(_ segments: [TranslationSegment],
                                       onSegment: @Sendable (TranslationSegment) async -> Void) async throws {
        guard !segments.isEmpty else { return }
        let cli = try LocalCLI(executable: model.service.executable)
        try await model.service.checkLogin(using: cli)
        if model.service == .claude {
            _ = try await run(segments, using: cli, onSegment: onSegment)
        } else {
            // Codex exec reports completed messages. Send one row at a time so the reader can update between runs.
            for segment in segments {
                try Task.checkCancellation()
                _ = try await run([segment], using: cli, onSegment: onSegment)
            }
        }
    }

    private func run(_ segments: [TranslationSegment], using cli: LocalCLI,
                     onSegment: @Sendable (TranslationSegment) async -> Void) async throws -> [TranslationSegment] {
        let json = try JSONEncoder().encode(segments)
        var output = TranslationOutputStream(segments: segments)
        var rows: [TranslationSegment] = []
        var finalText: String?
        var tokens: UInt64?
        var completed = false
        var failure: LocalCLIError?

        do {
            let instructions = model.service == .codex ? TranslationOutput.instructions : nil
            let status = try await cli.run(arguments, input: json, codexInstructions: instructions) { line in
                guard let event = try? JSONDecoder().decode(OutputEvent.self, from: Data(line.utf8)) else { return }
                if let reported = event.usage?.total { tokens = reported }
                switch (model.service, event.type) {
                case (.codex, "item.completed") where event.item?.type == "agent_message":
                    finalText = event.item?.text
                case (.codex, "turn.completed"):
                    completed = true
                case (.codex, "turn.failed"), (.codex, "error"):
                    failure = .remoteFailure(model.title)
                case (.claude, "stream_event") where event.event?.delta?.type == "text_delta":
                    if let delta = event.event?.delta?.text {
                        for row in try output.append(delta) {
                            rows.append(row)
                            await onSegment(row)
                        }
                    }
                case (.claude, "result"):
                    completed = event.isError != true && event.subtype == "success"
                    if completed { finalText = event.result }
                    else if event.result?.contains("the network this request came from isn't allowed") == true {
                        failure = .claudeNetworkRejected
                    } else {
                        failure = .remoteFailure(model.title)
                    }
                default:
                    break
                }
            }
            guard status == 0, completed else { throw failure ?? .remoteFailure(model.title) }
            for row in try output.finish(finalText: finalText) {
                rows.append(row)
                await onSegment(row)
            }
        } catch {
            await recordUsage?(APIUsageSample(apiHost: model.service.usageID, modelID: model.rawValue, tokens: tokens))
            throw error
        }
        await recordUsage?(APIUsageSample(apiHost: model.service.usageID, modelID: model.rawValue, tokens: tokens))
        return rows
    }

    private var arguments: [String] {
        switch model.service {
        case .claude:
            return ["-p", "--restricted", "--no-session-persistence", "--tools", "", "--disable-slash-commands",
                    "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
                    "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                    "--system-prompt", TranslationOutput.instructions, "--model", model.rawValue, "--effort", effort.rawValue]
        case .codex:
            let disabled = ["shell_tool", "unified_exec", "apps", "plugins", "hooks", "multi_agent_v2",
                            "browser_use", "computer_use"]
            return ["exec", "--skip-git-repo-check", "--ignore-user-config", "--ephemeral", "--json", "--sandbox", "read-only",
                    "-c", "approval_policy=\"never\"", "-c", "web_search=\"disabled\"",
                    "--model", model.rawValue, "-c", "model_reasoning_effort=\"\(effort.rawValue)\""]
                + disabled.flatMap { ["--disable", $0] } + ["-"]
        }
    }

    private struct OutputEvent: Decodable {
        struct Message: Decodable { let type: String; let text: String? }
        struct StreamEvent: Decodable { let delta: Message? }
        struct Usage: Decodable {
            let inputTokens: UInt64
            let outputTokens: UInt64
            let cacheCreation: UInt64?
            let cacheRead: UInt64?
            enum CodingKeys: String, CodingKey {
                case inputTokens = "input_tokens"
                case outputTokens = "output_tokens"
                case cacheCreation = "cache_creation_input_tokens"
                case cacheRead = "cache_read_input_tokens"
            }
            var total: UInt64 { inputTokens + outputTokens + (cacheCreation ?? 0) + (cacheRead ?? 0) }
        }
        let type: String
        let subtype: String?
        let isError: Bool?
        let item: Message?
        let event: StreamEvent?
        let result: String?
        let usage: Usage?
        enum CodingKeys: String, CodingKey {
            case type, subtype, item, event, result, usage
            case isError = "is_error"
        }
    }
}
