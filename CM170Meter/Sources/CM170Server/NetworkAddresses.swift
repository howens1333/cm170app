import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum NetworkAddresses {
    /// This Mac's private IPv4 addresses (for reaching the server from other devices when that is enabled).
    public static func lanIPv4() -> [String] {
        var result: [String] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let flags = Int32(cur.pointee.ifa_flags)
            if let sa = cur.pointee.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET),
               flags & Int32(IFF_UP) != 0, flags & Int32(IFF_LOOPBACK) == 0 {
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                var addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                if inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                    let ip = String(cString: buf)
                    if !ip.hasPrefix("169.254.") { result.append(ip) }
                }
            }
            p = cur.pointee.ifa_next
        }
        return result
    }
}
