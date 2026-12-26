import Foundation

struct IPv4Addr: Hashable {
    let address: String
    let netmask: String
}

struct NetInterface: Identifiable, Hashable {
    var id: String { name }
    let name: String
    var displayName: String?
    var isUp = false
    var isRunning = false
    var isLoopback = false
    var mac: String?
    var ipv4: [IPv4Addr] = []
    var ipv6: [String] = []

    var hasAddresses: Bool { !ipv4.isEmpty || !ipv6.isEmpty }
}

enum NetInfo {
    /// Частный IPv4 (RFC 1918), link-local или CGNAT — адреса локальных сетей.
    nonisolated static func isPrivateIPv4(_ ip: String) -> Bool {
        let o = ip.split(separator: ".").compactMap { Int($0) }
        guard o.count == 4 else { return false }
        return o[0] == 10 || (o[0] == 172 && (16...31).contains(o[1])) || (o[0] == 192 && o[1] == 168)
            || (o[0] == 169 && o[1] == 254) || (o[0] == 100 && (64...127).contains(o[1]))
    }

    /// Список интерфейсов через getifaddrs.
    static func interfaces() -> [NetInterface] {
        var ptr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ptr) == 0, let first = ptr else { return [] }
        defer { freeifaddrs(ptr) }

        var dict: [String: NetInterface] = [:]
        var order: [String] = []

        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = p.pointee
            let name = String(cString: ifa.ifa_name)
            if dict[name] == nil {
                let flags = Int32(ifa.ifa_flags)
                dict[name] = NetInterface(
                    name: name,
                    isUp: flags & IFF_UP != 0,
                    isRunning: flags & IFF_RUNNING != 0,
                    isLoopback: flags & IFF_LOOPBACK != 0)
                order.append(name)
            }
            guard let sa = ifa.ifa_addr else { continue }
            let family = Int32(sa.pointee.sa_family)

            if family == AF_INET || family == AF_INET6 {
                let addr = numericHost(sa)
                if family == AF_INET {
                    let mask = ifa.ifa_netmask.map { numericHost($0) } ?? ""
                    dict[name]?.ipv4.append(IPv4Addr(address: addr, netmask: mask))
                } else {
                    dict[name]?.ipv6.append(addr)
                }
            } else if family == AF_LINK {
                if let mac = macAddress(sa) { dict[name]?.mac = mac }
            }
        }
        let real = macLock.withLock { macs }
        for (n, m) in real where dict[n]?.mac == hiddenMac { dict[n]?.mac = m }
        return order.compactMap { dict[$0] }
    }

    /// Новые версии macOS вместо MAC-адреса отдают программам эту заглушку; системной ifconfig виден настоящий.
    private static let hiddenMac = "02:00:00:00:00:00"
    private static let macLock = NSLock()
    nonisolated(unsafe) private static var macs: [String: String] = [:]

    /// Узнаёт настоящие MAC для `interfaces()`. Частный адрес Wi-Fi меняется от сети к сети, поэтому вызывается перед показом.
    static func loadMacs() async {
        guard interfaces().contains(where: { $0.mac == hiddenMac }) || !macLock.withLock({ macs.isEmpty }) else { return }
        let r = await Shell.run("/sbin/ifconfig", ["-a"], timeout: 5)
        var out: [String: String] = [:], name = ""
        for l in r.output.split(separator: "\n") {
            if let c = l.first, !c.isWhitespace { name = String(l.prefix { $0 != ":" }) }
            let t = l.split(separator: " ")
            if t.count > 1, t[0].trimmingCharacters(in: .whitespaces) == "ether" { out[name] = String(t[1]) }
        }
        macLock.withLock { macs = out }
    }

    private static func numericHost(_ sa: UnsafeMutablePointer<sockaddr>) -> String {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
        return host.asString
    }

    private static func macAddress(_ sa: UnsafeMutablePointer<sockaddr>) -> String? {
        sa.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { dl -> String? in
            let d = dl.pointee
            guard d.sdl_alen == 6 else { return nil }
            let offset = MemoryLayout<sockaddr_dl>.offset(of: \sockaddr_dl.sdl_data) ?? 8
            let base = UnsafeRawPointer(dl).advanced(by: offset + Int(d.sdl_nlen))
            let bytes = (0..<6).map { base.load(fromByteOffset: $0, as: UInt8.self) }
            if bytes.allSatisfy({ $0 == 0 }) { return nil }
            return bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
        }
    }

    /// «Wi-Fi» → en0 и т.п.
    static func hardwarePorts() async -> [String: String] {
        let r = await Shell.run("/usr/sbin/networksetup", ["-listallhardwareports"])
        var result: [String: String] = [:]
        var port: String?
        for line in r.output.split(separator: "\n") {
            if line.hasPrefix("Hardware Port: ") {
                port = String(line.dropFirst("Hardware Port: ".count))
            } else if line.hasPrefix("Device: "), let p = port {
                result[String(line.dropFirst("Device: ".count))] = p
                port = nil
            }
        }
        return result
    }

    static func defaultRoute() async -> (gateway: String?, interface: String?) {
        let r = await Shell.run("/sbin/route", ["-n", "get", "default"])
        var gw: String?, iface: String?
        for line in r.output.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("gateway:") { gw = t.dropFirst(8).trimmingCharacters(in: .whitespaces) }
            if t.hasPrefix("interface:") { iface = t.dropFirst(10).trimmingCharacters(in: .whitespaces) }
        }
        return (gw, iface)
    }

    static func dnsServers() async -> [String] {
        let r = await Shell.run("/usr/sbin/scutil", ["--dns"])
        var seen: [String] = []
        for line in r.output.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("nameserver["), let colon = t.firstIndex(of: ":") else { continue }
            let v = t[t.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !seen.contains(v) { seen.append(v) }
        }
        return seen
    }

    static func searchDomains() async -> [String] {
        let r = await Shell.run("/usr/sbin/scutil", ["--dns"])
        var seen: [String] = []
        for line in r.output.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("search domain["), let colon = t.firstIndex(of: ":") else { continue }
            let v = t[t.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !seen.contains(v) { seen.append(v) }
        }
        return seen
    }

    static func publicIP(ipv6: Bool) async -> String {
        let url = URL(string: ipv6 ? "https://api64.ipify.org" : "https://api.ipify.org")!
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return "недоступно"
        }
    }

    static func uptime() -> String {
        let s = Int(ProcessInfo.processInfo.systemUptime)
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
        return d > 0 ? "\(d) д \(h) ч \(m) мин" : "\(h) ч \(m) мин"
    }
}
