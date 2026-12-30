import Foundation

/// Чтение ARP-таблицы ядра и ARP-sweep без внешних утилит.
///
/// Разрешение macOS «Локальная сеть» действует на процесс приложения, но не на
/// запущенные им /usr/sbin/arp и /sbin/ping: для них система скрывает узлы LAN.
/// Поэтому всё делается внутри процесса.
enum ARPTable {
    struct Entry: Hashable {
        let ip: String
        let mac: String
        let iface: String
    }

    #if os(iOS)
    // iPhone не отдаёт MAC-адреса, а его ARP-таблица может содержать лишнее. Поэтому устройство считается найденным, только если ответило само.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var alive: [String: Date] = [:]

    static func read() -> [Entry] {
        let iface = NetInfo.interfaces().first { $0.name == "en0" }?.name ?? "en0"
        return lock.withLock { alive.filter { Date().timeIntervalSince($0.value) < 600 }.keys }.map { Entry(ip: $0, mac: "", iface: iface) }
    }

    static func poke(_ ips: [String], port: UInt16 = 9) {
        let known = lock.withLock { alive }
        var found = NativeTools.echo(ips)
        // На ping отвечают не все: остальным стучимся в частые порты.
        found.formUnion(NativeTools.knock(ips.filter { !found.contains($0) && Date().timeIntervalSince(known[$0] ?? .distantPast) > 30 }))
        lock.withLock { for ip in found { alive[ip] = Date() } }
    }
    #else
    static func read() -> [Entry] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_LLINFO]
        var len = 0
        guard sysctl(&mib, u_int(mib.count), nil, &len, nil, 0) == 0, len > 0 else { return [] }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, u_int(mib.count), &buf, &len, nil, 0) == 0 else { return [] }

        var result: [Entry] = []
        buf.withUnsafeBytes { raw in
            let hdrSize = MemoryLayout<rt_msghdr>.size
            let dlDataOffset = MemoryLayout<sockaddr_dl>.offset(of: \sockaddr_dl.sdl_data) ?? 8
            var off = 0
            while off + hdrSize <= len {
                let rtm = raw.loadUnaligned(fromByteOffset: off, as: rt_msghdr.self)
                let msgLen = Int(rtm.rtm_msglen)
                guard msgLen > 0, off + msgLen <= len else { break }
                defer { off += msgLen }

                // За заголовком: sockaddr_inarp (адрес), затем sockaddr_dl (канальный уровень).
                let sinOff = off + hdrSize
                let sin = raw.loadUnaligned(fromByteOffset: sinOff, as: sockaddr_in.self)
                guard Int32(sin.sin_family) == AF_INET else { continue }
                let saLen = Int(sin.sin_len)
                let rounded = saLen > 0 ? (1 + ((saLen - 1) | (MemoryLayout<UInt32>.size - 1))) : MemoryLayout<UInt32>.size
                let sdlOff = sinOff + rounded
                guard sdlOff + dlDataOffset <= off + msgLen else { continue }
                let sdl = raw.loadUnaligned(fromByteOffset: sdlOff, as: sockaddr_dl.self)
                guard sdl.sdl_alen == 6 else { continue }   // неполная запись (incomplete)

                let macStart = sdlOff + dlDataOffset + Int(sdl.sdl_nlen)
                guard macStart + 6 <= off + msgLen else { continue }
                let bytes = (0..<6).map { raw[macStart + $0] }
                if bytes.allSatisfy({ $0 == 0xFF }) { continue }   // broadcast

                var addr = sin.sin_addr
                var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                inet_ntop(AF_INET, &addr, &ipBuf, socklen_t(ipBuf.count))
                let ip = ipBuf.asString
                let firstOctet = UInt32(bigEndian: addr.s_addr) >> 24
                if (224...239).contains(firstOctet) { continue }   // multicast

                var nameBuf = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                let iface = if_indextoname(UInt32(sdl.sdl_index), &nameBuf) != nil ? nameBuf.asString : ""
                let mac = bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
                result.append(Entry(ip: ip, mac: mac, iface: iface))
            }
        }
        return result
    }

    /// Отправляет по одному UDP-датаграмме на каждый адрес: ядро выполняет ARP-запрос,
    /// и отвечающие устройства попадают в ARP-таблицу (даже если UDP-порт закрыт).
    static func poke(_ ips: [String], port: UInt16 = 9) {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var byte: UInt8 = 0
        for ip in ips {
            var sa = sockaddr_in()
            sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            sa.sin_family = sa_family_t(AF_INET)
            sa.sin_port = port.bigEndian
            guard inet_pton(AF_INET, ip, &sa.sin_addr) == 1 else { continue }
            _ = withUnsafePointer(to: &sa) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, &byte, 1, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }
    #endif
}
