import Foundation

/// Ответ одного сервера DHCP.
struct DhcpServer: Identifiable {
    var iface = "", ip = "", from = ""
    var offered = "", mask = "", gateways: [String] = [], dns: [String] = [], ntp: [String] = []
    var domain = "", tftp = "", wpad = "", routes: [String] = []
    var lease: UInt32?
    var ms = 0.0
    var mac: String?
    var id: String { "\(iface)|\(ip)|\(from)" }

    var vendor: String { mac.map { OUI.describe($0) } ?? "" }

    /// Строки для экрана и отчёта; пустые пропускаются.
    var rows: [(String, String)] {
        [("Предлагает адрес", offered), ("Маска", mask.isEmpty ? "" : mask + (Dhcp.prefix(mask).map { " (/\($0))" } ?? "")), ("Шлюз", gateways.joined(separator: ", ")), ("DNS", dns.joined(separator: ", ")),
         ("Аренда", lease.map(Dhcp.leaseText) ?? ""), ("Домен", domain), ("Время (NTP)", ntp.joined(separator: ", ")), ("Загрузка по сети", tftp),
         ("Прокси (WPAD)", wpad), ("Маршруты", routes.joined(separator: "; ")), ("MAC сервера", mac.map { $0 + (vendor.isEmpty ? "" : " · \(vendor)") } ?? ""),
         ("Ответ пришёл с", from == ip ? "" : from), ("Ответил за", "\(ms.fmt(0)) мс")].filter { !$0.1.isEmpty }
    }
}

struct DhcpIface { let name: String, ip: String, mask: String, mac: [UInt8]; var gateway = "" }

/// Какие серверы DHCP есть в сети: обычный запрос DISCOVER и сбор всех предложений.
/// REQUEST не отправляется, поэтому адрес не занимается и настройки сети не меняются.
enum Dhcp {
    static let duration = 8000.0
    private static let wanted: [UInt8] = [1, 3, 6, 15, 42, 51, 54, 58, 66, 121, 252]

    static func packet(xid: UInt32, mac: [UInt8], secs: UInt16, relay: String?) -> Data {
        var d = Data([1, 1, 6, relay == nil ? 0 : 1])
        d.append(contentsOf: withUnsafeBytes(of: xid.bigEndian, Array.init))
        // Флаг «широковещательно»: иначе часть серверов ответит на адрес, которого у нас ещё нет.
        d.append(contentsOf: [UInt8(secs >> 8), UInt8(secs & 255), relay == nil ? 0x80 : 0, 0])
        d.append(Data(count: 12))
        d.append(contentsOf: relay.flatMap(bytes) ?? [0, 0, 0, 0])
        d.append(contentsOf: mac); d.append(Data(count: 10 + 192))
        // Client-ID (61) не добавляем: с ним сервер принимает нас за новое устройство и придерживает лишний адрес.
        d.append(contentsOf: [99, 130, 83, 99, 53, 1, 1, 55, UInt8(wanted.count)] + wanted + [255])
        if d.count < 300 { d.append(Data(count: 300 - d.count)) }
        return d
    }

    /// Предложение (OFFER) на наш запрос или nil.
    static func parse(_ b: [UInt8], from: String) -> (xid: UInt32, server: DhcpServer)? {
        guard b.count >= 244, b[0] == 2, Array(b[236..<240]) == [99, 130, 83, 99] else { return nil }
        var o: [UInt8: [UInt8]] = [:]
        func read(_ r: Range<Int>) {
            var i = r.lowerBound
            while i < r.upperBound, b[i] != 255 {
                if b[i] == 0 { i += 1; continue }
                guard i + 1 < r.upperBound, i + 2 + Int(b[i + 1]) <= r.upperBound else { return }
                // Длинный параметр может прийти несколькими частями (RFC 3396).
                o[b[i], default: []] += b[(i + 2)..<(i + 2 + Int(b[i + 1]))]
                i += 2 + Int(b[i + 1])
            }
        }
        read(240..<b.count)
        let over = o[52]?.first ?? 0
        if over & 1 != 0 { read(108..<236) }
        if over & 2 != 0 { read(44..<108) }
        guard o[53] == [2] else { return nil }
        func ip(_ a: ArraySlice<UInt8>) -> String { a.map(String.init).joined(separator: ".") }
        func list(_ k: UInt8) -> [String] { let v = o[k] ?? []; return stride(from: 0, to: v.count / 4 * 4, by: 4).map { ip(v[$0..<($0 + 4)]) } }
        func text(_ k: UInt8) -> String { LanSpeed.clean(String(decoding: (o[k] ?? []).prefix { $0 != 0 }, as: UTF8.self)) }
        var s = DhcpServer()
        s.from = from; s.ip = list(54).first ?? from
        s.offered = ip(b[16..<20]); s.mask = list(1).first ?? ""; s.gateways = list(3); s.dns = list(6); s.ntp = list(42)
        s.domain = text(15); s.tftp = text(66); s.wpad = text(252)
        if let l = o[51], l.count == 4 { s.lease = l.reduce(0) { $0 << 8 | UInt32($1) } }
        if s.tftp.isEmpty, over & 2 == 0 { s.tftp = LanSpeed.clean(String(decoding: b[44..<108].prefix { $0 != 0 }, as: UTF8.self)) }
        // Параметр 121: длина сети, значащие байты сети, шлюз.
        if let r = o[121] {
            var i = 0
            while i < r.count {
                let n = Int(r[i]), k = (n + 7) / 8
                guard n <= 32, i + 1 + k + 4 <= r.count else { break }
                let net = Array(r[(i + 1)..<(i + 1 + k)]) + [UInt8](repeating: 0, count: 4 - k)
                s.routes.append("\(ip(net[...]))/\(n) → \(ip(r[(i + 1 + k)..<(i + 5 + k)]))"); i += 5 + k
            }
        }
        return (b[4..<8].reduce(0) { $0 << 8 | UInt32($1) }, s)
    }

    static func bytes(_ ip: String) -> [UInt8]? {
        let p = ip.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        return p.count == 4 && p.allSatisfy { $0 != nil } ? p.map { $0! } : nil
    }
    static func number(_ ip: String) -> UInt32? { bytes(ip)?.reduce(0) { $0 << 8 | UInt32($1) } }
    static func prefix(_ mask: String) -> Int? { number(mask).flatMap { ~$0 & (~$0 &+ 1) == 0 ? $0.nonzeroBitCount : nil } }
    static func same(_ a: String, _ b: String, _ mask: String) -> Bool {
        guard let a = number(a), let b = number(b), let m = number(mask), m != 0 else { return true }
        return a & m == b & m
    }

    static func leaseText(_ s: UInt32) -> String {
        if s == .max { return "бессрочно" }
        let d = s / 86400, h = s % 86400 / 3600, m = s % 3600 / 60
        let p = [d > 0 ? "\(d) д" : "", h > 0 ? "\(h) ч" : "", m > 0 ? "\(m) мин" : ""].filter { !$0.isEmpty }
        return p.isEmpty ? "\(s) с" : p.joined(separator: " ")
    }

    /// Проводные и Wi-Fi интерфейсы с адресом; виртуальные сети не опрашиваются: у них свой DHCP.
    static func interfaces(gateway: String?, main: String?) -> [DhcpIface] {
        NetInfo.interfaces().filter { $0.isUp && $0.isRunning && $0.name.hasPrefix("en") }.compactMap { i in
            guard let a = i.ipv4.first, let m = i.mac else { return nil }
            let mac = m.split(separator: ":").compactMap { UInt8($0, radix: 16) }
            return mac.count == 6 ? DhcpIface(name: i.name, ip: a.address, mask: a.netmask, mac: mac, gateway: i.name == main ? gateway ?? "" : "") : nil
        }.sorted { !$0.gateway.isEmpty && $1.gateway.isEmpty }
    }

    /// Опрос; вызывать не из главного потока. Порты — для проверки на поддельном сервере.
    static func probe(_ ifs: [DhcpIface], to dest: UInt32 = INADDR_BROADCAST, server: Int = 67, client: Int = 68, duration: Double = duration,
                      stop: () -> Bool, found: ([DhcpServer]) -> Void) throws -> [DhcpServer] {
        struct Link { let i: DhcpIface, fd: Int32, xid: UInt32, relay: Bool }
        var links: [Link] = []; defer { links.forEach { close($0.fd) } }
        var denied = false
        for i in ifs {
            // Порт 68 общий с системой; если он не дался, представляемся ретранслятором: ему отвечают на 67.
            for (port, relay) in [(client, false), (server, true)] {
                let fd = socket(AF_INET, SOCK_DGRAM, 0); guard fd >= 0 else { continue }
                var on: Int32 = 1, idx = Int32(if_nametoindex(i.name))
                for o in [SO_REUSEADDR, SO_REUSEPORT, SO_BROADCAST] { setsockopt(fd, SOL_SOCKET, o, &on, 4) }
                if dest == INADDR_BROADCAST { setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &idx, 4) }
                var a = LanSocket.v4(INADDR_ANY, port)
                if LanSocket.with(&a, { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }) == 0 {
                    links.append(Link(i: i, fd: fd, xid: .random(in: 1...(.max)), relay: relay)); break
                }
                close(fd); denied = true
            }
        }
        guard !links.isEmpty else { throw LanSpeed.Failure(denied ? "Система не дала открыть порт DHCP (68)" : "Нет подключённой сети Wi-Fi или Ethernet") }

        var all: [String: DhcpServer] = [:], sent = 0, errors = 0, buf = [UInt8](repeating: 0, count: 4096)
        let t0 = LanSocket.now()
        while LanSocket.now() - t0 < duration, !stop() {
            // Три запроса: сервер может проверять свободный адрес пару секунд, а первый пакет — потеряться.
            if sent < 3, LanSocket.now() - t0 >= Double(sent) * 2000 {
                for l in links {
                    let p = packet(xid: l.xid, mac: l.i.mac, secs: UInt16(sent * 2), relay: l.relay ? l.i.ip : nil)
                    var a = LanSocket.v4(dest, server)
                    let n = p.withUnsafeBytes { b in LanSocket.with(&a) { sendto(l.fd, b.baseAddress, b.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
                    if n < 0 { errors += 1 }
                }
                sent += 1
                if errors == links.count * sent, sent == 3 { throw LanSpeed.Failure("Не удалось отправить запрос. Проверьте, что программе разрешён доступ к локальной сети") }
            }
            var ps = links.map { pollfd(fd: $0.fd, events: Int16(POLLIN), revents: 0) }
            guard poll(&ps, nfds_t(ps.count), 100) > 0 else { continue }
            for p in ps where p.revents & Int16(POLLIN) != 0 {
                var from = sockaddr_in(), n = socklen_t(MemoryLayout<sockaddr_in>.size)
                let got = LanSocket.with(&from) { recvfrom(p.fd, &buf, buf.count, MSG_DONTWAIT, $0, &n) }
                guard got > 0, let (xid, s) = parse(Array(buf[0..<got]), from: LanSocket.text(from)), let l = links.first(where: { $0.xid == xid }) else { continue }
                var x = s; x.iface = l.i.name; x.ms = LanSocket.now() - t0
                // Повторный ответ берём, только если он полнее; время — первого.
                if let old = all[x.id] { guard x.rows.count > old.rows.count else { continue }; x.ms = old.ms }
                all[x.id] = x; found(sorted(all))
            }
        }
        return sorted(all)
    }

    private static func sorted(_ d: [String: DhcpServer]) -> [DhcpServer] { d.values.sorted { ($0.iface, $0.ms) < ($1.iface, $1.ms) } }

    // MARK: выводы

    static func notes(_ list: [DhcpServer], _ ifs: [DhcpIface]) -> [(RTone, String)] {
        var n: [(RTone, String)] = []
        for i in ifs {
            let s = list.filter { $0.iface == i.name }, at = ifs.count > 1 ? "\(i.name): " : ""
            if s.isEmpty {
                n.append((.warn, at + (i.ip.hasPrefix("169.254.") ? "сервер DHCP не ответил, поэтому компьютер назначил себе адрес \(i.ip) и сети у него нет. Проверьте роутер и кабель." : "никто не ответил. Либо адреса в этой сети заданы вручную, либо запросы DHCP блокирует брандмауэр или коммутатор.")))
                continue
            }
            let ids = Set(s.map(\.ip))
            if ids.count == 1 {
                n.append((.good, at + "адреса раздаёт один сервер, \(s[0].ip). Другие не ответили."))
            } else {
                let base = s.first { !i.gateway.isEmpty && $0.gateways.contains(i.gateway) } ?? s[0]
                let odd = s.filter { $0.ip != base.ip && ($0.gateways != base.gateways || !same($0.offered, base.offered, base.mask)) }
                if odd.isEmpty {
                    n.append((.warn, at + "отвечают серверы: \(ids.sorted().joined(separator: ", ")). Шлюз и подсеть у них одинаковые: так выглядит резервная пара. Если вы её не настраивали, один из них лишний."))
                }
                for o in odd {
                    n.append((.bad, at + "похоже, лишний сервер DHCP: \(o.ip)\(o.vendor.isEmpty ? "" : " (\(o.vendor))"). Он раздаёт \(o.gateways.isEmpty ? "адреса без шлюза" : "шлюз \(o.gateways[0])") и адреса вида \(o.offered), а основной сервер \(base.ip) — шлюз \(base.gateways.first ?? "не указан"). Часть устройств останется без сети. Чаще всего это второй роутер, подключённый через порт LAN: отключите на нём DHCP."))
                }
            }
            for x in s {
                let w = ids.count > 1 ? "\(at)\(x.ip): " : at
                if x.gateways.isEmpty { n.append((.warn, w + "сервер не сообщает шлюз, устройства не выйдут в интернет.")) }
                else if ids.count == 1, !i.gateway.isEmpty, !x.gateways.contains(i.gateway) { n.append((.warn, w + "сервер раздаёт шлюз \(x.gateways[0]), а этот компьютер работает через \(i.gateway). Возможно, адрес здесь задан вручную или включён VPN.")) }
                else if !same(x.offered, x.gateways[0], x.mask) { n.append((.warn, w + "предложенный адрес \(x.offered) и шлюз \(x.gateways[0]) из разных подсетей, связи с интернетом не будет.")) }
                if x.dns.isEmpty { n.append((.warn, w + "сервер не сообщает DNS, сайты по именам открываться не будут.")) }
                if let l = x.lease, l < 600 { n.append((.warn, w + "очень короткая аренда (\(leaseText(l))): при перебоях роутера устройства быстро потеряют адрес.")) }
                if !x.wpad.isEmpty { n.append((.warn, w + "сервер назначает устройствам прокси: \(x.wpad). Если вы этого не настраивали, проверьте, чьё это устройство.")) }
                if !x.routes.isEmpty { n.append((.plain, w + "сервер раздаёт свои маршруты. Они могут увести трафик мимо VPN, поэтому проверьте, что их задали вы.")) }
            }
        }
        // Первая буква после необязательного имени интерфейса — прописная.
        return n.map { t, s in ifs.count > 1 ? (t, s) : (t, s.prefix(1).uppercased() + s.dropFirst()) }
    }
}
