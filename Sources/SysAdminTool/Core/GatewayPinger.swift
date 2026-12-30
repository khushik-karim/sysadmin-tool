import Foundation

/// ICMP echo до шлюза без root: датаграммный ICMP-сокет macOS.
final class GatewayPinger: @unchecked Sendable {
    private let fd: Int32
    private var dst = sockaddr_in()
    private let ident = UInt16.random(in: 1...0xFFFE)
    private var seq: UInt16 = 0

    init?(_ ip: String) {
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard fd >= 0 else { return nil }
        dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dst.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, ip, &dst.sin_addr) == 1 else { close(fd); return nil }
    }

    deinit { close(fd) }

    /// Время ответа в мс; nil — ответа нет за timeout секунд.
    func ping(timeout: Double) -> Double? {
        seq &+= 1
        let s = seq
        var p = [UInt8](repeating: 0, count: 56)
        p[0] = 8
        p[4] = UInt8(ident >> 8); p[5] = UInt8(ident & 0xFF)
        p[6] = UInt8(s >> 8); p[7] = UInt8(s & 0xFF)
        for i in 8..<p.count { p[i] = UInt8(truncatingIfNeeded: i) }
        var sum: UInt32 = 0
        for i in stride(from: 0, to: p.count, by: 2) { sum += UInt32(p[i]) << 8 | UInt32(p[i + 1]) }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        let c = ~UInt16(sum)
        p[2] = UInt8(c >> 8); p[3] = UInt8(c & 0xFF)

        let t0 = DispatchTime.now().uptimeNanoseconds
        let sent = withUnsafePointer(to: &dst) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, p, p.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard sent > 0 else { return nil }
        let deadline = t0 + UInt64(timeout * 1e9)
        var buf = [UInt8](repeating: 0, count: 1500)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= deadline { return nil }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&pfd, 1, Int32((deadline - now) / 1_000_000) + 1) <= 0 { continue }
            let n = recv(fd, &buf, buf.count, 0)
            guard n > 0 else { continue }
            let t1 = DispatchTime.now().uptimeNanoseconds
            var off = 0
            if buf[0] >> 4 == 4 { off = Int(buf[0] & 0x0F) * 4 }
            guard n >= off + 8, buf[off] == 0 else { continue }
            let id = UInt16(buf[off + 4]) << 8 | UInt16(buf[off + 5])
            let sq = UInt16(buf[off + 6]) << 8 | UInt16(buf[off + 7])
            if sq == s && id == ident { return Double(t1 - t0) / 1e6 }
        }
    }
}
