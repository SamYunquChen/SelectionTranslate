public enum ReasoningEffort: String, CaseIterable, Sendable {
    case off = "none"
    case low
    case medium
    case high
    case xhigh
    case max
}

public extension ChatModel {
    var availableReasoningEfforts: [ReasoningEffort] {
        switch options {
        case .jsonObject, .kimiCodingPlan(.k27CodeHighSpeed): []
        case .deepSeek, .kimiCodingPlan(.k28Preview): [.off, .low, .high, .max]
        case .kimi, .kimiCodingPlan: [.low, .high, .max]
        }
    }

    func resolveReasoningEffort(_ preferred: ReasoningEffort?) -> ReasoningEffort? {
        let available = availableReasoningEfforts
        if let preferred, available.contains(preferred) { return preferred }
        if case .deepSeek = options { return .off }
        return available.isEmpty ? nil : .low
    }
}
