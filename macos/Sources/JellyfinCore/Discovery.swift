#if canImport(Darwin)
import Darwin
import Foundation

/// Najde servery v domácí síti: Jellyfin odpovídá na UDP broadcast na portu 7359.
public enum Discovery {
    public struct Found: Decodable, Sendable, Hashable { public var address: String; public var id: String; public var name: String }

    public static func search(seconds: Double = 2) async -> [Found] {
        await withCheckedContinuation { c in
            DispatchQueue.global().async { c.resume(returning: run(seconds)) }
        }
    }

    private static func run(_ seconds: Double) -> [Found] {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = in_port_t(7359).bigEndian
        a.sin_addr.s_addr = INADDR_BROADCAST
        let msg = Array("Who is JellyfinServer?".utf8)
        let sent = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, msg, msg.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard sent > 0 else { return [] }
        var found: [Found] = [], buf = [UInt8](repeating: 0, count: 4096)
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            let n = recv(fd, &buf, buf.count, 0)
            if n > 0, let f = try? JellyfinClient.decoder.decode(Found.self, from: Data(buf[0..<n])), !found.contains(where: { $0.id == f.id }) { found.append(f) }
        }
        return found
    }
}
#endif
