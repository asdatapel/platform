import Foundation
import Security

/// Secure iOS/macOS Keychain wrapper for storing session and API tokens.
/// Uses `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` and supports silent one-time
/// migration from legacy plaintext `UserDefaults` keys.
public struct KeychainStore: Sendable {
    public let service: String

    public init(service: String) {
        self.service = service
    }

    public func read(account: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    public func save(_ value: String, account: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8) else { return false }

        let baseQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        SecItemDelete(baseQuery as CFDictionary)

        guard !trimmed.isEmpty else { return true }

        var addQuery = baseQuery
        addQuery[kSecValueData] = data
        addQuery[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    public func delete(account: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// Reads `account` from the Keychain. If absent and a non-empty plaintext value exists
    /// under `legacyDefaultsKey` in `defaults`, migrates it into the Keychain and removes
    /// the legacy `UserDefaults` key immediately.
    public func readOrMigrate(
        account: String,
        legacyDefaultsKey: String,
        defaults: UserDefaults = .standard
    ) -> String? {
        if let existing = read(account: account), !existing.isEmpty {
            if defaults.object(forKey: legacyDefaultsKey) != nil {
                defaults.removeObject(forKey: legacyDefaultsKey)
            }
            return existing
        }
        if let legacy = defaults.string(forKey: legacyDefaultsKey) {
            let trimmed = legacy.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if save(trimmed, account: account) {
                    defaults.removeObject(forKey: legacyDefaultsKey)
                }
                return trimmed
            }
            defaults.removeObject(forKey: legacyDefaultsKey)
        }
        return nil
    }
}
