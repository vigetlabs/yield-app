import Foundation
import Security

enum KeychainHelper {
    private static let service = "com.yield.auth"
    private static let lock = NSLock()
    private static var cache: [String: String] = [:]

    static func save(key: String, value: String) throws {
        guard let data = value.data(using: .utf8) else { return }

        // The item is updated where it is, and only added when there is
        // none. This used to delete the old item and then add the new
        // one: when the add failed (the keychain locked as the Mac went
        // to sleep), the old token was already gone, and a failed token
        // refresh became a sign-out.
        //
        // Data Protection Keychain first (no per-app ACLs, uses team
        // ID), then the legacy keychain.
        var status = upsert(key: key, data: data, dataProtection: true)
        if status == errSecSuccess {
            // An older copy in the legacy keychain would be found again
            // if this one were ever lost.
            deleteFromKeychain(key: key, dataProtection: false)
        } else {
            status = upsert(key: key, data: data, dataProtection: false)
        }

        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }

        lock.lock()
        cache[key] = value
        lock.unlock()
    }

    static func load(key: String) -> String? {
        lock.lock()
        let cached = cache[key]
        lock.unlock()
        if let cached {
            return cached
        }

        // Try Data Protection Keychain first
        if let value = loadFromKeychain(key: key, dataProtection: true) {
            lock.lock()
            cache[key] = value
            lock.unlock()
            return value
        }

        // Fall back to legacy keychain
        if let value = loadFromKeychain(key: key, dataProtection: false) {
            lock.lock()
            cache[key] = value
            lock.unlock()
            return value
        }

        return nil
    }

    static func delete(key: String) {
        lock.lock()
        cache.removeValue(forKey: key)
        lock.unlock()
        deleteFromKeychain(key: key, dataProtection: true)
        deleteFromKeychain(key: key, dataProtection: false)
    }

    // MARK: - Private

    /// Set the item's value, adding the item if it isn't there yet.
    private static func upsert(key: String, data: Data, dataProtection: Bool) -> OSStatus {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        if dataProtection {
            query[kSecUseDataProtectionKeychain as String] = true
        }

        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status }

        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        return SecItemAdd(query as CFDictionary, nil)
    }

    private static func loadFromKeychain(key: String, dataProtection: Bool) -> String? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if dataProtection {
            query[kSecUseDataProtectionKeychain as String] = true
        }

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess,
              let data = result as? Data,
              let string = String(data: data, encoding: .utf8) else {
            return nil
        }
        return string
    }

    private static func deleteFromKeychain(key: String, dataProtection: Bool) {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        if dataProtection {
            query[kSecUseDataProtectionKeychain as String] = true
        }
        SecItemDelete(query as CFDictionary)
    }
}
