#if os(iOS) || NATIVE_TOOLS
import Foundation
import Network

/// На iPhone нет команд ping, dig, traceroute и whois. Здесь их замена: те же параметры и такой же текст на выходе,
/// поэтому инструменты разбирают его тем же кодом, что и на Mac. Проверяется на Mac со сборкой -D NATIVE_TOOLS.
final class NativeTools: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private let emit: (String) -> Void
    private init(_ emit: @escaping (String) -> Void) { self.emit = emit }

    var isStopped: Bool { lock.withLock { stopped } }
    func stop() { lock.withLock { stopped = true } }

    /// Запускает замену в фоне. done получает код завершения.
    @discardableResult
    static func start(_ path: String, _ args: [String], emit: @escaping (String) -> Void, done: @escaping (Int32) -> Void) -> NativeTools {
        let t = NativeTools(emit)
        let q = DispatchQueue(label: "native." + (path as NSString).lastPathComponent, qos: .userInitiated)
        q.async { done(t.main((path as NSString).lastPathComponent, args)) }
        return t
    }

    private func main(_ name: String, _ args: [String]) -> Int32 {
        switch name {
        case "dig": return dig(args)
        case "ping", "ping6": return ping(args, v6: name == "ping6")
        case "traceroute", "traceroute6": return traceroute(args, v6: name == "traceroute6")
        case "whois": return whois(args.last ?? "")
        case "route": return route(wifi: args.contains("-ifscope"))
        case "scutil": return scutil()
        case "curl": return httpGet(args.last ?? "")
        case "networksetup": emit("Hardware Port: Wi-Fi\nDevice: en0\n\nHardware Port: Сотовая сеть\nDevice: pdp_ip0\n"); return 0
        case "ifconfig", "arp": return 0
        default: emit("Команда \(name) недоступна на \(Platform.deviceWord)\n"); return 127
        }
    }

    // MARK: - Адреса и сокеты

    struct Address {
        var storage = sockaddr_storage(), length: socklen_t = 0
        var family: Int32 { Int32(storage.ss_family) }
        var text: String {
            var h = [CChar](repeating: 0, count: Int(NI_MAXHOST)), s = storage
            _ = withUnsafePointer(to: &s) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getnameinfo($0, length, &h, socklen_t(h.count), nil, 0, NI_NUMERICHOST) } }
            return h.asString
        }
        func with<T>(_ f: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
            var s = storage
            return withUnsafePointer(to: &s) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { f($0, length) } }
        }
        var name: String? {
            var h = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            return with { getnameinfo($0, $1, &h, socklen_t(h.count), nil, 0, NI_NAMEREQD) } == 0 ? h.asString : nil
        }
    }

    static func resolve(_ host: String, port: Int = 0, family: Int32 = AF_UNSPEC) -> Address? {
        var hints = addrinfo(), r: UnsafeMutablePointer<addrinfo>?
        hints.ai_family = family; hints.ai_socktype = SOCK_DGRAM
        guard getaddrinfo(host, port > 0 ? String(port) : nil, &hints, &r) == 0, let a = r else { return nil }
        defer { freeaddrinfo(r) }
        var out = Address(); out.length = a.pointee.ai_addrlen
        withUnsafeMutableBytes(of: &out.storage) { $0.copyMemory(from: UnsafeRawBufferPointer(start: a.pointee.ai_addr, count: Int(a.pointee.ai_addrlen))) }
        return out
    }

    private static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

    /// Ждёт данных не дольше ms, прерывается остановкой.
    private func wait(_ fd: Int32, _ ms: Double, _ events: Int32 = POLLIN) -> Bool {
        let end = Self.now() + ms
        while !isStopped {
            let left = end - Self.now(); if left <= 0 { return false }
            var p = pollfd(fd: fd, events: Int16(events), revents: 0)
            let n = poll(&p, 1, Int32(min(left, 100).rounded(.up)))
            if n > 0 { return true }
            if n < 0, errno != EINTR { return false }
        }
        return false
    }

    /// TCP-соединение с ограничением по времени.
    private func connectTCP(_ a: Address, _ ms: Double) -> Int32? {
        let fd = socket(a.family, SOCK_STREAM, 0); guard fd >= 0 else { return nil }
        var on: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        if a.with({ connect(fd, $0, $1) }) != 0 {
            var e: Int32 = 0, n = socklen_t(4)
            guard errno == EINPROGRESS, wait(fd, ms, POLLOUT), getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &n) == 0, e == 0 else { close(fd); return nil }
        }
        return fd
    }

    private func sendAll(_ fd: Int32, _ d: [UInt8]) -> Bool {
        var off = 0
        while off < d.count {
            guard wait(fd, 5000, POLLOUT) else { return false }
            let n = d.withUnsafeBytes { send(fd, $0.baseAddress! + off, d.count - off, 0) }
            if n < 0 { if errno == EAGAIN || errno == EINTR { continue }; return false }
            off += n
        }
        return true
    }

    /// nil — соединение закрыто, ошибка или вышло время.
    private func receive(_ fd: Int32, _ ms: Double, _ max: Int = 65536) -> [UInt8]? {
        guard wait(fd, ms) else { return nil }
        var b = [UInt8](repeating: 0, count: max); let n = recv(fd, &b, max, 0)
        return n > 0 ? Array(b[..<n]) : nil
    }

    // MARK: - dig

    static let types: [String: UInt16] = ["A": 1, "NS": 2, "CNAME": 5, "SOA": 6, "PTR": 12, "HINFO": 13, "MX": 15, "TXT": 16, "RP": 17, "AAAA": 28, "LOC": 29, "SRV": 33, "NAPTR": 35,
        "DS": 43, "SSHFP": 44, "RRSIG": 46, "NSEC": 47, "DNSKEY": 48, "NSEC3": 50, "NSEC3PARAM": 51, "TLSA": 52, "CDS": 59, "CDNSKEY": 60, "SVCB": 64, "HTTPS": 65, "SPF": 99, "AXFR": 252, "ANY": 255, "CAA": 257]
    private static let typeNames = Dictionary(uniqueKeysWithValues: types.map { ($1, $0) })
    private static let rcodes = ["NOERROR", "FORMERR", "SERVFAIL", "NXDOMAIN", "NOTIMP", "REFUSED", "YXDOMAIN", "YXRRSET", "NXRRSET", "NOTAUTH", "NOTZONE"]

    /// Серверы DNS, которые использует система.
    static func systemServers() -> [String] {
        // Функции libresolv открытые, но без модуля для Swift. Структура res_state меньше 1 КБ.
        typealias Fn = @convention(c) (UnsafeMutableRawPointer) -> Int32
        typealias Get = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, Int32) -> Int32
        guard let lib = dlopen("/usr/lib/libresolv.9.dylib", RTLD_NOW), let i = dlsym(lib, "res_9_ninit"), let g = dlsym(lib, "res_9_getservers"), let d = dlsym(lib, "res_9_ndestroy") else { return [] }
        let st = UnsafeMutableRawPointer.allocate(byteCount: 8192, alignment: 16); defer { st.deallocate() }
        st.initializeMemory(as: UInt8.self, repeating: 0, count: 8192)
        guard unsafeBitCast(i, to: Fn.self)(st) == 0 else { return [] }
        defer { _ = unsafeBitCast(d, to: Fn.self)(st) }
        let one = 128, list = UnsafeMutableRawPointer.allocate(byteCount: one * 8, alignment: 16); defer { list.deallocate() }
        list.initializeMemory(as: UInt8.self, repeating: 0, count: one * 8)
        let n = Int(unsafeBitCast(g, to: Get.self)(st, list, 8))
        return (0..<max(0, min(n, 8))).compactMap { k in
            let p = list + k * one, len = Int(p.load(as: UInt8.self)); guard len > 0, len <= one else { return nil }
            var a = Address(); a.length = socklen_t(len); withUnsafeMutableBytes(of: &a.storage) { $0.copyMemory(from: UnsafeRawBufferPointer(start: p, count: len)) }
            return a.text
        }
    }

    static func reverseName(_ ip: String) -> String? {
        var a4 = in_addr(), a6 = in6_addr()
        if inet_pton(AF_INET, ip, &a4) == 1 { return ip.split(separator: ".").reversed().joined(separator: ".") + ".in-addr.arpa" }
        guard inet_pton(AF_INET6, ip, &a6) == 1 else { return nil }
        return withUnsafeBytes(of: &a6) { $0.reversed().map { String(format: "%x.%x", $0 & 15, $0 >> 4) }.joined(separator: ".") } + ".ip6.arpa"
    }

    static func query(_ name: String, _ type: UInt16, id: UInt16, recurse: Bool, dnssec: Bool, edns: Bool) -> [UInt8]? {
        func u16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 255)] }
        var q = u16(id) + [recurse ? 1 : 0, 0x20] + u16(1) + u16(0) + u16(0) + u16(edns ? 1 : 0)
        for l in name.split(separator: ".") { let b = Array(l.utf8); guard b.count < 64 else { return nil }; q += [UInt8(b.count)] + b }
        q += [0] + u16(type) + u16(1)
        if edns { q += [0] + u16(41) + u16(1232) + [0, 0, dnssec ? 0x80 : 0, 0] + u16(0) }
        return q.count < 512 ? q : nil
    }

    private func dig(_ args: [String]) -> Int32 {
        var server: String?, words: [String] = [], opts = Set<String>(), time = 5.0, tries = 3, i = 0, reverse = false
        while i < args.count {
            let a = args[i]; i += 1
            if a.hasPrefix("@") { server = String(a.dropFirst()) }
            else if a.hasPrefix("+time=") { time = Double(a.dropFirst(6)) ?? 5 }
            else if a.hasPrefix("+tries=") { tries = Int(a.dropFirst(7)) ?? 3 }
            else if a.hasPrefix("+") { opts.insert(String(a.dropFirst())) }
            else if a == "-x", i < args.count { words = [Self.reverseName(args[i]) ?? args[i], "PTR"]; i += 1; reverse = true }
            else { words.append(a) }
        }
        let typeName = words.count > 1 ? words[1].uppercased() : "A", short = opts.contains("short")
        guard var name = words.first, let type = Self.types[typeName] ?? (typeName.hasPrefix("TYPE") ? UInt16(typeName.dropFirst(4)) : nil) else { emit(";; неизвестный тип записи\n"); return 1 }
        // Имена не из латиницы переводит система; здесь — только точка в конце.
        if !reverse, !name.utf8.allSatisfy({ $0 < 128 }), let h = URL(string: "http://\(name)/")?.host(percentEncoded: true) { name = h }
        while name.hasSuffix("."), name.count > 1 { name.removeLast() }
        if name == "." { name = "" }
        let servers = server.map { [$0] } ?? Self.systemServers()
        guard !servers.isEmpty else { emit(";; не найден сервер DNS\n"); return 9 }
        var edns = true, attempt = 0
        while attempt < max(1, tries), !isStopped {
            for s in servers {
                guard let a = Self.resolve(s, port: 53) else { emit("dig: couldn't get address for '\(s)': not found\n"); return 10 }
                let id = UInt16.random(in: 1...UInt16.max), begin = Self.now()
                guard let q = Self.query(name, type, id: id, recurse: !opts.contains("norecurse"), dnssec: opts.contains("dnssec"), edns: edns && type != 252) else { emit("dig: '\(name)' is not a legal IDNA2008 name\n"); return 10 }
                if type == 252 { return transfer(a, q, id, time * 1000, server: s) }
                guard var m = askUDP(a, q, id, time * 1000) else { continue }
                if m[2] & 2 != 0, let t = askTCP(a, q, id, time * 1000) { m = t }
                // Старые серверы не понимают EDNS: повторяем без него.
                if edns, [1, 4].contains(m[3] & 15) { edns = false; attempt -= 1; break }
                printMessage(m, short: short, sections: !opts.contains("noall"), server: s, ms: Self.now() - begin)
                return 0
            }
            attempt += 1
        }
        emit(";; connection timed out; no servers could be reached\n"); return 9
    }

    private func askUDP(_ a: Address, _ q: [UInt8], _ id: UInt16, _ ms: Double) -> [UInt8]? {
        let fd = socket(a.family, SOCK_DGRAM, 0); guard fd >= 0 else { return nil }; defer { close(fd) }
        guard a.with({ connect(fd, $0, $1) }) == 0, send(fd, q, q.count, 0) == q.count else { return nil }
        let end = Self.now() + ms
        while Self.now() < end, let m = receive(fd, end - Self.now()) { if m.count >= 12, m[0] == UInt8(id >> 8), m[1] == UInt8(id & 255), m[2] & 0x80 != 0 { return m } }
        return nil
    }

    private func readFrame(_ fd: Int32, _ buf: inout [UInt8], _ ms: Double) -> [UInt8]? {
        let end = Self.now() + ms
        while true {
            if buf.count >= 2 { let n = Int(buf[0]) << 8 | Int(buf[1]); if buf.count >= n + 2 { let m = Array(buf[2..<n + 2]); buf.removeFirst(n + 2); return m } }
            guard let d = receive(fd, end - Self.now()) else { return nil }
            buf += d
        }
    }

    private func askTCP(_ a: Address, _ q: [UInt8], _ id: UInt16, _ ms: Double) -> [UInt8]? {
        guard let fd = connectTCP(a, ms) else { return nil }; defer { close(fd) }
        var buf: [UInt8] = []
        guard sendAll(fd, [UInt8(q.count >> 8), UInt8(q.count & 255)] + q), let m = readFrame(fd, &buf, ms), m.count >= 12, m[0] == UInt8(id >> 8), m[1] == UInt8(id & 255) else { return nil }
        return m
    }

    private func transfer(_ a: Address, _ q: [UInt8], _ id: UInt16, _ ms: Double, server: String) -> Int32 {
        guard let fd = connectTCP(a, ms) else { emit(";; Connection to \(server)#53 failed.\n"); return 9 }; defer { close(fd) }
        var buf: [UInt8] = [], soa = 0, total = 0
        guard sendAll(fd, [UInt8(q.count >> 8), UInt8(q.count & 255)] + q) else { emit("; Transfer failed.\n"); return 9 }
        while soa < 2, let m = readFrame(fd, &buf, ms), let p = DNSMessage(m), p.rcode == 0, !p.answer.isEmpty {
            for r in p.answer { emit(r.line + "\n"); total += 1; if r.type == 6 { soa += 1 } }
        }
        guard soa == 2 else { emit("; Transfer failed.\n"); return 0 }
        emit(";; XFR size: \(total) records (messages 1, bytes 0)\n"); return 0
    }

    private func printMessage(_ m: [UInt8], short: Bool, sections all: Bool, server: String, ms: Double) {
        guard let p = DNSMessage(m) else { emit(";; Got bad packet\n"); return }
        if short { emit(p.answer.map { $0.data + "\n" }.joined()); return }
        var o = ";; Got answer:\n;; ->>HEADER<<- opcode: QUERY, status: \(p.rcode < Self.rcodes.count ? Self.rcodes[p.rcode] : "RESERVED\(p.rcode)"), id: \(Int(m[0]) << 8 | Int(m[1]))\n;; flags:"
        for (b, bit, n) in [(2, 0x80, "qr"), (2, 4, "aa"), (2, 2, "tc"), (2, 1, "rd"), (3, 0x80, "ra"), (3, 0x20, "ad"), (3, 0x10, "cd")] where Int(m[b]) & bit != 0 { o += " " + n }
        o += "; QUERY: 1, ANSWER: \(p.answer.count), AUTHORITY: \(p.authority.count), ADDITIONAL: \(p.additional.count)\n"
        func part(_ n: String, _ r: [DNSMessage.Record]) { if !r.isEmpty { o += "\n;; \(n) SECTION:\n" + r.map { $0.line + "\n" }.joined() } }
        part("ANSWER", p.answer); if all { part("AUTHORITY", p.authority); part("ADDITIONAL", p.additional.filter { $0.type != 41 }) }
        emit(o + "\n;; Query time: \(Int(ms.rounded())) msec\n;; SERVER: \(server)#53(\(server))\n;; MSG SIZE  rcvd: \(m.count)\n\n")
    }

    /// Разбор ответа DNS. Все чтения с проверкой границ: ответ может быть испорчен.
    struct DNSMessage {
        struct Record { var name: String, ttl: UInt32, type: UInt16, data: String
            var line: String { "\(name)\t\t\(ttl)\tIN\t\(NativeTools.typeNames[type] ?? "TYPE\(type)")\t\(data)" } }
        var rcode = 0, answer: [Record] = [], authority: [Record] = [], additional: [Record] = []
        private let m: [UInt8]

        init?(_ m: [UInt8]) {
            self.m = m; guard m.count >= 12 else { return nil }
            rcode = Int(m[3] & 15); var i = 12
            for _ in 0..<u16(4)! { guard name(&i) != nil else { return nil }; i += 4 }
            for s in 0..<3 {
                for _ in 0..<u16(6 + s * 2)! {
                    guard let n = name(&i), let t = u16(i), let ttl = u32(i + 4), let len = u16(i + 8), i + 10 + len <= m.count else { return nil }
                    i += 10; let r = Record(name: n, ttl: ttl, type: UInt16(t), data: rdata(UInt16(t), i, len)); i += len
                    if t == 41 { rcode |= Int(ttl >> 24) << 4 }
                    if s == 0 { answer.append(r) } else if s == 1 { authority.append(r) } else { additional.append(r) }
                }
            }
        }

        private func u16(_ i: Int) -> Int? { i + 2 <= m.count ? Int(m[i]) << 8 | Int(m[i + 1]) : nil }
        private func u32(_ i: Int) -> UInt32? { i + 4 <= m.count ? m[i..<i + 4].reduce(0) { $0 << 8 | UInt32($1) } : nil }

        private func name(_ i: inout Int) -> String? {
            var o = "", p = i, jumped = false, hops = 0
            while p < m.count {
                let n = Int(m[p])
                if n == 0 { if !jumped { i = p + 1 }; return o.isEmpty ? "." : o }
                if n & 0xC0 == 0xC0 { guard let t = u16(p), hops < 64 else { return nil }; if !jumped { i = p + 2 }; jumped = true; hops += 1; p = t & 0x3FFF; continue }
                guard n < 64, p + 1 + n <= m.count else { return nil }
                for c in m[p + 1..<p + 1 + n] { o += c == 46 || c == 92 || c == 34 || c == 59 || c == 40 || c == 41 || c == 64 || c == 36 ? "\\" + String(UnicodeScalar(c)) : c > 32 && c < 127 ? String(UnicodeScalar(c)) : String(format: "\\%03d", c) }
                o += "."; p += n + 1
            }
            return nil
        }

        private func string(_ i: inout Int, _ end: Int) -> String? {
            guard i < end, i + 1 + Int(m[i]) <= end else { return nil }
            let s = m[i + 1..<i + 1 + Int(m[i])]; i += 1 + Int(m[i]); return quote(s)
        }
        private func quote(_ s: ArraySlice<UInt8>) -> String { "\"" + s.map { $0 == 34 || $0 == 92 ? "\\" + String(UnicodeScalar($0)) : $0 >= 32 && $0 < 127 ? String(UnicodeScalar($0)) : String(format: "\\%03d", $0) }.joined() + "\"" }
        private func hex(_ a: Int, _ b: Int) -> String { m[a..<max(a, b)].map { String(format: "%02X", $0) }.joined() }
        private func base64(_ a: Int, _ b: Int) -> String { Data(m[a..<max(a, b)]).base64EncodedString() }
        private func date(_ v: UInt32) -> String { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyyMMddHHmmss"; return f.string(from: Date(timeIntervalSince1970: Double(v))) }
        private func bitmap(_ a: Int, _ end: Int) -> String {
            var i = a, o: [String] = []
            while i + 2 <= end { let w = Int(m[i]), n = Int(m[i + 1]); i += 2; guard i + n <= end else { break }
                for k in 0..<n { for b in 0..<8 where m[i + k] & (0x80 >> UInt8(b)) != 0 { let t = UInt16(w * 256 + k * 8 + b); o.append(NativeTools.typeNames[t] ?? "TYPE\(t)") } }; i += n }
            return o.joined(separator: " ")
        }

        private func rdata(_ t: UInt16, _ s: Int, _ len: Int) -> String { known(t, s, s + len) ?? "\\# \(len)" + (len > 0 ? " " + hex(s, s + len) : "") }

        private func known(_ t: UInt16, _ s: Int, _ e: Int) -> String? {
            var i = s, len = e - s
            switch t {
            case 1: return len == 4 ? m[s..<e].map(String.init).joined(separator: ".") : nil
            case 28:
                guard len == 16 else { return nil }
                var b = Array(m[s..<e]), c = [CChar](repeating: 0, count: 64); inet_ntop(AF_INET6, &b, &c, 64); return c.asString
            case 2, 5, 12: return name(&i)
            case 15: i += 2; guard len > 2, let p = u16(s), let n = name(&i) else { return nil }; return "\(p) \(n)"
            case 6:
                guard let a = name(&i), let b = name(&i), i + 20 <= e else { return nil }
                return ([a, b] + (0..<5).map { String(u32(i + $0 * 4)!) }).joined(separator: " ")
            case 13, 16, 99: var o: [String] = []; while i < e { guard let x = string(&i, e) else { return nil }; o.append(x) }; return o.joined(separator: " ")
            case 33: guard len > 6, let a = u16(s), let b = u16(s + 2), let c = u16(s + 4) else { return nil }; i += 6; return name(&i).map { "\(a) \(b) \(c) \($0)" }
            case 35:
                guard len > 7, let a = u16(s), let b = u16(s + 2) else { return nil }; i += 4
                guard let f = string(&i, e), let g = string(&i, e), let r = string(&i, e), let n = name(&i) else { return nil }; return "\(a) \(b) \(f) \(g) \(r) \(n)"
            case 43, 59: return len > 4 ? "\(u16(s)!) \(m[s + 2]) \(m[s + 3]) \(hex(s + 4, e))" : nil
            case 44: return len > 2 ? "\(m[s]) \(m[s + 1]) \(hex(s + 2, e))" : nil
            case 48, 60: return len > 4 ? "\(u16(s)!) \(m[s + 2]) \(m[s + 3]) \(base64(s + 4, e))" : nil
            case 52: return len > 3 ? "\(m[s]) \(m[s + 1]) \(m[s + 2]) \(hex(s + 3, e))" : nil
            case 46:
                guard len > 18 else { return nil }; i += 18; guard let n = name(&i), i <= e else { return nil }; let ty = UInt16(u16(s)!)
                return "\(NativeTools.typeNames[ty] ?? "TYPE\(ty)") \(m[s + 2]) \(m[s + 3]) \(u32(s + 4)!) \(date(u32(s + 8)!)) \(date(u32(s + 12)!)) \(u16(s + 16)!) \(n) \(base64(i, e))"
            case 47: guard let n = name(&i), i <= e else { return nil }; return n + " " + bitmap(i, e)
            case 51: guard len >= 5 else { return nil }; return "\(m[s]) \(m[s + 1]) \(u16(s + 2)!) \(m[s + 4] == 0 ? "-" : hex(s + 5, e))"
            case 257: guard len > 2, s + 2 + Int(m[s + 1]) <= e else { return nil }; let k = s + 2 + Int(m[s + 1]); return "\(m[s]) \(String(decoding: m[s + 2..<k], as: UTF8.self)) \(quote(m[k..<e]))"
            case 64, 65:
                guard len > 2, let p = u16(s) else { return nil }; i += 2; guard let n = name(&i) else { return nil }; var o = "\(p) \(n)"
                while i < e {
                    guard let k = u16(i), let l = u16(i + 2), i + 4 + l <= e else { return nil }; let a = i + 4, z = a + l; i = z; len = l
                    switch k {
                    case 1: var j = a, v: [String] = []; while j < z { guard let x = string(&j, z) else { return nil }; v.append(String(x.dropFirst().dropLast())) }; o += " alpn=\"\(v.joined(separator: ","))\""
                    case 2: o += " no-default-alpn"
                    case 3: guard let v = u16(a) else { return nil }; o += " port=\(v)"
                    case 4: guard l % 4 == 0 else { return nil }; o += " ipv4hint=" + stride(from: a, to: z, by: 4).map { known(1, $0, $0 + 4)! }.joined(separator: ",")
                    case 5: o += " ech=" + base64(a, z)
                    case 6: guard l % 16 == 0 else { return nil }; o += " ipv6hint=" + stride(from: a, to: z, by: 16).map { known(28, $0, $0 + 16)! }.joined(separator: ",")
                    default: o += " key\(k)" + (l > 0 ? "=" + quote(m[a..<z]) : "")
                    }
                }
                return o
            default: return nil
            }
        }
    }

    // MARK: - ping

    /// Эхо-запрос. Контрольную сумму ICMPv6 считает система.
    private static func echo(_ seq: UInt16, id: UInt16, size: Int, v6: Bool) -> [UInt8] {
        var p: [UInt8] = [v6 ? 128 : 8, 0, 0, 0, UInt8(id >> 8), UInt8(id & 255), UInt8(seq >> 8), UInt8(seq & 255)] + (0..<size).map { UInt8($0 & 255) }
        if v6 { return p }
        var s: UInt32 = 0
        for i in stride(from: 0, to: p.count, by: 2) { s += UInt32(p[i]) << 8 | (i + 1 < p.count ? UInt32(p[i + 1]) : 0) }
        while s >> 16 != 0 { s = s & 0xFFFF + s >> 16 }
        let c = ~UInt16(s); p[2] = UInt8(c >> 8); p[3] = UInt8(c & 255); return p
    }

    private struct Reply { var from: String, address: Address, type: UInt8, code: UInt8, seq: UInt16, ttl: Int, bytes: Int, at: Double }

    /// Ответ на наш запрос: эхо или ошибка ICMP, внутри которой лежит начало нашего пакета.
    private func readReply(_ fd: Int32, id: UInt16, v6: Bool) -> Reply? {
        var b = [UInt8](repeating: 0, count: 65536), a = Address(), ctl = [UInt8](repeating: 0, count: 256), hop = 0
        var n = 0
        b.withUnsafeMutableBytes { bp in ctl.withUnsafeMutableBytes { cp in withUnsafeMutablePointer(to: &a.storage) { sp in
            var v = iovec(iov_base: bp.baseAddress, iov_len: bp.count)
            withUnsafeMutablePointer(to: &v) { vp in
                var h = msghdr(msg_name: sp, msg_namelen: socklen_t(MemoryLayout<sockaddr_storage>.size), msg_iov: vp, msg_iovlen: 1, msg_control: cp.baseAddress, msg_controllen: socklen_t(cp.count), msg_flags: 0)
                n = recvmsg(fd, &h, 0); a.length = h.msg_namelen
                // Единственное служебное сообщение, которое мы просили, — число переходов IPv6.
                if v6, h.msg_controllen >= 16, cp.load(fromByteOffset: 8, as: Int32.self) == 47 { hop = Int(cp.load(fromByteOffset: 12, as: Int32.self)) }
            }
        } } }
        let at = Self.now(); guard n >= 8 else { return nil }
        var o = 0
        if !v6 { if b[0] >> 4 == 4 { hop = Int(b[8]); o = Int(b[0] & 15) * 4 } }
        guard n >= o + 8 else { return nil }
        let t = b[o]; var k = o
        if v6 ? t < 128 : [3, 4, 11, 12].contains(t) {
            k = o + 8; if v6 { k += 40 } else { guard n > k else { return nil }; k += Int(b[k] & 15) * 4 }
            guard n >= k + 8, b[k] == (v6 ? 128 : 8) else { return nil }
        } else if t != (v6 ? 129 : 0) { return nil }
        guard UInt16(b[k + 4]) << 8 | UInt16(b[k + 5]) == id else { return nil }
        return Reply(from: a.text, address: a, type: t, code: b[o + 1], seq: UInt16(b[k + 6]) << 8 | UInt16(b[k + 7]), ttl: hop, bytes: n - o, at: at)
    }

    private func icmpSocket(_ v6: Bool) -> Int32 {
        let fd = socket(v6 ? AF_INET6 : AF_INET, SOCK_DGRAM, v6 ? Int32(IPPROTO_ICMPV6) : IPPROTO_ICMP)
        if fd >= 0 { _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK); if v6 { var on: Int32 = 1; setsockopt(fd, Int32(IPPROTO_IPV6), 37 /* IPV6_RECVHOPLIMIT */, &on, 4) } }
        return fd
    }

    private func ping(_ args: [String], v6: Bool) -> Int32 {
        var count = 0, interval = 1.0, size = 56, limit = 0.0, wait = 0.0, i = 0
        while i + 1 < args.count {
            let v = args[i + 1]
            switch args[i] {
            case "-c": count = Int(v) ?? 0; case "-i": interval = Double(v) ?? 1; case "-s": size = Int(v) ?? 56
            case "-t": limit = (Double(v) ?? 0) * 1000; case "-W": wait = Double(v) ?? 0
            default: i -= 1 }
            i += 2
        }
        let host = args.last ?? "", tool = v6 ? "ping6" : "ping"
        guard let a = Self.resolve(host, family: v6 ? AF_INET6 : AF_INET) else { emit("\(tool): cannot resolve \(host): Unknown host\n"); return 68 }
        let fd = icmpSocket(v6); guard fd >= 0 else { emit("\(tool): socket: \(String(cString: strerror(errno)))\n"); return 71 }; defer { close(fd) }
        size = min(max(size, 0), 65000)
        let id = UInt16.random(in: 1...UInt16.max), begin = Self.now(), step = max(interval, 0.1) * 1000
        emit("PING \(host) (\(a.text)): \(size) data bytes\n")
        var sent: [Double] = [], got = Set<Int>(), rtt: [Double] = [], n = 0
        /// Собирает ответы до указанного времени.
        func collect(until end: Double, all: Bool) {
            while Self.now() < end, !isStopped, !(all && got.count >= n) {
                guard self.wait(fd, end - Self.now()) else { return }
                guard let r = readReply(fd, id: id, v6: v6) else { continue }
                let s = sent.indices.last { $0 & 0xFFFF == Int(r.seq) } ?? -1; guard s >= 0 else { continue }
                if r.type == (v6 ? 129 : 0) {
                    let ms = r.at - sent[s]; if got.insert(s).inserted { rtt.append(ms) }
                    emit(v6 ? "\(r.bytes) bytes from \(r.from), icmp_seq=\(s) hlim=\(r.ttl) time=\(String(format: "%.3f", ms)) ms\n" : "\(r.bytes) bytes from \(r.from): icmp_seq=\(s) ttl=\(r.ttl) time=\(String(format: "%.3f", ms)) ms\n")
                } else {
                    emit("\(r.bytes) bytes from \(r.from): \(r.type == (v6 ? 3 : 11) ? "Time to live exceeded" : "Destination \(r.code == 0 ? "Net" : r.code == 1 ? "Host" : r.code == 3 ? "Port" : "") Unreachable")\n")
                }
            }
        }
        while !isStopped, count == 0 || n < count, limit == 0 || Self.now() - begin < limit {
            let p = Self.echo(UInt16(n & 0xFFFF), id: id, size: size, v6: v6); sent.append(Self.now()); n += 1
            if a.with({ sendto(fd, p, p.count, 0, $0, $1) }) < 0 { emit("\(tool): sendto: \(String(cString: strerror(errno)))\n") }
            let end = begin + Double(n) * step, last = count > 0 && n == count
            let until = last ? Self.now() + (wait > 0 ? wait : max(step, 2000)) : end
            collect(until: limit > 0 ? min(until, begin + limit) : until, all: last)
            if !isStopped, !got.contains(n - 1), !last { emit("Request timeout for icmp_seq \(n - 1)\n") }
        }
        emit("\n--- \(host) \(tool) statistics ---\n\(n) packets transmitted, \(got.count) packets received, \(String(format: "%.1f", n == 0 ? 0 : Double(n - got.count) / Double(n) * 100))% packet loss\n")
        if !rtt.isEmpty {
            let avg = rtt.reduce(0, +) / Double(rtt.count), dev = (rtt.map { ($0 - avg) * ($0 - avg) }.reduce(0, +) / Double(rtt.count)).squareRoot()
            emit(String(format: "round-trip min/avg/max/stddev = %.3f/%.3f/%.3f/%.3f ms\n", rtt.min()!, avg, rtt.max()!, dev))
        }
        return got.isEmpty ? 2 : 0
    }

    // MARK: - Поиск устройств

    /// Адреса, ответившие на ping.
    static func echo(_ ips: [String], wait ms: Double = 500) -> Set<String> {
        let t = NativeTools { _ in }, fd = t.icmpSocket(false); guard fd >= 0 else { return [] }; defer { close(fd) }
        let id = UInt16.random(in: 1...UInt16.max), want = Set(ips); var out = Set<String>()
        for (n, ip) in ips.enumerated() {
            guard let a = resolve(ip, family: AF_INET) else { continue }
            let p = echo(UInt16(n & 0xFFFF), id: id, size: 32, v6: false); _ = a.with { sendto(fd, p, p.count, 0, $0, $1) }
        }
        let end = now() + ms
        while out.count < want.count, t.wait(fd, end - now()) { if let r = t.readReply(fd, id: id, v6: false), r.type == 0, want.contains(r.from) { out.insert(r.from) } }
        return out
    }

    /// Адреса, где порт открыт или соединение отклонено: значит, устройство есть. Порты: веб, общие папки, iPhone, принтеры.
    static func knock(_ ips: [String], ports: [Int] = [80, 443, 445, 62078], wait ms: Double = 350) -> Set<String> {
        var out = Set<String>()
        for start in stride(from: 0, to: ips.count, by: 24) {
            var open: [(Int32, String)] = []; defer { open.forEach { close($0.0) } }
            for ip in ips[start..<min(start + 24, ips.count)] { for port in ports {
                guard let a = resolve(ip, port: port, family: AF_INET) else { continue }
                let fd = socket(AF_INET, SOCK_STREAM, 0); guard fd >= 0 else { continue }
                _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
                if a.with({ connect(fd, $0, $1) }) == 0 || errno == ECONNREFUSED { out.insert(ip); close(fd) } else if errno == EINPROGRESS { open.append((fd, ip)) } else { close(fd) }
            } }
            let end = now() + ms
            while !open.isEmpty, now() < end {
                var p = open.map { pollfd(fd: $0.0, events: Int16(POLLOUT), revents: 0) }
                guard poll(&p, nfds_t(p.count), Int32(max(1, end - now()))) > 0 else { break }
                for k in p.indices.reversed() where p[k].revents != 0 {
                    var e: Int32 = 0, n = socklen_t(4); getsockopt(p[k].fd, SOL_SOCKET, SO_ERROR, &e, &n)
                    if e == 0 || e == ECONNREFUSED { out.insert(open[k].1) }
                    close(p[k].fd); open.remove(at: k)
                }
            }
        }
        return out
    }

    // MARK: - traceroute

    /// Всегда ICMP: ответы на UDP система программам без особых прав не отдаёт.
    private func traceroute(_ args: [String], v6: Bool) -> Int32 {
        var hops = 30, wait = 2.0, probes = 3, names = true, i = 0
        while i < args.count - 1 {
            switch args[i] {
            case "-m": hops = Int(args[i + 1]) ?? 30; i += 1; case "-w": wait = Double(args[i + 1]) ?? 2; i += 1; case "-q": probes = Int(args[i + 1]) ?? 3; i += 1
            case "-n": names = false; default: break }
            i += 1
        }
        let host = args.last ?? ""
        guard let a = Self.resolve(host, family: v6 ? AF_INET6 : AF_INET) else { emit("traceroute: unknown host \(host)\n"); return 1 }
        let fd = icmpSocket(v6); guard fd >= 0 else { emit("traceroute: socket: \(String(cString: strerror(errno)))\n"); return 1 }; defer { close(fd) }
        emit("traceroute to \(host) (\(a.text)), \(hops) hops max, \(v6 ? 60 : 48) byte packets\n")
        let id = UInt16.random(in: 1...UInt16.max); var seq: UInt16 = 0
        for h in 1...max(1, min(hops, 64)) {
            if isStopped { return 0 }
            var ttl = Int32(h), last = "", done = false; emit(String(format: "%2d ", h))
            setsockopt(fd, v6 ? Int32(IPPROTO_IPV6) : IPPROTO_IP, v6 ? IPV6_UNICAST_HOPS : IP_TTL, &ttl, 4)
            for _ in 0..<probes where !isStopped {
                seq += 1; let p = Self.echo(seq, id: id, size: v6 ? 12 : 20, v6: v6), t = Self.now(); var reply: Reply?
                if a.with({ sendto(fd, p, p.count, 0, $0, $1) }) < 0 { emit(" !\(String(cString: strerror(errno)))"); continue }
                while reply == nil, self.wait(fd, t + wait * 1000 - Self.now()) { if let r = readReply(fd, id: id, v6: v6), r.seq == seq { reply = r } }
                guard let r = reply else { if !isStopped { emit(" *") }; continue }
                if r.from != last { emit((last.isEmpty ? "" : "\n   ") + " " + (names ? "\(r.address.name ?? r.from) (\(r.from))" : r.from)); last = r.from }
                emit(String(format: "  %.3f ms", r.at - t))
                if r.type == (v6 ? 129 : 0) { done = true }
                else if r.type == (v6 ? 1 : 3) { done = true; emit(r.code == 0 ? " !N" : r.code == 1 ? " !H" : " !X") }
            }
            emit("\n"); if done { return 0 }
        }
        return 0
    }

    // MARK: - whois

    private func askWhois(_ server: String, _ q: String) -> String? {
        guard let a = Self.resolve(server, port: 43), let fd = connectTCP(a, 8000) else { return nil }; defer { close(fd) }
        guard sendAll(fd, Array((q + "\r\n").utf8)) else { return nil }
        var d: [UInt8] = []; while d.count < 400_000, let x = receive(fd, 10000) { d += x }
        return String(data: Data(d), encoding: .utf8) ?? String(data: Data(d), encoding: .isoLatin1)
    }

    /// Начинаем с IANA и идём по ссылкам на реестр и регистратора.
    private func whois(_ q: String) -> Int32 {
        var server = "whois.iana.org", seen = Set<String>(), code: Int32 = 1
        while !isStopped, seen.count < 4, seen.insert(server.lowercased()).inserted {
            let ask = server == "whois.verisign-grs.com" ? "domain \(q)" : server == "whois.arin.net" ? (q.uppercased().hasPrefix("AS") ? "a + \(q.dropFirst(2))" : "n + \(q)") : server == "whois.denic.de" ? "-T dn,ace \(q)" : q
            guard let t = askWhois(server, ask), !t.isEmpty else { emit("% \(server) не отвечает\n"); break }
            emit((seen.count > 1 ? "\n" : "") + "# \(server)\n\n" + t.replacingOccurrences(of: "\r", with: "") + "\n"); code = 0
            guard let next = Self.referral(t) else { break }
            server = next
        }
        return code
    }

    static func referral(_ t: String) -> String? {
        for l in t.split(whereSeparator: \.isNewline) {
            let s = l.trimmingCharacters(in: .whitespaces), low = s.lowercased()
            for k in ["refer:", "whois:", "registrar whois server:", "whois server:", "referralserver:"] where low.hasPrefix(k) {
                var v = s.dropFirst(k.count).trimmingCharacters(in: .whitespaces).lowercased()
                if v.hasPrefix("rwhois://") { continue }
                for p in ["whois://", "https://", "http://"] where v.hasPrefix(p) { v = String(v.dropFirst(p.count)) }
                v = String(v.prefix { $0 != "/" && $0 != ":" })
                if v.contains("."), Validator.host(v) != nil { return v }
            }
        }
        return nil
    }

    // MARK: - Сеть

    private func path(wifi: Bool) -> NWPath? {
        let m = wifi ? NWPathMonitor(requiredInterfaceType: .wifi) : NWPathMonitor(), s = DispatchSemaphore(value: 0); nonisolated(unsafe) var p: NWPath?
        m.pathUpdateHandler = { if p == nil { p = $0; s.signal() } }
        m.start(queue: .global()); _ = s.wait(timeout: .now() + 2); m.cancel(); return p
    }

    /// Роутер из таблицы маршрутов: система не всегда сообщает его вместе с состоянием сети.
    private static func routerFromTable(_ index: Int?) -> String? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, 2 /* NET_RT_FLAGS */, 2 /* RTF_GATEWAY */], len = 0
        guard let index, sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return nil }
        var b = [UInt8](repeating: 0, count: len); guard sysctl(&mib, 6, &b, &len, nil, 0) == 0 else { return nil }
        return b.withUnsafeBytes { p in
            var o = 0; let head = 92   // размер rt_msghdr
            while o + head + 32 <= len {
                let n = Int(p.loadUnaligned(fromByteOffset: o, as: UInt16.self)); guard n >= head + 32, o + n <= len else { return nil }
                let dst = o + head, gw = dst + max(4, (Int(p[dst]) + 3) & ~3)
                if Int(p.loadUnaligned(fromByteOffset: o + 4, as: UInt16.self)) == index, gw + 8 <= o + n, p[gw + 1] == UInt8(AF_INET), p[dst] < 8 || p[dst + 4..<dst + 8].allSatisfy({ $0 == 0 }) {
                    return p[gw + 4..<gw + 8].map(String.init).joined(separator: ".")
                }
                o += n
            }
            return nil
        }
    }

    private func route(wifi: Bool) -> Int32 {
        guard let p = path(wifi: wifi), p.status == .satisfied else { emit("route: writing to routing socket: not in table\n"); return 1 }
        let g = p.gateways.compactMap { e -> String? in if case .hostPort(let h, _) = e, case .ipv4(let a) = h { return "\(a)".components(separatedBy: "%")[0] }; return nil }.first ?? Self.routerFromTable(p.availableInterfaces.first?.index)
        emit("   route to: default\n" + (g.map { "    gateway: \($0)\n" } ?? "") + (p.availableInterfaces.first.map { "  interface: \($0.name)\n" } ?? "")); return 0
    }

    private func scutil() -> Int32 { for (i, s) in Self.systemServers().enumerated() { emit("  nameserver[\(i)] : \(s)\n") }; return 0 }

    /// Простой GET по HTTP с заголовками: система разрешает программам только HTTPS, а страницу входа видно лишь так.
    private func httpGet(_ url: String) -> Int32 {
        guard let u = URL(string: url), let h = u.host, let a = Self.resolve(h, port: u.port ?? 80), let fd = connectTCP(a, 6000) else { return 7 }; defer { close(fd) }
        guard sendAll(fd, Array("GET \(u.path.isEmpty ? "/" : u.path) HTTP/1.0\r\nHost: \(h)\r\nUser-Agent: curl/8\r\nAccept: */*\r\nConnection: close\r\n\r\n".utf8)) else { return 55 }
        var d: [UInt8] = []; let end = Self.now() + 6000
        while d.count < 200_000, Self.now() < end, let x = receive(fd, end - Self.now()) { d += x }
        emit(String(decoding: d, as: UTF8.self)); return d.isEmpty ? 52 : 0
    }
}
#endif
