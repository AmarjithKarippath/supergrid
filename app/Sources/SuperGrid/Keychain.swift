import Foundation
import Security

/// Stores the account token.
///
/// Release builds use the login keychain. Debug builds use UserDefaults instead: each rebuild
/// is ad-hoc signed with a new code signature, so macOS no longer recognizes the app as the
/// keychain item's owner and asks for the login password on every launch.
nonisolated enum Keychain {
    private static let service = "app.supergrid"

    static func get(_ key: String) -> String? {
        #if DEBUG
            return UserDefaults.standard.string(forKey: "dev-token:\(key)")
        #else
            return keychainGet(key)
        #endif
    }

    static func set(_ key: String, _ value: String?) {
        #if DEBUG
            UserDefaults.standard.set(value, forKey: "dev-token:\(key)")
        #else
            keychainSet(key, value)
        #endif
    }

    private static func keychainGet(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
            let data = item as? Data
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func keychainSet(_ key: String, _ value: String?) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(base as CFDictionary)
        guard let value else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}
