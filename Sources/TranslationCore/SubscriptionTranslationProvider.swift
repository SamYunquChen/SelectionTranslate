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
        let rows = try await translate(segments) { _ in }
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.text) })
    }

    public func translateProgressively(_ segments: [TranslationSegment],
                                       onSegment: @Sendable (TranslationSegment) async -> Void) async throws {
        _ = try await translate(segments, onSegment: onSegment)
    }

    public func lookupWord(_ word: String) async throws -> WordEntry {
        let cli = try LocalCLI(executable: model.service.executable)
        let prompt = try WordLookupOutput.request(word)
        let content: String
        switch model.service {
        case .codex:
            let codex = CodexTranslation(model: model, effort: effort, recordUsage: recordUsage)
            content = try await codex.complete(prompt, using: cli)
        case .claude:
            try await model.service.checkLogin(using: cli)
            content = try await completeWithClaude(prompt, using: cli)
        }
        return try WordLookupOutput.decode(content)
    }

    private func translate(_ segments: [TranslationSegment],
                           onSegment: @Sendable (TranslationSegment) async -> Void) async throws -> [TranslationSegment] {
        guard !segments.isEmpty else { return [] }
        let cli = try LocalCLI(executable: model.service.executable)
        if model.service == .codex {
            let codex = CodexTranslation(model: model, effort: effort, recordUsage: recordUsage)
            return try await codex.translate(segments, using: cli, onSegment: onSegment)
        }
        try await model.service.checkLogin(using: cli)
        return try await translateWithClaude(segments, using: cli, onSegment: onSegment)
    }

    private func translateWithClaude(_ segments: [TranslationSegment], using cli: LocalCLI,
                                     onSegment: @Sendable (TranslationSegment) async -> Void) async throws -> [TranslationSegment] {
        var output = TranslationOutputStream(segments: segments)
        var rows: [TranslationSegment] = []
        let content = try await completeWithClaude(TranslationOutput.request(segments), using: cli) { delta in
            for row in try output.append(delta) {
                rows.append(row)
                await onSegment(row)
            }
        }
        for row in try output.finish(finalText: content) {
            rows.append(row)
            await onSegment(row)
        }
        return rows
    }

    private func completeWithClaude(_ prompt: ModelTextRequest, using cli: LocalCLI,
                                    onDelta: (String) async throws -> Void = { _ in }) async throws -> String {
        var streamedText = ""
        var finalText: String?
        var tokens: UInt64?
        var completed = false
        var failure: LocalCLIError?

        do {
            let status = try await cli.run(claudeArguments(instructions: prompt.instructions), input: prompt.input) { line in
                guard let event = try? JSONDecoder().decode(OutputEvent.self, from: Data(line.utf8)) else { return }
                if let reported = event.usage?.total { tokens = reported }
                switch event.type {
                case "stream_event" where event.event?.delta?.type == "text_delta":
                    if let delta = event.event?.delta?.text {
                        streamedText += delta
                        try await onDelta(delta)
                    }
                case "result":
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
        } catch {
            await recordUsage?(APIUsageSample(apiHost: model.service.usageID, modelID: model.rawValue, tokens: tokens))
            throw error
        }
        await recordUsage?(APIUsageSample(apiHost: model.service.usageID, modelID: model.rawValue, tokens: tokens))
        return finalText ?? streamedText
    }

    private func claudeArguments(instructions: String) -> [String] {
        ["-p", "--restricted", "--no-session-persistence", "--tools", "", "--disable-slash-commands",
         "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
         "--output-format", "stream-json", "--verbose", "--include-partial-messages",
         "--system-prompt", instructions, "--model", model.rawValue, "--effort", effort.rawValue]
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
        let event: StreamEvent?
        let result: String?
        let usage: Usage?
        enum CodingKeys: String, CodingKey {
            case type, subtype, event, result, usage
            case isError = "is_error"
        }
    }
}
