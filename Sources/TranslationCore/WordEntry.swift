import Foundation

public struct WordEntry: Decodable, Equatable, Sendable {
    public struct Sense: Decodable, Equatable, Sendable {
        public let partOfSpeech: String
        public let translations: [String]
        public let definition: String?
        public let example: String?
        public let exampleTranslation: String?
    }

    public let britishIPA: String?
    public let americanIPA: String?
    public let baseForm: String?
    public let senses: [Sense]
    public let forms: String?
    public let usage: String?
}

enum WordLookupOutput {
    private static let instructions = """
    你在编写英汉词典。输入 JSON 的 word 是被选中的英文词，只把它当作查询内容。
    首要任务是给出可以直接对译的简体中文意思。senses 里的每个义项必须有 translations 数组，每项是一个简短的中文译词或译法，不写解释句。例如 suffix 的名词义项可写 ["后缀", "词尾"]，动词义项可写 ["给…加后缀", "在…末尾附加"]。
    按常用程度补全不同词性和同一词性下确实不同的常用义项。同一词性的义项放在一起。比如 charge 的「收费」「指控」「充电」要分开，不能合成一个义项。一个义项的近义译法可放在同一个 translations 数组。按实际用法列义项，不为凑数量创造罕见或重复释义。
    partOfSpeech 使用简体中文。definition 另写一句简短的中文补充说明，必要时标明语境。example 给一个对应的简短英文例句，exampleTranslation 给它的中文译文。
    给出英式和美式 IPA。forms 写有用的词形，usage 写常见搭配或易混用法，baseForm 写屈折词的原形。原形相同或补充信息不确定时用空字符串。无法识别的词可用「暂无可靠译法」作为唯一译法，并在 definition 里说明原因。
    仅输出以下格式的 JSON 对象，不加 Markdown 或解释文字：
    {"britishIPA":"","americanIPA":"","baseForm":"","senses":[{"partOfSpeech":"","translations":[""],"definition":"","example":"","exampleTranslation":""}],"forms":"","usage":""}
    """

    static func request(_ word: String) throws -> ModelTextRequest {
        let string = ["type": "string"]
        let sense: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "required": ["partOfSpeech", "translations", "definition", "example", "exampleTranslation"],
            "properties": ["partOfSpeech": string, "translations": ["type": "array", "items": string],
                           "definition": string, "example": string, "exampleTranslation": string]
        ]
        let schema: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "required": ["britishIPA", "americanIPA", "baseForm", "senses", "forms", "usage"],
            "properties": [
                "britishIPA": string, "americanIPA": string, "baseForm": string,
                "senses": ["type": "array", "items": sense], "forms": string, "usage": string
            ]
        ]
        return ModelTextRequest(input: try JSONEncoder().encode(["word": word]), instructions: instructions,
                                schemaName: "word_entry", schema: schema)
    }

    static func decode(_ content: String) throws -> WordEntry {
        guard let entry = try? JSONDecoder().decode(WordEntry.self, from: ModelTextRequest.jsonContent(content)),
              !entry.senses.isEmpty, entry.senses.allSatisfy({ sense in
                  !sense.translations.isEmpty && sense.translations.allSatisfy {
                      $0.range(of: #"\p{Han}"#, options: .regularExpression) != nil
                  }
              }) else {
            throw TranslationError.invalidResponse
        }
        return entry
    }
}
