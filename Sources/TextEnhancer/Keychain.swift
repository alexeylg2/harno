import Foundation
import Security

/// API-ключи облачных провайдеров — в Связке ключей macOS, а не в UserDefaults.
enum Keychain {
    /// Сервис — идентификатор приложения. У Harno он прежний, com.alexeylg.TextEnhancer, поэтому сохранённые ключи
    /// на месте; у тестовой копии (com.alexeylg.TextEnhancer.test) свой пустой набор: она не трогает рабочие ключи
    /// и не вызывает запросов пароля Связки ключей после каждой пересборки.
    private static let service = Bundle.main.bundleIdentifier ?? "com.alexeylg.TextEnhancer"

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Пустая строка удаляет ключ.
    static func set(_ value: String, for account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var attributes = query
        attributes[kSecValueData as String] = Data(value.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status != errSecSuccess { NSLog("Harno: не удалось сохранить ключ %@ (%d)", account, status) }
    }
}
