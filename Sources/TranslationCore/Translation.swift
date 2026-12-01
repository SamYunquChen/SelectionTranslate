import Foundation

public struct TranslationSegment: Codable, Equatable, Sendable, Identifiable {
    public let id: Int
    public let text: String
}

public protocol TranslationProvider: Sendable {
    func translate(_ segments: [TranslationSegment]) async throws -> [Int: String]
    func translateProgressively(_ segments: [TranslationSegment],
                                onSegment: @Sendable (TranslationSegment) async -> Void) async throws
    func lookupWord(_ word: String) async throws -> WordEntry
}

public extension TranslationProvider {
    func lookupWord(_ word: String) async throws -> WordEntry {
        throw TranslationError.wordLookupUnavailable
    }

    func translateProgressively(_ segments: [TranslationSegment],
                                onSegment: @Sendable (TranslationSegment) async -> Void) async throws {
        for segment in segments {
            try Task.checkCancellation()
            let result = try await translate([segment])
            guard let text = result[segment.id], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw TranslationError.incompleteResponse
            }
            try Task.checkCancellation()
            await onSegment(TranslationSegment(id: segment.id, text: text))
        }
    }

    /// Exercises the same endpoint and response parsing as a translation.
    func testConnection() async throws -> String {
        let sample = try TranslationText.segments(in: "The API connection is working.")
        let result = try await translate(sample)
        guard let response = result[0], !response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TranslationError.incompleteResponse
        }
        return response
    }
}

public enum TranslationError: LocalizedError, Equatable {
    case selectionTooLong
    case invalidResponse
    case incompleteResponse
    case wordLookupUnavailable
    case noEnglishInScreenshot
    case screenshotTooLarge
    case codingPlanForbidden(model: KimiCodingModel)
    case httpStatus(Int)

    public var errorDescription: String? {
        switch self {
        case .selectionTooLong: return "选中的文字太长。请分次翻译（每次最多 160 KB 文本）。"
        case .invalidResponse: return "模型返回了无法解析的结果。"
        case .incompleteResponse: return "模型返回的译文不完整，可以重试。"
        case .wordLookupUnavailable: return "当前服务不支持查词。"
        case .noEnglishInScreenshot: return "截图中没有找到可翻译的英文。"
        case .screenshotTooLarge: return "截图过大，请缩小框选范围后重试。"
        case .codingPlanForbidden(let model):
            return "Kimi Coding Plan 拒绝访问（403）。请检查订阅是否有效并包含 \(model.title)。"
        case .httpStatus(401), .httpStatus(403): return "API 授权失败，请检查密钥来源和所选 API。"
        case .httpStatus(402): return "API 账户余额不足。"
        case .httpStatus(429): return "请求过多或超出 API 配额，请稍后重试。"
        case .httpStatus(let status): return "模型请求失败（HTTP \(status)）。"
        }
    }
}

public enum TranslationText {
    public static let maximumBytes = 160_000
    private static let segmentBytes = 1_500
    private static let batchBytes = 4_800
    private static let wordEdges = CharacterSet.whitespacesAndNewlines.union(
        CharacterSet(charactersIn: "\"'“”‘’«»()[]{}.,!?;:…。，！？；：、（）【】")
    )

    public static func hasEnglishLetters(_ text: String) -> Bool {
        text.utf8.contains { (65...90).contains($0) || (97...122).contains($0) }
    }

    public static func singleEnglishWord(in text: String) -> String? {
        let word = text.trimmingCharacters(in: wordEdges).precomposedStringWithCanonicalMapping
        guard word.utf8.count <= 192,
              word.range(of: #"\A\p{Latin}+(?:['’\-‐‑]\p{Latin}+)*\z"#, options: .regularExpression) != nil else { return nil }
        return word
    }

    public static func segments(in text: String) throws -> [TranslationSegment] {
        guard text.utf8.count <= maximumBytes else { throw TranslationError.selectionTooLong }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let parts = normalized.split(whereSeparator: \Character.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .flatMap(splitLongLine)
        return parts.enumerated().map { TranslationSegment(id: $0.offset, text: $0.element) }
    }

    public static func batches(_ segments: [TranslationSegment]) -> [[TranslationSegment]] {
        var result: [[TranslationSegment]] = []
        var batch: [TranslationSegment] = []
        var bytes = 0
        for segment in segments {
            let size = segment.text.utf8.count
            if !batch.isEmpty && (bytes + size > batchBytes || batch.count == 16) {
                result.append(batch)
                batch.removeAll(keepingCapacity: true)
                bytes = 0
            }
            batch.append(segment)
            bytes += size
        }
        if !batch.isEmpty { result.append(batch) }
        return result
    }

    // Prefer a sentence break near the limit, then a word break. Split only between graphemes.
    private static func splitLongLine(_ line: String) -> [String] {
        guard line.utf8.count > segmentBytes else { return [line] }
        var result: [String] = []
        var remaining = line[...]
        while !remaining.isEmpty {
            var end = remaining.startIndex
            var sentenceBreak: String.Index?
            var wordBreak: String.Index?
            var bytes = 0
            var previous: Character?
            while end < remaining.endIndex {
                let character = remaining[end]
                let size = character.utf8.count
                if bytes + size > segmentBytes && bytes > 0 { break }
                if character.isWhitespace && bytes >= segmentBytes / 2 {
                    wordBreak = end
                    if let previous, ".!?。！？".contains(previous) { sentenceBreak = end }
                }
                bytes += size
                previous = character
                remaining.formIndex(after: &end)
            }
            let split = end == remaining.endIndex ? end : (sentenceBreak ?? wordBreak ?? end)
            let part = remaining[..<split].trimmingCharacters(in: .whitespacesAndNewlines)
            if !part.isEmpty { result.append(part) }
            remaining = remaining[split...]
        }
        return result
    }
}
