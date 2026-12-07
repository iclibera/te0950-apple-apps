import Foundation
import VersalCore

enum ConnectionDiagnostics {
    static func record(_ error: Error) {
        let location = LocalState.location.deletingLastPathComponent().appendingPathComponent("connection-diagnostics.json")
        if let data = try? JSONEncoder().encode(ConnectionFailure(error)) {
            try? data.write(to:location,options:.atomic)
            try? FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:location.path)
        }
    }
}
