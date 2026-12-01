import Foundation
import Testing
@testable import TranslationCore

@Test func batchKeepsStableIDsAndGraphemes() throws {
    let word = "paragraph 👩🏽‍💻"
    let longLine = Array(repeating: word, count: 300).joined(separator: " ")
    let rows = try TranslationText.segments(in: "First\r\n\r\n\(longLine)\rLast")
    #expect(rows.first?.text == "First")
    #expect(rows.last?.text == "Last")
    #expect(rows.dropFirst().dropLast().map(\.text).joined(separator: " ") == longLine)
    #expect(rows.map(\.id) == Array(rows.indices))
    let batches = TranslationText.batches(rows)
    #expect(batches.count > 1)
    #expect(batches.flatMap { $0 } == rows)
    #expect(batches.allSatisfy { $0.count <= 16 && $0.map { $0.text.utf8.count }.reduce(0, +) <= 4_800 })
}

@Test func oversizedSelectionIsReported() {
    #expect(throws: TranslationError.selectionTooLong) {
        try TranslationText.segments(in: String(repeating: "汉", count: 60_000))
    }
}

@Test func dictionaryModeRecognizesWholeEnglishWords() {
    for (selection, word) in [("  ‘running’.\n", "running"), ("don’t", "don’t"),
                              ("well-known", "well-known"), ("cafe\u{301}", "café"), ("I", "I")] {
        #expect(TranslationText.singleEnglishWord(in: selection) == word)
    }
    for selection in ["look up", "one\ntwo", "foo.txt", "hello@example.net", "https://example.com", "word2", "汉字", " !!! "] {
        #expect(TranslationText.singleEnglishWord(in: selection) == nil)
    }
}

@Test func dictionaryRequestUsesStructuredEntryAndRecordsUsage() async throws {
    let usage = UsageSamples()
    let endpoint = try #require(URL(string: "https://test.example/word-entry"))
    let provider = ChatCompletionsProvider(model: ChatModel(endpoint: endpoint, id: "sample", options: .kimi),
                                           apiKey: "test-value", session: stubSession(), recordUsage: { sample in
                                               await usage.append(sample)
                                           })
    let entry = try await provider.lookupWord("Suffix")
    #expect(entry.britishIPA == "/ˈsʌfɪks/")
    #expect(entry.senses.map(\.translations) == [["后缀", "词尾"], ["给…加后缀", "在…末尾附加"]])
    #expect(entry.senses.first?.definition == "构词时附加在词干末尾的成分。")
    #expect(entry.senses.first?.exampleTranslation == "-less 是一个后缀。")
    #expect(await usage.samples.map(\.tokens) == [120])
}

@Test func dictionaryRejectsAnEntryWithoutChineseTranslations() {
    for response in [#"{"senses":[]}"#,
                     #"{"senses":[{"partOfSpeech":"名词","definition":"在末尾附加的成分。"}]}"#,
                     #"{"senses":[{"partOfSpeech":"名词","translations":[]}]}"#,
                     #"{"senses":[{"partOfSpeech":"名词","translations":["ending"]}]}"#] {
        #expect(throws: TranslationError.invalidResponse) { try WordLookupOutput.decode(response) }
    }
}

@Test func deepSeekRequestUsesFlashAndMapsReorderedResults() async throws {
    let provider = ChatCompletionsProvider(model: .deepSeekFlash, apiKey: "test-value", session: stubSession())
    let rows = try TranslationText.segments(in: "A short sentence.\nAnother paragraph.")
    let result = try await provider.translate(rows)
    #expect(result == [0: "一个短句。", 1: "另一段。"])
}

@Test(arguments: [ReasoningEffort.low, .high, .max])
func deepSeekEnablesRequestedReasoning(_ effort: ReasoningEffort) async throws {
    let provider = ChatCompletionsProvider(model: .deepSeekFlash, apiKey: "test-value", reasoningEffort: effort, session: stubSession())
    let rows = try TranslationText.segments(in: "A short sentence.\n\(effort.rawValue)")
    #expect(try await provider.translate(rows)[1] == "另一段。")
}

@Test func kimiRequestUsesLowReasoningAndStructuredOutput() async throws {
    let mainland = ChatModel.kimiPro(mainland: true)
    #expect(mainland.endpoint.host == "api.moonshot.cn")
    #expect(ChatModel.kimiPro(mainland: false).endpoint.host == "api.moonshot.ai")
    let provider = ChatCompletionsProvider(model: mainland, apiKey: "test-value", session: stubSession())
    let rows = try TranslationText.segments(in: "A short sentence.\nAnother paragraph.")
    let result = try await provider.translate(rows)
    #expect(result[1] == "另一段。")
}

@Test(arguments: KimiCodingModel.allCases)
func kimiCodingPlanUsesSelectedModelAndReadsFencedJSON(_ model: KimiCodingModel) async throws {
    let provider = ChatCompletionsProvider(model: .kimiCodingPlanChina(model), apiKey: "test-value",
                                           reasoningEffort: model == .k27CodeHighSpeed ? .off : nil, session: stubSession())
    let rows = try TranslationText.segments(in: "\(model.rawValue)\nAnother paragraph.")
    let result = try await provider.translate(rows)
    #expect(result == [0: "一个短句。", 1: "另一段。"])
}

@Test(arguments: [KimiCodingModel.k28Preview, .k3, .k3Context256K, .k31Pro, .k31ProHighSpeed])
func codingPlanDisablesReasoningOnlyWhenTheModelStaysSelected(_ model: KimiCodingModel) async throws {
    let chatModel = ChatModel.kimiCodingPlanChina(model)
    let canDisable = model == .k28Preview
    #expect(chatModel.availableReasoningEfforts.contains(.off) == canDisable)
    let provider = ChatCompletionsProvider(model: chatModel, apiKey: "test-value", reasoningEffort: .off, session: stubSession())
    let expected: ReasoningEffort = canDisable ? .off : .low
    let rows = try TranslationText.segments(in: "\(model.rawValue)\n\(expected.rawValue)")
    #expect(try await provider.translate(rows)[0] == "一个短句。")
}

@Test func kimiOpenPlatformReceivesSelectedEffort() async throws {
    let model = ChatModel.kimiPro(mainland: true)
    #expect(model.availableReasoningEfforts == [.low, .high, .max])
    let provider = ChatCompletionsProvider(model: model, apiKey: "test-value", reasoningEffort: .max, session: stubSession())
    let rows = try TranslationText.segments(in: "A short sentence.\nmax")
    #expect(try await provider.translate(rows)[1] == "另一段。")
}

@Test func codingPlanPermissionErrorIdentifiesSelectedModel() async throws {
    let url = try #require(URL(string: "https://test.example/forbidden"))
    let model = ChatModel(endpoint: url, id: KimiCodingModel.k3.rawValue, options: .kimiCodingPlan(.k3))
    let provider = ChatCompletionsProvider(model: model, apiKey: "test-value", session: stubSession())
    let rows = try TranslationText.segments(in: "Hello")
    await #expect(throws: TranslationError.codingPlanForbidden(model: .k3)) { try await provider.translate(rows) }
}

@Test func screenshotUsesMultimodalInputAndAccountsForTokens() async throws {
    let usage = UsageSamples()
    for model in [ChatModel.deepSeekFlash, .kimiPro(mainland: true), .kimiPro(mainland: false), .kimiCodingPlanChina(.k31Pro)] {
        let provider = ChatCompletionsProvider(model: model, apiKey: "test-value", session: stubSession(), recordUsage: { sample in
            await usage.append(sample)
        })
        let text = try await provider.recognizeScreenshot(sampleScreenshot)
        #expect(text == "First line.\nSecond paragraph.")
        #expect(try TranslationText.segments(in: text).map(\.text) == ["First line.", "Second paragraph."])
    }
    #expect(await usage.samples.map(\.tokens) == [256, 256, 256, 256])
}

@Test func screenshotWithoutEnglishReportsAnEmptySelection() async throws {
    let url = try #require(URL(string: "https://test.example/screenshot-empty"))
    let model = ChatModel(endpoint: url, id: "sample", options: .deepSeek)
    let provider = ChatCompletionsProvider(model: model, apiKey: "test-value", session: stubSession())
    await #expect(throws: TranslationError.noEnglishInScreenshot) { try await provider.recognizeScreenshot(sampleScreenshot) }
}

@Test func rejectsMissingDuplicateAndTruncatedRows() async throws {
    let rows = try TranslationText.segments(in: "One\nTwo")
    for path in ["missing", "duplicate", "truncated"] {
        let model = ChatModel(endpoint: try #require(URL(string: "https://test.example/\(path)")), id: "mock")
        let provider = ChatCompletionsProvider(model: model, apiKey: "test-value", session: stubSession())
        await #expect(throws: TranslationError.incompleteResponse) { try await provider.translate(rows) }
    }
}

@Test func surfacesHTTPFailures() async throws {
    let model = ChatModel(endpoint: try #require(URL(string: "https://test.example/auth")), id: "mock")
    let provider = ChatCompletionsProvider(model: model, apiKey: "test-value", session: stubSession())
    let rows = try TranslationText.segments(in: "Hello")
    await #expect(throws: TranslationError.httpStatus(401)) { try await provider.translate(rows) }
}

@Test func usageReportingPreservesAvailableTokenCountsAcrossOutcomes() async throws {
    let recorder = UsageSamples()
    let rows = try TranslationText.segments(in: "A short sentence.\nAnother paragraph.")
    for path in ["usage-total", "usage-sum", "usage-truncated", "auth", "network-failure"] {
        let endpoint = try #require(URL(string: "https://test.example/\(path)"))
        let provider = ChatCompletionsProvider(model: ChatModel(endpoint: endpoint, id: "sample"),
                                               apiKey: "test-value", session: stubSession(), recordUsage: { sample in
                                                   await recorder.append(sample)
                                               })
        switch path {
        case "usage-truncated":
            await #expect(throws: TranslationError.incompleteResponse) { try await provider.translate(rows) }
        case "auth":
            await #expect(throws: TranslationError.httpStatus(401)) { try await provider.translate(rows) }
        case "network-failure":
            await #expect(throws: URLError.self) { try await provider.translate(rows) }
        default:
            #expect(try await provider.translate(rows)[0] == "一个短句。")
        }
    }
    let samples = await recorder.samples
    #expect(samples.map(\.tokens) == [120, 90, 45, nil, nil])
    #expect(samples.allSatisfy { $0.apiHost == "test.example" && $0.modelID == "sample" })
}

@Test func streamedRowsAreReportedBeforeFinalUsage() async throws {
    let usage = UsageSamples()
    let rows = try TranslationText.segments(in: "One\nTwo\nThree")
    let output = StreamRows()
    let endpoint = try #require(URL(string: "https://test.example/stream-usage"))
    let provider = ChatCompletionsProvider(model: ChatModel(endpoint: endpoint, id: "sample"),
                                           apiKey: "test-value", session: stubSession(), recordUsage: { sample in
                                               await usage.append(sample)
                                           })
    try await provider.translateProgressively(rows) { row in
        #expect(await usage.samples.isEmpty)
        await output.append(row)
    }
    #expect(await output.rows.map(\.text) == ["一。", "二。", "三。"])
    #expect(await usage.samples.map(\.tokens) == [87])
}

@Test func incrementalParserKeepsCompleteRowsAcrossEscapesAndTruncation() throws {
    let segments = try TranslationText.segments(in: "One\nTwo")
    var stream = TranslationOutputStream(segments: segments)
    #expect(try stream.append("```json\n{\"translations\":[{\"id\":0,\"text\":\"完整").isEmpty)
    #expect(try stream.append(#"{\"例\"}。"},{"id":1,"text":"未完"#) == [TranslationSegment(id: 0, text: "完整{\"例\"}。")])
    #expect(throws: TranslationError.invalidResponse) { try stream.finish() }
    #expect(try stream.append("。\"}]}\n```") == [TranslationSegment(id: 1, text: "未完。")])
    #expect(try stream.finish().isEmpty)
}

private actor StreamRows {
    private(set) var rows: [TranslationSegment] = []
    func append(_ row: TranslationSegment) { rows.append(row) }
}

private actor UsageSamples {
    private(set) var samples: [APIUsageSample] = []
    func append(_ sample: APIUsageSample) { samples.append(sample) }
}

private func stubSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [CompletionStub.self]
    return URLSession(configuration: config)
}

private let sampleScreenshot = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l1kAAAAASUVORK5CYII=")!

private final class CompletionStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let url = try #require(request.url)
            if url.path == "/stream-usage" {
                try respondWithStream(url)
                return
            }
            if url.path == "/network-failure" {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            let status: Int
            switch url.path {
            case "/auth": status = 401
            case "/forbidden": status = 403
            default: status = 200
            }
            let isScreenshot = status == 200 ? try validateRequest(url) : false
            var output = [TranslationSegment(id: 1, text: "另一段。"), TranslationSegment(id: 0, text: "一个短句。")]
            if url.path == "/missing" { output.removeLast() }
            if url.path == "/duplicate" { output[1] = output[0] }
            let entries = try JSONSerialization.jsonObject(with: JSONEncoder().encode(output))
            let content = try JSONSerialization.data(withJSONObject: ["translations": entries])
            let json = String(decoding: content, as: UTF8.self)
            let text: String
            if isScreenshot {
                let json = url.path == "/screenshot-empty" ? #"{"text":""}"# : #"{"text":" First line.\nSecond paragraph. "}"#
                text = url.host == "api.kimi.com" ? "```json\n\(json)\n```" : json
            } else if url.path == "/word-entry" {
                text = #"""
                {"britishIPA":"/ˈsʌfɪks/","senses":[
                  {"partOfSpeech":"名词","translations":["后缀","词尾"],"definition":"构词时附加在词干末尾的成分。",
                   "example":"-less is a suffix.","exampleTranslation":"-less 是一个后缀。"},
                  {"partOfSpeech":"动词","translations":["给…加后缀","在…末尾附加"]}
                ]}
                """#
            } else {
                text = url.host == "api.kimi.com" ? "```json\n\(json)\n```" : json
            }
            let truncated = url.path == "/truncated" || url.path == "/usage-truncated"
            var body: [String: Any] = ["choices": [[
                "finish_reason": truncated ? "length" : "stop",
                "message": ["content": text, "reasoning_content": "ignored"]
            ]]]
            if isScreenshot { body["usage"] = ["total_tokens": 256] }
            switch url.path {
            case "/usage-total", "/word-entry": body["usage"] = ["total_tokens": 120, "prompt_tokens": 40, "completion_tokens": 50]
            case "/usage-sum": body["usage"] = ["prompt_tokens": 40, "completion_tokens": 50]
            case "/usage-truncated": body["usage"] = ["total_tokens": 45]
            default: break
            }
            let response = try JSONSerialization.data(withJSONObject: body)
            let http = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil))
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: response)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func respondWithStream(_ url: URL) throws {
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                   headerFields: ["Content-Type": "text/event-stream"]))
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let fragments = [#"{"translations":[{"id":0,"text":"一。"},"#,
                         #"{"id":1,"text":"二。"},"#,
                         #"{"id":2,"text":"三。"}]}"#]
        for fragment in fragments {
            let chunk: [String: Any] = ["choices": [["delta": ["content": fragment]]]]
            let event = try JSONSerialization.data(withJSONObject: chunk)
            let line = "data: \(String(decoding: event, as: UTF8.self))\n\n"
            client?.urlProtocol(self, didLoad: Data(line.utf8))
        }
        let tail = "data: {\"choices\":[{\"finish_reason\":\"stop\"}],\"usage\":{\"total_tokens\":87}}\n\ndata: [DONE]\n\n"
        client?.urlProtocol(self, didLoad: Data(tail.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func validateRequest(_ url: URL) throws -> Bool {
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-value")
        let data: Data
        if let body = request.httpBody {
            data = body
        } else {
            let stream = try #require(request.httpBodyStream)
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4_096)
            var body = Data()
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                body.append(contentsOf: buffer.prefix(count))
            }
            data = body
        }
        let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let messages = try #require(fields["messages"] as? [[String: Any]])
        #expect(messages.compactMap { $0["role"] as? String } == ["system", "user"])
        if let parts = messages.last?["content"] as? [[String: Any]] {
            #expect(parts.compactMap { $0["type"] as? String } == ["text", "image_url"])
            #expect(parts.first?["text"] as? String != nil)
            #expect((parts.last?["image_url"] as? [String: String])?["url"] == "data:image/png;base64,\(sampleScreenshot.base64EncodedString())")
            #expect(fields["stream"] as? Bool == false)
            let format = fields["response_format"] as? [String: Any]
            switch url.host {
            case "api.moonshot.cn", "api.moonshot.ai":
                #expect(fields["model"] as? String == "kimi-k3.1-pro")
                #expect((format?["json_schema"] as? [String: Any])?["name"] as? String == "screenshot_text")
            case "api.kimi.com":
                #expect(fields["model"] as? String == "k3.1-pro")
                #expect(format == nil)
            default:
                #expect(format?["type"] as? String == "json_object")
            }
            return true
        }
        let source = try #require(messages.last?["content"] as? String)
        if url.path == "/word-entry" {
            #expect(try JSONDecoder().decode([String: String].self, from: Data(source.utf8)) == ["word": "Suffix"])
            let format = try #require(fields["response_format"] as? [String: Any])
            let schema = try #require(format["json_schema"] as? [String: Any])
            #expect(schema["name"] as? String == "word_entry")
            let entrySchema = try #require(schema["schema"] as? [String: Any])
            let properties = try #require(entrySchema["properties"] as? [String: Any])
            let senses = try #require(properties["senses"] as? [String: Any])
            let item = try #require(senses["items"] as? [String: Any])
            #expect((item["required"] as? [String])?.contains("translations") == true)
            #expect(fields["stream"] as? Bool == false)
            return false
        }
        let rows = try JSONDecoder().decode([TranslationSegment].self, from: Data(source.utf8))
        #expect(rows.map(\.id) == [0, 1])
        let expectedEffort = rows.last.flatMap { ReasoningEffort(rawValue: $0.text) }
        switch url.host {
        case "api.deepseek.com":
            #expect(url.path == "/chat/completions")
            #expect(fields["model"] as? String == "deepseek-flash")
            let enabled = expectedEffort != nil && expectedEffort != .off
            #expect((fields["thinking"] as? [String: String])?["type"] == (enabled ? "enabled" : "disabled"))
            #expect((fields["reasoning_effort"] as? String) == (enabled ? expectedEffort?.rawValue : nil))
        case "api.moonshot.cn":
            #expect(url.path == "/v1/chat/completions")
            #expect(fields["model"] as? String == "kimi-k3.1-pro")
            #expect(fields["reasoning_effort"] as? String == (expectedEffort ?? .low).rawValue)
            #expect((fields["response_format"] as? [String: Any])?["type"] as? String == "json_schema")
            #expect(fields["thinking"] == nil)
        case "api.kimi.com":
            let expected = try #require(rows.first.flatMap { KimiCodingModel(rawValue: $0.text) })
            #expect(url.path == "/coding/v1/chat/completions")
            #expect(fields["model"] as? String == expected.rawValue)
            if expected == .k27CodeHighSpeed {
                #expect(fields["reasoning_effort"] == nil)
            } else {
                #expect(fields["reasoning_effort"] as? String == (expectedEffort ?? .low).rawValue)
            }
            #expect(fields["max_completion_tokens"] as? Int == 10_240)
            #expect(fields["response_format"] == nil)
            #expect(fields["thinking"] == nil)
            #expect(request.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("SelectionTranslate/") == true)
        default:
            break
        }
        return false
    }
}
