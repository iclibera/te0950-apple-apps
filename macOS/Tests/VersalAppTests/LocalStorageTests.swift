import XCTest
import Security
@testable import VersalChat

final class LocalStorageTests: XCTestCase {
    func testLocalIdentityDraftAndPermissionsAcrossRelaunch() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let url = folder.appendingPathComponent("local.json")
        var original = LocalState(); original.drafts["new"] = "Inert <script>synthetic draft</script>"
        try original.save(at:url)
        let recovered = try LocalState.load(at:url)
        XCTAssertEqual(recovered.clientID,original.clientID); XCTAssertEqual(recovered.drafts,original.drafts)
        let attrs = try FileManager.default.attributesOfItem(atPath:url.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue,0o600)
    }
    func testActualKeychainSyntheticCredentialRoundTrip() async throws {
        let account = "synthetic-test-" + UUID().uuidString
        defer { SecItemDelete([kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:Keychain.service,kSecAttrAccount as String:account] as CFDictionary) }
        try await Keychain.saveAsync("synthetic-value-no-real-secret",account:account)
        let first = try await Keychain.readAsync(account)
        XCTAssertEqual(first,"synthetic-value-no-real-secret")
        try await Keychain.saveAsync("synthetic-replacement",account:account)
        let replacement = try await Keychain.readAsync(account)
        XCTAssertEqual(replacement,"synthetic-replacement")
    }
}
