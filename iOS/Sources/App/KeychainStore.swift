import Foundation
import Security

struct KeychainStore {
    private let service = "uk.private.TE0950Vision.client"
    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    func read(for account: String) throws -> String? {
        var item = query(account)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else { throw KeychainFailure() }
        return value
    }
    func save(_ key: String, for account: String) throws {
        let attributes: [String: Any] = [kSecValueData as String: Data(key.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(account)
            attributes.forEach { item[$0.key] = $0.value }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw KeychainFailure() }
        } else if status != errSecSuccess { throw KeychainFailure() }
    }
    func remove(for account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainFailure() }
    }
    func clientInstanceID(for origin: String) throws -> UUID {
        let account = "vision-client-instance.v1|" + origin
        if let stored = try read(for:account), let identifier = UUID(uuidString:stored) { return identifier }
        let identifier = UUID()
        try save(identifier.uuidString.lowercased(),for:account)
        return identifier
    }
    func removeClientInstance(for origin: String) throws {
        try remove(for:"vision-client-instance.v1|" + origin)
    }
}

struct KeychainFailure: LocalizedError {
    var errorDescription: String? { "Keychain is unavailable. Unlock your iPhone and try again." }
}
