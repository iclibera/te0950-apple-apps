import Foundation
import Network
import CryptoKit
import Darwin

/// An in-memory identity for the effective route, never a log or persisted address list.
/// NWPath may send repeated notifications without changing the uplink. Those must
/// not continually cancel a healthy peer or restart its bounded discovery window.
enum RouteIdentity {
    nonisolated static func fingerprint(_ path: NWPath) -> String {
        let interfaces = Set(path.availableInterfaces.filter { path.usesInterfaceType($0.type) }.map(\.name))
        var entries = [String(describing: path.status), String(path.supportsIPv4), String(path.supportsIPv6),
                       String(path.supportsDNS), String(path.isExpensive), String(path.isConstrained)]
        entries += interfaces.sorted()
        entries += path.gateways.prefix(8).map { String(describing:$0) }
        var first: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&first) == 0 {
            defer { freeifaddrs(first) }
            var cursor=first
            while let current=cursor, entries.count < 64 {
                defer { cursor=current.pointee.ifa_next }
                let item=current.pointee
                let name=String(cString:item.ifa_name)
                guard interfaces.contains(name) || interfaces.contains(where: { name == "v4-" + $0 }),
                      item.ifa_flags & UInt32(IFF_UP) != 0, let address=item.ifa_addr,
                      address.pointee.sa_family == UInt8(AF_INET) || address.pointee.sa_family == UInt8(AF_INET6) else { continue }
                var numeric=[CChar](repeating:0,count:Int(NI_MAXHOST))
                if getnameinfo(address,socklen_t(address.pointee.sa_len),&numeric,socklen_t(numeric.count),nil,0,NI_NUMERICHOST) == 0 {
                    entries.append(name + ":" + String(decoding:numeric.prefix(while: { $0 != 0 }).map { UInt8(bitPattern:$0) },as:UTF8.self))
                }
            }
        }
        // Raw route addresses exist only during this function. Retain only the digest
        // for equality, and never include that digest in diagnostics or telemetry.
        return SHA256.hash(data:Data(entries.sorted().joined(separator:"\n").utf8)).map { String(format:"%02x",$0) }.joined()
    }
}
