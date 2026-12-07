import Foundation
import Security

enum Keychain {
    static let service = "uk.iclibera.VersalChat.client"
    static func readAsync(_ account: String) async throws -> String? {
        try await Task.detached { try read(account) }.value
    }
    static func saveAsync(_ key: String, account: String) async throws {
        try await Task.detached { try save(key,account:account) }.value
    }
    static func read(_ account: String) throws -> String? {
        let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:service, kSecAttrAccount as String:account, kSecReturnData as String:true]
        var result: CFTypeRef?; let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }; guard status == errSecSuccess, let data = result as? Data, let key = String(data:data,encoding:.utf8) else { throw Failure.unavailable }; return key
    }
    static func save(_ key: String, account: String) throws {
        let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:service, kSecAttrAccount as String:account]
        let update: [String:Any] = [kSecValueData as String:Data(key.utf8)]
        var status = SecItemUpdate(query as CFDictionary,update as CFDictionary)
        if status == errSecItemNotFound { var insert = query; insert.merge(update) { _,v in v }; insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly; status = SecItemAdd(insert as CFDictionary,nil) }
        guard status == errSecSuccess else { throw Failure.unavailable }
    }
    enum Failure: Error { case unavailable }
}
