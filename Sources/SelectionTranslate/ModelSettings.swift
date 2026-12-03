import Foundation
import Security
import TranslationCore

enum ModelChoice: String {
    case deepSeek, kimi, codex, claude

    var title: String {
        switch self {
        case .deepSeek: "DeepSeek V4.1 Flash"
        case .kimi: "Kimi"
        case .codex: "GPT"
        case .claude: "Claude"
        }
    }

    var letter: String {
        switch self {
        case .deepSeek: "D"
        case .kimi: "K"
        case .codex: "G"
        case .claude: "C"
        }
    }
}

enum KimiAPIEndpoint: String {
    case openPlatformChina, openPlatformInternational, codingPlanChina

    var title: String {
        switch self {
        case .openPlatformChina: "中国大陆 · 开放平台"
        case .openPlatformInternational: "国际 · 开放平台"
        case .codingPlanChina: "中国大陆 · Coding Plan"
        }
    }

}

struct ModelSettings {
    let defaults = UserDefaults.standard

    var model: ModelChoice {
        get { defaults.string(forKey: "model").flatMap(ModelChoice.init(rawValue:)) ?? .deepSeek }
        nonmutating set {
            let api = newValue == .deepSeek || newValue == .kimi ? newValue : model
            if api == .deepSeek || api == .kimi { defaults.set(api.rawValue, forKey: "lastAPIModel") }
            defaults.set(newValue.rawValue, forKey: "model")
        }
    }

    var screenshotModel: ModelChoice {
        if model == .deepSeek || model == .kimi { return model }
        return defaults.string(forKey: "lastAPIModel") == ModelChoice.kimi.rawValue ? .kimi : .deepSeek
    }

    subscript(shortcut kind: ConfigurableShortcut) -> Shortcut? {
        get {
            guard let data = defaults.data(forKey: kind.rawValue) else {
                return kind == .selection ? .translateSelection : nil
            }
            return try? JSONDecoder().decode(Shortcut?.self, from: data)
        }
        nonmutating set {
            // A saved null disables the shortcut, including the built-in selection default.
            if let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: kind.rawValue) }
        }
    }

    var kimiEndpoint: KimiAPIEndpoint {
        get {
            if let saved = defaults.string(forKey: "kimiEndpoint"), let endpoint = KimiAPIEndpoint(rawValue: saved) {
                return endpoint
            }
            return defaults.object(forKey: "kimiMainland") as? Bool == false ? .openPlatformInternational : .openPlatformChina
        }
        nonmutating set {
            // The previous version used one keychain account for the selected Kimi endpoint.
            if defaults.string(forKey: "legacyKimiKeyEndpoint") == nil {
                defaults.set(kimiEndpoint.rawValue, forKey: "legacyKimiKeyEndpoint")
            }
            defaults.set(newValue.rawValue, forKey: "kimiEndpoint")
        }
    }

    var kimiCodingModel: KimiCodingModel {
        get { defaults.string(forKey: "kimiCodingModel").flatMap(KimiCodingModel.init(rawValue:)) ?? .k31Pro }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "kimiCodingModel") }
    }

    func subscriptionModel(for service: SubscriptionService) -> SubscriptionModel {
        if let saved = defaults.string(forKey: "subscriptionModel.\(service.rawValue)"),
           let selected = SubscriptionModel(rawValue: saved), selected.service == service { return selected }
        return service == .codex ? .gptSol : .claudeSonnet
    }

    func setSubscriptionModel(_ model: SubscriptionModel) {
        defaults.set(model.rawValue, forKey: "subscriptionModel.\(model.service.rawValue)")
    }

    func reasoningEffort(for model: ChatModel) -> ReasoningEffort? {
        let preferred = defaults.string(forKey: reasoningKey(for: model)).flatMap(ReasoningEffort.init(rawValue:))
        return model.resolveReasoningEffort(preferred)
    }

    func setReasoningEffort(_ effort: ReasoningEffort, for model: ChatModel) {
        guard model.availableReasoningEfforts.contains(effort) else { return }
        defaults.set(effort.rawValue, forKey: reasoningKey(for: model))
    }

    func reasoningEffort(for model: SubscriptionModel) -> ReasoningEffort {
        let preferred = defaults.string(forKey: "reasoningEffort.\(model.service.usageID).\(model.rawValue)")
            .flatMap(ReasoningEffort.init(rawValue:))
        return model.resolveReasoningEffort(preferred)
    }

    func setReasoningEffort(_ effort: ReasoningEffort, for model: SubscriptionModel) {
        guard model.availableReasoningEfforts.contains(effort) else { return }
        defaults.set(effort.rawValue, forKey: "reasoningEffort.\(model.service.usageID).\(model.rawValue)")
    }

    private func reasoningKey(for model: ChatModel) -> String {
        "reasoningEffort.\(model.endpoint.absoluteString).\(model.id)"
    }

    private func keyQuery(_ model: ModelChoice, kimiEndpoint: KimiAPIEndpoint) -> [String: Any] {
        let legacyEndpoint = defaults.string(forKey: "legacyKimiKeyEndpoint").flatMap(KimiAPIEndpoint.init(rawValue:))
            ?? self.kimiEndpoint
        let account = model == .kimi && kimiEndpoint != legacyEndpoint ? "kimi.\(kimiEndpoint.rawValue)" : model.rawValue
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: Bundle.main.bundleIdentifier ?? "io.github.samyunquchen.selectiontranslate",
                kSecAttrAccount as String: account]
    }

    func key(for model: ModelChoice, kimiEndpoint: KimiAPIEndpoint) throws -> String? {
        var query = keyQuery(model, kimiEndpoint: kimiEndpoint)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status) }
        guard let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    func setKey(_ key: String, for model: ModelChoice, kimiEndpoint: KimiAPIEndpoint) throws {
        let query = keyQuery(model, kimiEndpoint: kimiEndpoint)
        let data = Data(key.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status) }
    }

    func removeKey(for model: ModelChoice, kimiEndpoint: KimiAPIEndpoint) throws {
        let status = SecItemDelete(keyQuery(model, kimiEndpoint: kimiEndpoint) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status) }
    }

    private struct KeychainError: LocalizedError {
        let status: OSStatus
        init(_ status: OSStatus) { self.status = status }

        var errorDescription: String? { "无法访问 macOS 钥匙串（\(status)）。" }
    }
}
