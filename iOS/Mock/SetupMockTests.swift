import XCTest
import Foundation
@testable import TE0950Vision

/// Opt-in harness target, excluded from the normal test scheme. No real CLIENT value.
@MainActor final class SetupMockTests: XCTestCase {
    func testSeedSimulatorKeychainAndLoopbackProfile() async throws {
        #if targetEnvironment(simulator)
        let base = "http://localhost:18767"
        let environment = ProcessInfo.processInfo.environment
        if environment["TE0950_MOCK_CLEANUP"] == "1" || environment["TEST_RUNNER_TE0950_MOCK_CLEANUP"] == "1" {
            try KeychainStore().remove(for: base)
            try KeychainStore().removeClientInstance(for:base)
            UserDefaults.standard.set(ViewerModel.publicOrigin,forKey:"vision.serverURL")
            UserDefaults.standard.set(false,forKey:"vision.reconnectOnLaunch.v1")
            XCTAssertFalse(ViewerModel().hasStoredKey(for:base))
            return
        }
        let ephemeral = UUID().uuidString
        var request = URLRequest(url: URL(string: base + "/__mock/bootstrap")!)
        request.httpMethod = "POST"
        request.setValue("TE0950-Vision/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("Bearer " + ephemeral, forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let model = ViewerModel()
        try model.saveSettings(url: base, replacementKey: ephemeral)
        XCTAssertTrue(model.hasStoredKey(for: base))
        XCTAssertTrue(model.isMock)
        #else
        throw XCTSkip("Loopback fixture setup is Simulator-only")
        #endif
    }
}
