import Foundation

struct CodexTranslation {
    let model: SubscriptionModel
    let effort: ReasoningEffort
    let recordUsage: (@Sendable (APIUsageSample) async -> Void)?

    func translate(_ segments: [TranslationSegment], using cli: LocalCLI,
                   onSegment: @Sendable (TranslationSegment) async -> Void) async throws -> [TranslationSegment] {
        var output = TranslationOutputStream(segments: segments)
        var rows: [TranslationSegment] = []
        var activeItem: String?
        let content = try await complete(TranslationOutput.request(segments), using: cli) { item, delta in
            if item != activeItem, rows.isEmpty {
                output = TranslationOutputStream(segments: segments)
                activeItem = item
            }
            guard item == activeItem else { return }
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

    func complete(_ prompt: ModelTextRequest, using cli: LocalCLI,
                  onDelta: (String, String) async throws -> Void = { _, _ in }) async throws -> String {
        var tokens: UInt64?
        var sentTurn = false
        var finalText: String?
        var streamedText = ""
        var streamedItem: String?

        do {
            let status = try await cli.connect(Self.arguments) { directory, writer, lines in
                var rpc = RPC(writer: writer, lines: lines)
                try rpc.send("initialize", id: 1, params: [
                    "clientInfo": ["name": "selection_translate", "title": "SelectionTranslate", "version": "0.1.0"],
                    "capabilities": ["experimentalApi": true]
                ])
                _ = try await rpc.response(1)
                try rpc.send("initialized")
                try rpc.send("account/read", id: 2, params: ["refreshToken": false])
                guard let account = try await rpc.response(2)["account"] as? [String: Any], account["type"] as? String == "chatgpt" else {
                    throw LocalCLIError.subscriptionRequired("codex login")
                }

                try rpc.send("config/read", id: 3, params: ["cwd": directory.path, "includeLayers": false])
                guard let config = try await rpc.response(3)["config"] as? [String: Any] else { throw Failure.invalidResponse }
                guard Self.isOfficial(config["chatgpt_base_url"], host: "chatgpt.com"),
                      Self.isOfficial(config["openai_base_url"], host: "api.openai.com") else { throw Failure.customEndpoint }
                let servers = config["mcp_servers"] as? [String: Any] ?? [:]
                let disabledServers = servers.mapValues { _ in ["enabled": false] }

                try rpc.send("thread/start", id: 4, params: [
                    "cwd": directory.path, "ephemeral": true, "model": model.rawValue, "modelProvider": "openai",
                    "sandbox": "read-only", "approvalPolicy": "never",
                    "baseInstructions": prompt.instructions + "\n不要调用工具。",
                    "config": ["mcp_servers": disabledServers]
                ])
                guard let thread = try await rpc.response(4)["thread"] as? [String: Any],
                      let threadID = thread["id"] as? String else { throw Failure.invalidResponse }
                guard thread["ephemeral"] as? Bool == true else { throw Failure.persistentSession }

                try rpc.send("turn/start", id: 5, params: [
                    "threadId": threadID, "effort": effort.rawValue, "outputSchema": prompt.schema,
                    "input": [["type": "text", "text": prompt.inputText, "text_elements": []]]
                ])
                sentTurn = true

                while let message = try await rpc.receive() {
                    if message["id"] as? Int == 5, message["error"] != nil { throw Failure.invalidResponse }
                    guard let method = message["method"] as? String,
                          let params = message["params"] as? [String: Any],
                          params["threadId"] as? String == threadID else { continue }
                    switch method {
                    case "item/agentMessage/delta":
                        guard let delta = params["delta"] as? String, let item = params["itemId"] as? String else { continue }
                        if item != streamedItem {
                            streamedItem = item
                            streamedText = ""
                            finalText = nil
                        }
                        streamedText += delta
                        try await onDelta(item, delta)
                    case "item/completed":
                        if let item = params["item"] as? [String: Any], item["type"] as? String == "agentMessage" {
                            finalText = item["text"] as? String
                        }
                    case "thread/tokenUsage/updated":
                        let usage = params["tokenUsage"] as? [String: Any]
                        let last = usage?["last"] as? [String: Any]
                        tokens = last?["totalTokens"] as? UInt64 ?? tokens
                    case "turn/completed":
                        let turn = params["turn"] as? [String: Any]
                        guard turn?["status"] as? String == "completed" else { throw LocalCLIError.remoteFailure(model.title) }
                        // Closing this invocation's stdio also shuts down the server that owns the in-memory session.
                        return
                    default:
                        break
                    }
                }
                throw Failure.invalidResponse
            }
            guard status == 0 else { throw LocalCLIError.remoteFailure(model.title) }
        } catch {
            if sentTurn { await report(tokens) }
            throw error
        }
        await report(tokens)
        return finalText ?? streamedText
    }

    private func report(_ tokens: UInt64?) async {
        await recordUsage?(APIUsageSample(apiHost: model.service.usageID, modelID: model.rawValue, tokens: tokens))
    }

    private static func isOfficial(_ value: Any?, host: String) -> Bool {
        guard let address = value as? String else { return true }
        guard let url = URLComponents(string: address) else { return false }
        return url.scheme == "https" && url.host == host && url.user == nil && url.password == nil
            && (url.port == nil || url.port == 443)
    }

    private static let arguments = ["app-server", "--stdio", "-c", "model_provider=\"openai\"",
                                    "-c", "web_search=\"disabled\"", "-c", "approval_policy=\"never\""]
        + ["shell_tool", "unified_exec", "apps", "plugins", "hooks", "multi_agent", "multi_agent_v2", "browser_use",
           "computer_use", "view_image", "skill_search", "skill_mcp_dependency_install", "image_generation", "code_mode"]
            .flatMap { ["--disable", $0] }

    private enum Failure: LocalizedError {
        case invalidResponse
        case customEndpoint
        case persistentSession

        var errorDescription: String? {
            switch self {
            case .invalidResponse: "Codex CLI 没有返回完整译文。请确认官方 CLI 已更新，并检查连接后重试。"
            case .customEndpoint: "Codex CLI 配置了自定义服务地址。请恢复官方地址后重试订阅翻译。"
            case .persistentSession: "Codex CLI 未创建临时会话。请更新官方 CLI 后重试。"
            }
        }
    }

    private struct RPC {
        let writer: FileHandle
        var lines: LocalCLI.OutputLines

        func send(_ method: String, id: Int? = nil, params: [String: Any]? = nil) throws {
            var message: [String: Any] = ["method": method]
            message["id"] = id
            message["params"] = params
            try write(message)
        }

        private func write(_ message: [String: Any]) throws {
            var data = try JSONSerialization.data(withJSONObject: message)
            data.append(10)
            try writer.write(contentsOf: data)
        }

        mutating func receive() async throws -> [String: Any]? {
            while let line = try await lines.next() {
                guard let message = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
                if let id = message["id"], message["method"] != nil {
                    try write(["id": id, "error": ["code": -32601, "message": "Translation does not support tool requests."]])
                } else {
                    return message
                }
            }
            return nil
        }

        mutating func response(_ id: Int) async throws -> [String: Any] {
            while let message = try await receive() {
                guard message["id"] as? Int == id else { continue }
                guard let result = message["result"] as? [String: Any] else { throw Failure.invalidResponse }
                return result
            }
            throw Failure.invalidResponse
        }
    }
}
