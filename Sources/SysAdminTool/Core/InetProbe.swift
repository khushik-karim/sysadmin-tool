#if os(macOS)
import CoreWLAN
#endif
import Foundation

/// Сбор фактов для диагностики интернета. Прав администратора не нужно, настройки не меняются.
struct InetProbe {
    /// Адреса разных компаний: недоступность одной ещё не значит, что интернета нет.
    var hosts = ["1.1.1.1", "8.8.8.8", "9.9.9.9", "77.88.8.8"]
    var names = ["cloudflare.com", "google.com"]
    /// Страницы с заранее известным ответом: чужой ответ — признак страницы входа.
    var plain = [("http://captive.apple.com/hotspot-detect.html", "Success"), ("http://www.msftconnecttest.com/connecttest.txt", "Microsoft Connect Test"), ("http://connectivitycheck.gstatic.com/generate_204", "")]
    var sites = ["https://www.google.com/generate_204", "https://www.cloudflare.com/cdn-cgi/trace", "https://ya.ru/"]
    /// Подмена для проверок: серверы DNS и прокси вместо системных.
    var dnsOverride: [String]?
    var proxyOverride: (String, Int)?

    /// Прогоняет проверки; `update` получает факты по мере готовности.
    func run(_ update: @escaping @Sendable (Inet.Facts) -> Void) async -> Inet.Facts {
        var f = await link()
        update(f)
        guard !f.done else { return f }
        enum Part { case gw(Bool, Double?, Double), net([String], Double?, Double?), dns([(ip: String, ms: Double?)], Bool, Bool), web(Bool, String, Inet.Site, Inet.Site, Double?) }
        let system = await NetInfo.dnsServers().filter(Validator.isIPv4).prefix(4)
        let gateway = f.gateway, dns = dnsOverride ?? Array(system), p = self
        await withTaskGroup(of: Part.self) { g in
            g.addTask {
                guard !gateway.isEmpty else { return .gw(false, nil, 0) }
                let r = await Self.ping(gateway)
                // Роутер может не отвечать на ping: тогда годится любой ответ по TCP, даже отказ.
                var alive = r.ms != nil
                if !alive { alive = await Self.all([80, 443, 53]) { Self.tcp(gateway, $0, refusedOk: true) }.contains(true) }
                return .gw(alive, r.ms, r.loss)
            }
            g.addTask {
                async let open = Self.all(p.hosts) { Self.tcp($0, 443, refusedOk: false) }
                async let pings = Self.all(p.hosts.prefix(3).map { $0 }) { h in Self.pingSync(h) }
                let ok = zip(p.hosts, await open).filter(\.1).map(\.0)
                let best = await pings.filter { $0.ms != nil }.min { ($0.loss, $0.ms!) < ($1.loss, $1.ms!) }
                return .net(ok, best?.ms, best?.loss)
            }
            g.addTask {
                async let own = Self.all(dns) { s in Self.dnsQuery(p.names, s) }
                async let pub = Self.all(p.hosts.prefix(2).map { $0 }) { s in Self.dnsQuery(p.names, s) }
                async let sys = Self.resolves(p.names)
                let mine = await own, open = await pub, system = await sys
                return .dns(zip(dns, mine).map { (ip: $0, ms: $1) }, p.dnsOverride == nil ? system : mine.contains { $0 != nil }, open.contains { $0 != nil })
            }
            g.addTask {
                async let plain = withTaskGroup(of: (Bool, String, Double?).self) { t in
                    for (u, want) in p.plain { t.addTask { await Self.plainCheck(u, want) } }
                    return await t.reduce(into: []) { $0.append($1) }
                }
                async let sys = p.site(direct: false), direct = p.site(direct: true)
                let r = await plain
                // Дату берём ближайшую к нашей: иногда страница приходит из кэша со старой датой.
                return .web(r.contains { $0.0 }, r.first { !$0.1.isEmpty }?.1 ?? "", await sys, await direct, r.compactMap(\.2).min { abs($0) < abs($1) })
            }
            for await part in g {
                switch part {
                case let .gw(a, m, l): f.gwDone = true; f.gwAlive = a; f.gwMs = m; f.gwLoss = l
                case let .net(o, m, l): f.netDone = true; f.netOk = o; f.netMs = m; f.netLoss = l
                case let .dns(d, r, p): f.dnsDone = true; f.dns = d; f.resolve = r; f.pub = p
                case let .web(c, p, s, d, k): f.webDone = true; f.clean = c; f.portal = p; f.sys = s; f.direct = d; f.skew = k
                }
                update(f)
            }
        }
        return f
    }

    // MARK: подключение

    private func link() async -> Inet.Facts {
        var f = Inet.Facts()
        let ports = await NetInfo.hardwarePorts(), route = await Self.route([]), out = await Self.route(["1.1.1.1"], host: true)
        let all = NetInfo.interfaces().filter { $0.isUp && $0.isRunning && !$0.isLoopback }
        #if os(macOS)
        let wlan = CWWiFiClient.shared().interface()
        #endif
        // Физические интерфейсы; VPN (utun, ppp, ipsec) и виртуальные сети (bridge, vmnet) не в счёт.
        var phys: [(NetInterface, String)] = []
        for i in all where i.name.hasPrefix("en") && !i.ipv4.isEmpty {
            let gw = route.interface == i.name ? route.gateway : await Self.route([], scope: i.name).gateway
            phys.append((i, gw.flatMap { Validator.isIPv4($0) ? $0 : nil } ?? ""))
        }
        let routed = all.first { $0.name == (out.interface ?? route.interface) }
        let pick = phys.first { !$0.1.isEmpty && $0.0.name == routed?.name } ?? phys.first { !$0.1.isEmpty } ?? routed.map { ($0, "") }
            ?? phys.first
        #if os(macOS)
        let found = pick ?? wlan.flatMap { w in w.wlanChannel() == nil ? nil : all.first { $0.name == w.interfaceName } }.map { ($0, "") }
        guard let (i, gw) = found else { f.wifiOff = wlan.map { !$0.powerOn() } ?? false; return f }
        f.wifi = i.name == wlan?.interfaceName
        #else
        guard let (i, gw) = pick else { return f }
        f.wifi = i.name == "en0"
        #endif
        f.link = true
        f.name = ports[i.name] ?? i.name
        f.ip = i.ipv4.first?.address ?? ""
        f.v6 = i.ipv6.contains { $0.hasPrefix("2") || $0.hasPrefix("3") }
        f.gateway = gw
        f.vpn = !gw.isEmpty && routed != nil && routed!.name != i.name && !routed!.name.hasPrefix("en")
        #if os(macOS)
        if f.wifi, let r = wlan?.rssiValue(), r < 0 { f.rssi = r }
        #endif
        f.proxy = proxyOverride.map { "\($0.0):\($0.1)" } ?? Self.proxy()
        return f
    }

    private static func route(_ to: [String], host: Bool = false, scope: String? = nil) async -> (gateway: String?, interface: String?) {
        let r = await Shell.run("/sbin/route", ["-n", "get"] + (scope.map { ["-ifscope", $0] } ?? []) + (host ? to : ["default"]), timeout: 3)
        var g: String?, i: String?
        for l in r.output.split(separator: "\n") {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("gateway:") { g = t.dropFirst(8).trimmingCharacters(in: .whitespaces) }
            if t.hasPrefix("interface:") { i = t.dropFirst(10).trimmingCharacters(in: .whitespaces) }
        }
        return (g, i)
    }

    private static func proxy() -> String {
        guard let d = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else { return "" }
        if (d["HTTPSEnable"] as? Int) == 1, let h = d["HTTPSProxy"] as? String { return "\(h):\(d["HTTPSPort"] as? Int ?? 0)" }
        if (d["SOCKSEnable"] as? Int) == 1, let h = d["SOCKSProxy"] as? String { return "\(h):\(d["SOCKSPort"] as? Int ?? 0)" }
        if (d["ProxyAutoConfigEnable"] as? Int) == 1 { return "автонастройка" }
        return ""
    }

    // MARK: проверки

    /// Блокирующая работа в отдельных потоках: пул async-задач она бы заняла целиком.
    private static func all<I, T>(_ items: [I], _ work: @escaping (I) -> T) async -> [T] {
        await withTaskGroup(of: (Int, T).self) { g in
            for (n, i) in items.enumerated() { g.addTask { (n, await thread { work(i) }) } }
            var r: [(Int, T)] = []; for await x in g { r.append(x) }
            return r.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
    private static func thread<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { k in Thread.detachNewThread { k.resume(returning: work()) } }
    }

    private static func ping(_ ip: String) async -> (ms: Double?, loss: Double) { await thread { pingSync(ip) } }

    /// 10 запросов; если первые 4 без ответа, дальше не ждём.
    private static func pingSync(_ ip: String) -> (ms: Double?, loss: Double) {
        guard let p = GatewayPinger(ip) else { return (nil, 100) }
        var ok: [Double] = [], n = 0
        while n < 10, !(n == 4 && ok.isEmpty) {
            if let m = p.ping(timeout: 0.8) { ok.append(m) }
            n += 1; usleep(120_000)
        }
        return ok.isEmpty ? (nil, 100) : (ok.sorted()[ok.count / 2], Double(n - ok.count) * 100 / Double(n))
    }

    private static func tcp(_ ip: String, _ port: Int, refusedOk: Bool) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0); guard fd >= 0 else { return false }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        var a = LanSocket.v4(inet_addr(ip), port)
        let r = LanSocket.with(&a) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        if r == 0 { return true }
        if errno == ECONNREFUSED { return refusedOk }
        guard errno == EINPROGRESS else { return false }
        var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&p, 1, 3000) > 0 else { return false }
        var e: Int32 = 0, n = socklen_t(4)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &n)
        return e == 0 || (refusedOk && e == ECONNREFUSED)
    }

    /// Время ответа сервера DNS в мс; две попытки по 2 с. Ошибка вместо адреса ответом не считается.
    private static func dnsQuery(_ names: [String], _ server: String) -> Double? {
        for name in names {
            let fd = socket(AF_INET, SOCK_DGRAM, 0); guard fd >= 0 else { return nil }
            defer { close(fd) }
            var a = LanSocket.v4(inet_addr(server), 53)
            guard LanSocket.with(&a, { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }) == 0 else { continue }
            let id = [UInt8.random(in: 0...255), UInt8.random(in: 0...255)]
            var q = id + [1, 0, 0, 1, 0, 0, 0, 0, 0, 0]
            for l in name.split(separator: ".") { q.append(UInt8(l.utf8.count)); q += Array(l.utf8) }
            q += [0, 0, 1, 0, 1]
            let t0 = LanSocket.now()
            guard send(fd, q, q.count, 0) == q.count else { continue }
            var buf = [UInt8](repeating: 0, count: 2048)
            while true {
                let left = 2000 - (LanSocket.now() - t0); guard left > 0 else { break }
                var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&p, 1, Int32(left) + 1) > 0 else { break }
                let n = recv(fd, &buf, buf.count, 0)
                if n < 0 { break }
                if n >= 12, buf[0] == id[0], buf[1] == id[1] {
                    if buf[3] & 15 == 0, buf[6] != 0 || buf[7] != 0 { return LanSocket.now() - t0 }
                    break
                }
            }
        }
        return nil
    }

    /// Находит ли имена сама система. getaddrinfo не прервать, поэтому ждём не дольше 5 секунд.
    private static func resolves(_ names: [String]) async -> Bool {
        final class Once: @unchecked Sendable {
            let l = NSLock(); var k: CheckedContinuation<Bool, Never>?, left: Int
            init(_ k: CheckedContinuation<Bool, Never>, _ n: Int) { self.k = k; left = n }
            func set(_ ok: Bool, final: Bool = false) {
                l.lock(); defer { l.unlock() }
                left -= 1
                if ok || final || left == 0 { k?.resume(returning: ok); k = nil }
            }
        }
        return await withCheckedContinuation { k in
            let o = Once(k, names.count)
            for n in names {
                Thread.detachNewThread {
                    var h = addrinfo(), r: UnsafeMutablePointer<addrinfo>?
                    h.ai_socktype = SOCK_STREAM
                    let ok = getaddrinfo(n, nil, &h, &r) == 0
                    if ok { freeaddrinfo(r) }
                    o.set(ok)
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { o.set(false, final: true) }
        }
    }

    /// (ответ ожидаемый, чья страница вместо него, на сколько секунд спешат часы)
    private static func plainCheck(_ url: String, _ want: String) async -> (Bool, String, Double?) {
        // curl: программе macOS разрешает только HTTPS, а страницу входа видно лишь по HTTP.
        let r = await Shell.run("/usr/bin/curl", ["-s", "-i", "-m", "6", "--max-filesize", "200000", "--noproxy", "*", url], timeout: 8)
        let t = r.output.replacingOccurrences(of: "\r\n", with: "\n")
        guard t.hasPrefix("HTTP/"), let code = t.split(separator: " ").dropFirst().first.flatMap({ Int($0.prefix(3)) }) else { return (false, "", nil) }
        let head = t.range(of: "\n\n").map { t[..<$0.lowerBound] } ?? t[...], body = t.dropFirst(head.count)
        func field(_ n: String) -> String? { head.split(separator: "\n").first { $0.lowercased().hasPrefix(n + ":") }.map { $0.dropFirst(n.count + 1).trimmingCharacters(in: .whitespaces) } }
        let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let skew = field("date").flatMap(df.date(from:)).map { Date().timeIntervalSince($0) }
        if want.isEmpty ? code == 204 : code == 200 && body.contains(want) { return (true, "", skew) }
        guard code < 400 || code == 511 else { return (false, "", skew) }
        return (false, field("location").flatMap { URL(string: $0)?.host } ?? URL(string: url)?.host.map { "с адресом \($0)" } ?? "входа", skew)
    }

    private func site(direct: Bool) async -> Inet.Site {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 6; c.timeoutIntervalForResource = 7; c.waitsForConnectivity = false
        if direct { c.connectionProxyDictionary = [:] }
        else if let (h, p) = proxyOverride { c.connectionProxyDictionary = ["HTTPSEnable": 1, "HTTPSProxy": h, "HTTPSPort": p] }
        let s = URLSession(configuration: c); defer { s.invalidateAndCancel() }
        return await withTaskGroup(of: Inet.Site.self) { g in
            for u in sites {
                g.addTask {
                    do { _ = try await s.data(from: URL(string: u)!); return .ok }
                    catch let e as URLError {
                        return [.serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot].contains(e.code) ? .cert : .fail
                    } catch { return .fail }
                }
            }
            var r = Inet.Site.fail
            for await x in g { if x == .ok { g.cancelAll(); return .ok }; if x == .cert { r = .cert } }
            return r
        }
    }
}
