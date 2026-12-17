import Foundation
import Security

/// API keys live in the macOS Keychain, never in settings files or the database.
public enum Keychain {
    public static let service = "app.universal-assistant.api-keys"
    /// Demo mode reads and writes no Keychain at all.
    nonisolated(unsafe) public static var disabled = false

    /// Updates in place first so a failed write never loses the existing key.
    public static func save(_ value: String, account: String) -> Bool {
        guard !disabled else { return false }
        let match: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        let status = SecItemUpdate(match as CFDictionary, [kSecValueData as String: Data(value.utf8)] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    public static func load(account: String) -> String? {
        guard !disabled else { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    public static func delete(account: String) -> Bool {
        guard !disabled else { return false }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        return SecItemDelete(query as CFDictionary) == errSecSuccess
    }
}
