import Foundation
import Security
import TranslationCore

enum ModelChoice: String, CaseIterable {
    case deepSeek, kimi

    var title: String {
        switch self {
        case .deepSeek: "DeepSeek V4.1 Flash"
        case .kimi: "Kimi K3.1 Pro"
        }
    }

    var letter: String {
        switch self {
        case .deepSeek: "D"
        case .kimi: "K"
        }
    }

    func provider(apiKey: String, kimiMainland: Bool) -> any TranslationProvider {
        let model: ChatModel = self == .deepSeek ? .deepSeekFlash : .kimiPro(mainland: kimiMainland)
        return ChatCompletionsProvider(model: model, apiKey: apiKey)
    }
}

struct ModelSettings {
    let defaults = UserDefaults.standard

    var model: ModelChoice {
        get { defaults.string(forKey: "model").flatMap(ModelChoice.init(rawValue:)) ?? .deepSeek }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "model") }
    }

    var kimiMainland: Bool {
        get { defaults.object(forKey: "kimiMainland") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "kimiMainland") }
    }

    private func keyQuery(_ model: ModelChoice) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "io.github.samyunquchen.selectiontranslate",
         kSecAttrAccount as String: model.rawValue]
    }

    func key(for model: ModelChoice) throws -> String? {
        var query = keyQuery(model)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status) }
        guard let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    func setKey(_ key: String, for model: ModelChoice) throws {
        let query = keyQuery(model)
        let data = Data(key.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status) }
    }

    func removeKey(for model: ModelChoice) throws {
        let status = SecItemDelete(keyQuery(model) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status) }
    }

    private struct KeychainError: LocalizedError {
        let status: OSStatus
        init(_ status: OSStatus) { self.status = status }

        var errorDescription: String? { "无法访问 macOS 钥匙串（\(status)）。" }
    }
}
