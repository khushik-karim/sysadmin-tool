import Foundation

/// Срок регистрации домена: официальный RDAP реестра, а если его нет — Whois.
enum DomainExpiry {
    struct Info: Codable, Equatable {
        var until: Date?
        var error: String?
        var checked = Date()
        var daysLeft: Int? { until.map { Int(floor($0.timeIntervalSinceNow / 86400)) } }
        /// Реестры ограничивают частоту запросов: срок спрашиваем раз в сутки, после ошибки — через 6 часов.
        var stale: Bool { abs(checked.timeIntervalSinceNow) > (error == nil ? 86400 : 6 * 3600) }
    }

    static let missing = "домен не зарегистрирован"

    /// Зоны второго уровня, в которых домены регистрируют на третьем: example.co.uk, example.com.tj.
    private static let second: Set<String> = ["co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go", "gob", "mil", "nom", "ltd", "plc", "sch", "msk", "spb"]
    private static let local: Set<String> = ["local", "lan", "internal", "home", "corp", "localdomain", "localhost", "test", "example", "invalid", "arpa"]

    /// mail.example.com → example.com; nil — адрес или имя внутри своей сети.
    static func registered(_ host: String) -> String? {
        let h = host.hasSuffix(".") ? String(host.dropLast()) : host
        guard !Validator.isIPv4(h), !h.contains(":"), let ascii = URL(string: "https://\(h)")?.host?.lowercased() else { return nil }
        let p = ascii.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard p.count > 1, !p.contains(""), let tld = p.last, !local.contains(tld), !tld.allSatisfy(\.isNumber),
              ascii.range(of: "^[a-z0-9.-]+$", options: .regularExpression) != nil else { return nil }
        let n = tld.count == 2 && second.contains(p[p.count - 2]) ? 3 : 2
        let d = p.suffix(n).joined(separator: ".")
        return p.count >= n && !d.hasPrefix("-") ? d : nil
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        return URLSession(configuration: c)
    }()

    private actor Registry {
        private var servers: [String: String]?
        /// Адреса RDAP по зонам из официального списка IANA.
        func server(_ tld: String) async -> String? {
            if servers == nil, let (d, _) = try? await DomainExpiry.session.data(from: URL(string: "https://data.iana.org/rdap/dns.json")!) { servers = DomainExpiry.bootstrap(d) }
            return servers?[tld]
        }
    }
    private static let registry = Registry()

    static func bootstrap(_ d: Data) -> [String: String]? {
        guard let list = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["services"] as? [[[String]]] else { return nil }
        var out: [String: String] = [:]
        for s in list where s.count == 2 { if let u = s[1].first(where: { $0.hasPrefix("https://") }) { for t in s[0] { out[t] = u.hasSuffix("/") ? u : u + "/" } } }
        return out
    }

    static func fetch(_ domain: String) async -> Info {
        let tld = String(domain.split(separator: ".").last ?? "")
        if let base = await registry.server(tld), let u = URL(string: "\(base)domain/\(domain)") {
            var r = URLRequest(url: u)
            r.setValue("application/rdap+json", forHTTPHeaderField: "Accept")
            r.setValue("SysAdminTool", forHTTPHeaderField: "User-Agent")
            if let (d, resp) = try? await session.data(for: r), let code = (resp as? HTTPURLResponse)?.statusCode {
                if code == 404 { return Info(error: missing) }
                if code == 200, let t = rdap(d) { return Info(until: t) }
            }
        }
        let text = await Shell.run("/usr/bin/whois", [domain], timeout: 20).output
        if let t = whois(text) { return Info(until: t) }
        // Ответ есть, а срока нет: так отвечают, например, .de и .tj.
        return Info(error: text.count > 200 ? "реестр .\(tld) не сообщает срок" : "реестр .\(tld) не ответил")
    }

    static func rdap(_ d: Data) -> Date? {
        let e = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["events"] as? [[String: Any]] ?? []
        return (e.first { $0["eventAction"] as? String == "expiration" }?["eventDate"] as? String).flatMap(date)
    }

    private static let line = try! NSRegularExpression(pattern: "^[ \\t]*(?:Registry Expiry Date|Registrar Registration Expiration Date|paid-till|Expiry Date|Expiration Date|Expiration Time|Expire Date|Expires On|Expires|Expire|Renewal Date|Valid Until)[ \\t]*\\.*[ \\t]*:[ \\t]*(\\S.*)$", options: [.anchorsMatchLines, .caseInsensitive])

    static func whois(_ text: String) -> Date? {
        let t = text.replacingOccurrences(of: "\r", with: "")
        for m in line.matches(in: t, range: NSRange(t.startIndex..., in: t)) { if let r = Range(m.range(at: 1), in: t), let d = date(String(t[r])) { return d } }
        return nil
    }

    /// Дата в начале строки: 2027-08-13…, 2027.08.13, 20270813, 13.08.2027, 13-Aug-2027. Время отбрасываем: счёт идёт в днях.
    static func date(_ s: String) -> Date? {
        func g(_ p: String) -> [String]? {
            guard let m = try? NSRegularExpression(pattern: "^" + p, options: .caseInsensitive).firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
            return (1..<m.numberOfRanges).compactMap { Range(m.range(at: $0), in: s).map { String(s[$0]) } }
        }
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        var ymd: [Int]?
        if let p = g("(\\d{4})[-./]?(\\d{2})[-./]?(\\d{2})(?!\\d)") { ymd = p.compactMap { Int($0) } }
        else if let p = g("(\\d{1,2})[-./](\\d{1,2})[-./](\\d{4})") { ymd = p.reversed().compactMap { Int($0) } }
        else if let p = g("(\\d{1,2})[- ]([a-z]{3})[a-z]*[- ](\\d{4})"), let m = months.firstIndex(of: p[1].lowercased()) { ymd = [Int(p[2])!, m + 1, Int(p[0])!] }
        guard let v = ymd, v.count == 3, (1990...2200).contains(v[0]), (1...12).contains(v[1]), (1...31).contains(v[2]) else { return nil }
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        return c.date(from: DateComponents(year: v[0], month: v[1], day: v[2]))
    }
}
