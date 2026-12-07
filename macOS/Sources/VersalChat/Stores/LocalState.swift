import Foundation
import VersalCore

struct LocalState: Codable {
    var clientID = UUID().uuidString
    var drafts: [String:String] = [:]
    var pending: [PendingOperation] = []
    static var location: URL { FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("VersalChat/local.json") }
    static func load(at location: URL = location) throws -> LocalState {
        guard FileManager.default.fileExists(atPath:location.path) else { return LocalState() }
        return try JSONDecoder().decode(LocalState.self,from:Data(contentsOf:location))
    }
    func save(at location: URL = location) throws {
        let folder = location.deletingLastPathComponent()
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try JSONEncoder().encode(self).write(to:location,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:location.path)
    }
}
