import Foundation
import Security

enum RepeaterBookCredential {
    private static let legacyTokenKey = "com.fieldHT.repeaterBookAPIToken"
    private static let item: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.fieldHT.repeaterBook",
        kSecAttrAccount as String: "app-bound-user-token"
    ]

    static func normalized(_ value: String?) -> String? {
        guard let token = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              token.hasPrefix("rbuapp_"), token.count > "rbuapp_".count,
              token.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return token
    }

    static func load() -> String? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data {
            UserDefaults.standard.removeObject(forKey: legacyTokenKey)
            return normalized(String(data: data, encoding: .utf8))
        }

        // Migrate older installs through Keychain before using the legacy value.
        guard status == errSecItemNotFound,
              let savedValue = UserDefaults.standard.string(forKey: legacyTokenKey) else { return nil }
        guard let legacy = normalized(savedValue) else {
            UserDefaults.standard.removeObject(forKey: legacyTokenKey)
            return nil
        }
        return save(legacy) ? legacy : nil
    }

    static func save(_ value: String) -> Bool {
        guard let token = normalized(value) else { return false }
        let data = Data(token.utf8)
        let status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var newItem = item
            newItem[kSecValueData as String] = data
            newItem[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(newItem as CFDictionary, nil) == errSecSuccess else { return false }
        } else if status != errSecSuccess {
            return false
        }
        UserDefaults.standard.removeObject(forKey: legacyTokenKey)
        return true
    }

    static func clear() -> Bool {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { return false }
        UserDefaults.standard.removeObject(forKey: legacyTokenKey)
        return true
    }
}
