import SwiftUI

// MARK: - Ответ dig целиком

struct DigRecord {
    let name: String
    let ttl: Int
    let type: String
    let data: String
}

struct DigResponse {
    var status: String?
    var flags: Set<String> = []
    var answer: [DigRecord] = []
    var authority: [DigRecord] = []
    var ms: Int?
    var raw = ""

    var responded: Bool { status != nil }

    static func parse(_ out: String) -> DigResponse {
        var r = DigResponse(raw: out)
        var section = ""
        for line in out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if let m = line.firstMatch(of: #/status: ([A-Z]+)/#) { r.status = String(m.1) }
            if let m = line.firstMatch(of: #/;; flags: ([a-z ]+);/#) {
                r.flags = Set(m.1.split(separator: " ").map(String.init))
            }
            if let m = line.firstMatch(of: #/Query time: (\d+) msec/#) { r.ms = Int(m.1) }
            if line.hasPrefix(";; ANSWER SECTION") { section = "answer"; continue }
            if line.hasPrefix(";; AUTHORITY SECTION") { section = "authority"; continue }
            if line.hasPrefix(";;") || line.trimmingCharacters(in: .whitespaces).isEmpty { section = ""; continue }
            guard !section.isEmpty, !line.hasPrefix(";") else { continue }
            let p = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard p.count >= 5, let ttl = Int(p[1]) else { continue }
            let rec = DigRecord(name: p[0].lowercased(), ttl: ttl, type: p[3], data: p[4...].joined(separator: " "))
            if section == "answer" { r.answer.append(rec) } else { r.authority.append(rec) }
        }
        return r
    }
}

enum ZoneDNS {
    static func ask(_ name: String, _ type: String, server: String? = nil, recurse: Bool = true, dnssec: Bool = false) async -> DigResponse {
        var args = [name, type, "+time=2", "+tries=1", recurse ? "+recurse" : "+norecurse"]
        if dnssec { args.append("+dnssec") }
        if let server { args.insert("@" + server, at: 0) }
        let r = await Shell.run("/usr/bin/dig", args)
        return DigResponse.parse(r.output)
    }

    /// Попытка передачи зоны: число полученных записей (0 — передача закрыта).
    static func axfr(_ zone: String, server: String) async -> Int {
        let r = await Shell.run("/usr/bin/dig", ["@" + server, zone, "AXFR", "+time=3", "+tries=1"])
        if let m = r.output.firstMatch(of: #/XFR size: (\d+) records/#), let n = Int(m.1) { return n }
        return 0
    }
}

// MARK: - Результаты

enum ZoneSection: String, CaseIterable {
    case delegation = "Делегирование"
    case servers = "Серверы имён"
    case soa = "SOA"
    case security = "Безопасность"

    var hint: String {
        switch self {
        case .delegation: "NS у регистратора и в зоне"
        case .servers: "Ответы каждого сервера"
        case .soa: "Серийный номер и таймеры"
        case .security: "AXFR, рекурсия, DNSSEC, CAA"
        }
    }
}

struct ZoneCheck: Identifiable {
    let id = UUID()
    let section: ZoneSection
    let level: CheckLevel
    let title: String
    var detail = ""
}

struct ZoneServer: Identifiable {
    var id: String { ns + ip }
    let ns: String
    let ip: String
    var responded = false
    var authoritative = false
    var status = ""
    var serial: UInt32?
    var ms: Int?
    var nsSet: Set<String> = []
    var axfr = 0
    var openRecursion = false
}

struct SOAData {
    let mname: String
    let rname: String
    let serial: UInt32
    let refresh: Int
    let retry: Int
    let expire: Int
    let minimum: Int

    init?(_ data: String) {
        let p = data.split(separator: " ").map(String.init)
        guard p.count >= 7, let s = UInt32(p[2]), let a = Int(p[3]), let b = Int(p[4]), let c = Int(p[5]), let d = Int(p[6]) else { return nil }
        mname = p[0].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        rname = p[1].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        serial = s; refresh = a; retry = b; expire = c; minimum = d
    }

    /// hostmaster.example.com → hostmaster@example.com (первая неэкранированная точка).
    var email: String {
        guard let i = rname.firstIndex(of: ".") else { return rname }
        return rname[..<i].replacingOccurrences(of: "\\", with: "") + "@" + rname[rname.index(after: i)...]
    }
}

enum ZoneFormat {
    /// 10000 → «2 ч 46 мин»: две старшие ненулевые единицы.
    static func duration(_ s: Int) -> String {
        let parts = [(s / 86400, "дн."), (s % 86400 / 3600, "ч"), (s % 3600 / 60, "мин"), (s % 60, "с")]
            .filter { $0.0 > 0 }.prefix(2).map { "\($0.0) \($0.1)" }
        return parts.isEmpty ? "0 с" : parts.joined(separator: " ")
    }

    static func trimDot(_ s: String) -> String { s.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
}

// MARK: - Модель

@MainActor
final class ZoneModel: ObservableObject {
    @Published var domain = "example.com"
    @Published var checks: [ZoneCheck] = []
    @Published var servers: [ZoneServer] = []
    @Published var running = false
    @Published var status: String?
    @Published var zone = ""
    private var task: Task<Void, Never>?

    func start() {
        var d = domain.trimmingCharacters(in: .whitespaces).lowercased()
        if let at = d.lastIndex(of: "@") { d = String(d[d.index(after: at)...]) }
        if d.hasPrefix("http://") || d.hasPrefix("https://"), let u = URL(string: d), let h = u.host { d = h }
        d = ZoneFormat.trimDot(d)
        guard let host = Validator.host(d), host.contains("."), !Validator.isIPv4(host), !Validator.isIPv6(host) else {
            status = "Введите домен, например example.com"
            return
        }
        task?.cancel()
        running = true
        checks = []
        servers = []
        zone = host
        status = "Проверяю зону \(host)…"
        let t0 = Date()
        task = Task {
            let (c, s) = await Self.run(host) { self.status = $0 }
            guard !Task.isCancelled else { return }
            checks = c
            servers = s
            status = "\(host): проверено за \(Date().timeIntervalSince(t0).fmt()) с"
            running = false
        }
    }

    func stop() {
        task?.cancel()
        running = false
        status = "Остановлено"
    }

    func level(_ s: ZoneSection) -> CheckLevel? {
        checks.filter { $0.section == s }.map(\.level).max()
    }

    // MARK: Проверки

    private static func run(_ zone: String, progress: @escaping @MainActor (String) -> Void) async -> ([ZoneCheck], [ZoneServer]) {
        var out: [ZoneCheck] = []

        // 1. NS зоны через обычный резолвер.
        let soaR = await ZoneDNS.ask(zone, "SOA")
        if soaR.status == "NXDOMAIN" {
            return ([ZoneCheck(section: .delegation, level: .fail, title: "Домен \(zone) не существует (NXDOMAIN)")], [])
        }
        let nsR = await ZoneDNS.ask(zone, "NS")
        let nsNames = nsR.answer.filter { $0.type == "NS" && ZoneFormat.trimDot($0.name) == zone }
            .map { ZoneFormat.trimDot($0.data) }.sorted()
        if nsNames.isEmpty {
            if !soaR.responded {
                return ([ZoneCheck(section: .delegation, level: .fail, title: "DNS-резолвер не отвечает", detail: "Проверьте подключение к интернету.")], [])
            }
            let apex = (soaR.authority + soaR.answer).first { $0.type == "SOA" }.map { ZoneFormat.trimDot($0.name) }
            if let apex, apex != zone {
                return ([ZoneCheck(section: .delegation, level: .info, title: "\(zone) — не отдельная зона, а имя внутри зоны \(apex)",
                                   detail: "Проверьте зону \(apex).")], [])
            }
            return ([ZoneCheck(section: .delegation, level: .fail, title: "У зоны нет NS-записей")], [])
        }

        // 2. Адреса серверов имён.
        progress("Ищу адреса \(nsNames.count) серверов имён…")
        var v4: [String: [String]] = [:], v6: [String: [String]] = [:]
        await withTaskGroup(of: (String, [String], [String]).self) { g in
            for ns in nsNames { g.addTask { (ns, await MailDNS.ipv4(ns), await MailDNS.ipv6(ns)) } }
            for await (ns, a, aaaa) in g { v4[ns] = a; v6[ns] = aaaa }
        }

        // 3. Делегирование у родительской зоны.
        progress("Спрашиваю родительскую зону…")
        var parent: String?
        var delegation: [String] = []
        var labels = zone.split(separator: ".").map(String.init)
        while labels.count > 1 {
            labels.removeFirst()
            let cand = labels.joined(separator: ".")
            let pns = await MailDNS.query(cand, "NS").map { ZoneFormat.trimDot($0) }
            guard !pns.isEmpty else { continue }
            parent = cand
            for p in pns.prefix(3) {
                guard let ip = await MailDNS.ipv4(p).first else { continue }
                let r = await ZoneDNS.ask(zone, "NS", server: ip, recurse: false)
                let set = (r.authority + r.answer).filter { $0.type == "NS" && ZoneFormat.trimDot($0.name) == zone }
                    .map { ZoneFormat.trimDot($0.data) }
                if !set.isEmpty { delegation = set.sorted(); break }
            }
            break
        }

        // 4. Каждый сервер имён по IPv4.
        progress("Опрашиваю серверы имён…")
        let probeName = zone.hasSuffix("example.com") ? "www.wikipedia.org" : "www.example.com"
        var servers: [ZoneServer] = []
        await withTaskGroup(of: ZoneServer.self) { g in
            for ns in nsNames {
                for ip in v4[ns] ?? [] {
                    g.addTask {
                        var s = ZoneServer(ns: ns, ip: ip)
                        let soa = await ZoneDNS.ask(zone, "SOA", server: ip, recurse: false)
                        s.responded = soa.responded
                        s.status = soa.status ?? "нет ответа"
                        s.ms = soa.ms
                        s.authoritative = soa.flags.contains("aa") && soa.status == "NOERROR"
                        s.serial = soa.answer.first { $0.type == "SOA" }.flatMap { SOAData($0.data)?.serial }
                        guard s.responded else { return s }
                        let nsr = await ZoneDNS.ask(zone, "NS", server: ip, recurse: false)
                        s.nsSet = Set(nsr.answer.filter { $0.type == "NS" }.map { ZoneFormat.trimDot($0.data) })
                        s.axfr = await ZoneDNS.axfr(zone, server: ip)
                        let rec = await ZoneDNS.ask(probeName, "A", server: ip, recurse: true)
                        s.openRecursion = rec.flags.contains("ra") && rec.status == "NOERROR" && rec.answer.contains { $0.type == "A" }
                        return s
                    }
                }
            }
            for await s in g { servers.append(s) }
        }
        servers.sort { ($0.ns, $0.ip) < ($1.ns, $1.ip) }

        // 5. DNSSEC и CAA через публичный проверяющий резолвер.
        progress("Проверяю DNSSEC и CAA…")
        async let dsQ = MailDNS.query(zone, "DS")
        async let keyQ = MailDNS.query(zone, "DNSKEY")
        async let caaQ = MailDNS.query(zone, "CAA")
        async let adQ = ZoneDNS.ask(zone, "SOA", server: "1.1.1.1", dnssec: true)
        let (ds, keys, caa, ad) = await (dsQ, keyQ, caaQ, adQ)

        // ---- Делегирование
        let allV4 = nsNames.flatMap { v4[$0] ?? [] }
        let detail = nsNames.map { ns in
            let a = (v4[ns] ?? []) + (v6[ns] ?? [])
            return a.isEmpty ? "\(ns) — адреса нет" : "\(ns)  \(a.joined(separator: ", "))"
        }.joined(separator: "\n")
        out.append(nsNames.count >= 2
            ? ZoneCheck(section: .delegation, level: .ok, title: "Серверов имён: \(nsNames.count)", detail: detail)
            : ZoneCheck(section: .delegation, level: .warn, title: "Только один сервер имён",
                        detail: detail + "\nПри его сбое домен перестанет открываться. Нужно не меньше двух."))
        let noAddr = nsNames.filter { (v4[$0] ?? []).isEmpty && (v6[$0] ?? []).isEmpty }
        if !noAddr.isEmpty {
            out.append(ZoneCheck(section: .delegation, level: .fail, title: "У серверов нет адреса: \(noAddr.joined(separator: ", "))",
                                 detail: "Имя сервера имён не разрешается в IP — через него зону не найти."))
        }
        if let parent {
            if delegation.isEmpty {
                out.append(ZoneCheck(section: .delegation, level: .info, title: "Не удалось получить делегирование из зоны \(parent)"))
            } else if Set(delegation) == Set(nsNames) {
                out.append(ZoneCheck(section: .delegation, level: .ok, title: "Делегирование в зоне \(parent) совпадает с NS зоны"))
            } else {
                let onlyParent = Set(delegation).subtracting(nsNames).sorted(), onlyZone = Set(nsNames).subtracting(delegation).sorted()
                var lines: [String] = []
                if !onlyParent.isEmpty { lines.append("Только у регистратора: " + onlyParent.joined(separator: ", ")) }
                if !onlyZone.isEmpty { lines.append("Только в зоне: " + onlyZone.joined(separator: ", ")) }
                out.append(ZoneCheck(section: .delegation, level: .warn, title: "NS у регистратора и в зоне различаются",
                                     detail: lines.joined(separator: "\n") + "\nИсправьте список NS у регистратора или в зоне, чтобы они совпадали."))
            }
        }
        let nets = Set(allV4.map { $0.split(separator: ".").prefix(3).joined(separator: ".") })
        if allV4.count >= 2 {
            out.append(nets.count >= 2
                ? ZoneCheck(section: .delegation, level: .ok, title: "Серверы в разных сетях: \(nets.count) подсетей /24")
                : ZoneCheck(section: .delegation, level: .warn, title: "Все серверы имён в одной сети /24",
                            detail: "Сбой этой сети отключит все серверы сразу. Лучше разнести их по разным сетям."))
        }
        let with6 = nsNames.filter { !(v6[$0] ?? []).isEmpty }.count
        out.append(with6 > 0
            ? ZoneCheck(section: .delegation, level: .ok, title: "IPv6: \(with6) из \(nsNames.count) серверов")
            : ZoneCheck(section: .delegation, level: .info, title: "У серверов имён нет IPv6-адресов"))

        // ---- Серверы имён
        if servers.isEmpty {
            out.append(ZoneCheck(section: .servers, level: .fail, title: "Нет серверов имён с IPv4-адресом для проверки"))
        }
        let silent = servers.filter { !$0.responded }
        if !silent.isEmpty {
            out.append(ZoneCheck(section: .servers, level: .fail, title: "Не отвечают: \(silent.count) из \(servers.count)",
                                 detail: silent.map { "\($0.ns) (\($0.ip))" }.joined(separator: "\n")))
        }
        let lame = servers.filter { $0.responded && !$0.authoritative }
        if !lame.isEmpty {
            out.append(ZoneCheck(section: .servers, level: .fail, title: "Не обслуживают зону (lame delegation): \(lame.count)",
                                 detail: lame.map { "\($0.ns) (\($0.ip)) — \($0.status)" }.joined(separator: "\n")
                                    + "\nСервер указан в NS, но не отвечает за зону авторитетно."))
        }
        let good = servers.filter(\.authoritative)
        if !good.isEmpty, lame.isEmpty, silent.isEmpty {
            out.append(ZoneCheck(section: .servers, level: .ok, title: "Все \(good.count) адресов серверов отвечают авторитетно"))
        }
        let serials = Set(good.compactMap(\.serial))
        if serials.count == 1, let s = serials.first {
            out.append(ZoneCheck(section: .servers, level: .ok, title: "Серийный номер SOA одинаковый на всех серверах: \(s)"))
        } else if serials.count > 1 {
            out.append(ZoneCheck(section: .servers, level: .warn, title: "Серийные номера SOA различаются",
                                 detail: good.map { "\($0.ns) (\($0.ip)): \($0.serial.map(String.init) ?? "—")" }.joined(separator: "\n")
                                    + "\nВторичные серверы не получили последние изменения зоны."))
        }
        let nsSets = Set(good.map { $0.nsSet.sorted().joined(separator: " ") }.filter { !$0.isEmpty })
        if nsSets.count > 1 || (nsSets.count == 1 && nsSets.first != nsNames.joined(separator: " ")) {
            out.append(ZoneCheck(section: .servers, level: .warn, title: "Серверы отдают разные списки NS",
                                 detail: good.map { "\($0.ns): \($0.nsSet.sorted().joined(separator: ", "))" }.joined(separator: "\n")))
        }
        let times = good.compactMap(\.ms)
        if let lo = times.min(), let hi = times.max() {
            out.append(hi > 400
                ? ZoneCheck(section: .servers, level: .warn, title: "Медленный ответ: до \(hi) мс",
                            detail: good.filter { ($0.ms ?? 0) > 400 }.map { "\($0.ns) (\($0.ip)): \($0.ms ?? 0) мс" }.joined(separator: "\n"))
                : ZoneCheck(section: .servers, level: .ok, title: "Время ответа: \(lo == hi ? "\(lo)" : "\(lo)–\(hi)") мс"))
        }

        // ---- SOA
        let soaRec = soaR.answer.first { $0.type == "SOA" }.flatMap { SOAData($0.data) }
        if let soa = soaRec {
            out.append(ZoneCheck(section: .soa, level: .info, title: "Первичный сервер: \(soa.mname)",
                                 detail: "Ответственный: \(soa.email)\nСерийный номер: \(soa.serial)"))
            if !nsNames.contains(soa.mname) {
                out.append(ZoneCheck(section: .soa, level: .info, title: "Первичный сервер из SOA не указан в NS",
                                     detail: "Так бывает при скрытом мастер-сервере; если это не так, проверьте поле MNAME."))
            }
            let str = String(soa.serial)
            let fmt = DateFormatter(); fmt.dateFormat = "yyyyMMdd"; fmt.locale = Locale(identifier: "en_US_POSIX")
            if str.count == 10, let d = fmt.date(from: String(str.prefix(8))), d < Date().addingTimeInterval(86400 * 2) {
                out.append(ZoneCheck(section: .soa, level: .ok, title: "Серийный номер в формате ГГГГММДДnn"))
            } else {
                out.append(ZoneCheck(section: .soa, level: .info, title: "Серийный номер не в формате даты",
                                     detail: "Это допустимо: важно только, чтобы номер рос при каждом изменении зоны."))
            }
            var issues: [String] = []
            if !(1200...86400).contains(soa.refresh) { issues.append("Refresh \(ZoneFormat.duration(soa.refresh)): рекомендуется от 20 мин до 1 дн.") }
            if soa.retry >= soa.refresh { issues.append("Retry \(ZoneFormat.duration(soa.retry)) должен быть меньше Refresh") }
            if soa.expire < 604800 { issues.append("Expire \(ZoneFormat.duration(soa.expire)): меньше недели — вторичные серверы быстро перестанут отвечать при сбое первичного") }
            if !(300...86400).contains(soa.minimum) { issues.append("Minimum (TTL отрицательных ответов) \(ZoneFormat.duration(soa.minimum)): рекомендуется от 5 мин до 1 дн.") }
            let values = "Refresh \(ZoneFormat.duration(soa.refresh)) · Retry \(ZoneFormat.duration(soa.retry)) · Expire \(ZoneFormat.duration(soa.expire)) · Minimum \(ZoneFormat.duration(soa.minimum))"
            out.append(issues.isEmpty
                ? ZoneCheck(section: .soa, level: .ok, title: "Таймеры SOA в рекомендуемых пределах", detail: values)
                : ZoneCheck(section: .soa, level: .warn, title: "Таймеры SOA вне рекомендаций", detail: values + "\n" + issues.joined(separator: "\n")))
        } else {
            out.append(ZoneCheck(section: .soa, level: .fail, title: "Не удалось получить запись SOA"))
        }

        // ---- Безопасность
        let open = servers.filter { $0.axfr > 0 }
        if !open.isEmpty {
            out.append(ZoneCheck(section: .security, level: .fail, title: "Передача зоны (AXFR) открыта",
                                 detail: open.map { "\($0.ns) (\($0.ip)): отдал \($0.axfr) записей" }.joined(separator: "\n")
                                    + "\nЛюбой может скачать все записи зоны, включая внутренние имена. Разрешите AXFR только вторичным серверам."))
        } else if !good.isEmpty {
            out.append(ZoneCheck(section: .security, level: .ok, title: "Передача зоны (AXFR) закрыта на всех серверах"))
        }
        let recursive = servers.filter(\.openRecursion)
        if !recursive.isEmpty {
            out.append(ZoneCheck(section: .security, level: .warn, title: "Открытая рекурсия на серверах имён",
                                 detail: recursive.map { "\($0.ns) (\($0.ip))" }.joined(separator: "\n")
                                    + "\nАвторитетный сервер отвечает на чужие запросы — его могут использовать для DDoS-атак с усилением."))
        } else if !good.isEmpty {
            out.append(ZoneCheck(section: .security, level: .ok, title: "Серверы не выполняют рекурсию для посторонних"))
        }
        let validated = ad.flags.contains("ad")
        if !ds.isEmpty {
            if validated {
                out.append(ZoneCheck(section: .security, level: .ok, title: "DNSSEC включён, подпись проверяется",
                                     detail: "DS у регистратора: \(ds.count) · ключей DNSKEY: \(keys.count)"))
            } else if ad.status == "SERVFAIL" {
                out.append(ZoneCheck(section: .security, level: .fail, title: "DNSSEC настроен с ошибкой: подпись не проходит проверку",
                                     detail: "Проверяющие резолверы (Cloudflare, Google) не откроют домен. Сверьте DS у регистратора с ключами зоны."))
            } else if !ad.responded {
                out.append(ZoneCheck(section: .security, level: .info, title: "DNSSEC: DS опубликована, проверить подпись не удалось",
                                     detail: "Резолвер 1.1.1.1 недоступен из этой сети."))
            } else {
                out.append(ZoneCheck(section: .security, level: .warn, title: "DNSSEC: DS опубликована, но подпись не подтверждена"))
            }
        } else if !keys.isEmpty {
            out.append(ZoneCheck(section: .security, level: .warn, title: "Зона подписана, но DS у регистратора нет",
                                 detail: "Ключи DNSKEY есть, но цепочка доверия не замкнута: добавьте DS-запись у регистратора."))
        } else {
            out.append(ZoneCheck(section: .security, level: .info, title: "Зона не подписана DNSSEC",
                                 detail: "DNSSEC защищает от подмены DNS-ответов. Включить его можно у DNS-хостинга и регистратора."))
        }
        let caaLines = caa.filter { $0.contains("issue") || $0.contains("iodef") }
        out.append(caaLines.isEmpty
            ? ZoneCheck(section: .security, level: .info, title: "CAA-записей нет",
                        detail: "Сертификат для домена может выпустить любой центр сертификации. CAA ограничивает их список.")
            : ZoneCheck(section: .security, level: .ok, title: "CAA: разрешённые центры сертификации", detail: caaLines.joined(separator: "\n")))

        return (out, servers)
    }

    // MARK: Отчёт

    var report: Report {
        guard !checks.isEmpty else { return Report() }
        var r = Report("Зона \(zone)")
        func tone(_ l: CheckLevel) -> RTone { switch l { case .ok: .good; case .info: .accent; case .warn: .warn; case .fail: .bad } }
        let fails = checks.filter { $0.level == .fail }.count, warns = checks.filter { $0.level == .warn }.count
        r.metrics([
            RMetric("Серверов имён", "\(Set(servers.map(\.ns)).count)"),
            RMetric("В порядке", "\(checks.filter { $0.level == .ok }.count)", .good),
            RMetric("Предупреждений", "\(warns)", warns > 0 ? .warn : .muted),
            RMetric("Ошибок", "\(fails)", fails > 0 ? .bad : .muted),
        ])
        if !servers.isEmpty {
            r.heading("Серверы имён")
            r.table(["Сервер", "IP", "Ответ", "Авторитетный", "Серийный", "AXFR"], servers.map { s in
                [RCell(s.ns), RCell(s.ip, mono: true),
                 s.responded ? RCell(s.ms.map { "\($0) мс" } ?? "—") : RCell("нет", .bad),
                 s.authoritative ? RCell("да", .good) : RCell(s.responded ? s.status : "—", .bad),
                 RCell(s.serial.map(String.init) ?? "—", mono: true),
                 s.axfr > 0 ? RCell("открыт", .bad) : RCell("закрыт", .good)]
            })
        }
        for s in ZoneSection.allCases {
            let items = checks.filter { $0.section == s }
            guard !items.isEmpty else { continue }
            r.heading(s.rawValue, s.hint)
            r.notes(items.map { (tone($0.level), $0.title + ($0.detail.isEmpty ? "" : "\n" + $0.detail)) })
        }
        return r
    }
}

// MARK: - Интерфейс

struct ZoneView: View {
    @ObservedObject var model: ZoneModel

    var body: some View {
        ToolPage(tool: .zone, subtitle: "Серверы имён, делегирование, SOA, передача зоны, DNSSEC и CAA", report: { model.report }) {
            HStack(spacing: 10) {
                TextField("Домен", text: $model.domain)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(minWidth: 260)
                    .onSubmit { if !model.running { model.start() } }
                RunButton(isRunning: model.running, startTitle: "Проверить", start: model.start, stop: model.stop)
                Spacer()
                if !model.checks.isEmpty { CopyButton(text: ReportExporter.text(title: Tool.zone.title, report: model.report)) }
            }
            HStack(spacing: 6) {
                if model.running { ProgressView().controlSize(.small) }
                if let s = model.status { Text(s).foregroundStyle(.secondary) }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                ForEach(ZoneSection.allCases, id: \.self) { s in
                    let level = model.level(s)
                    StatCard(title: "\(s.rawValue) · \(s.hint)", value: level?.word ?? "—",
                             color: level?.color ?? .secondary, icon: level?.icon)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !model.servers.isEmpty {
                        Card(title: "Серверы имён") {
                            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                                GridRow {
                                    ForEach(["Сервер", "IP", "Ответ", "Авторитетный", "Серийный", "AXFR"], id: \.self) {
                                        Text($0).font(.caption.bold()).foregroundStyle(.secondary)
                                    }
                                }
                                Divider()
                                ForEach(model.servers) { s in
                                    GridRow {
                                        Text(s.ns).lineLimit(1)
                                        Text(s.ip).font(.system(.body, design: .monospaced))
                                        Text(s.responded ? (s.ms.map { "\($0) мс" } ?? "—") : "нет")
                                            .foregroundStyle(s.responded ? Color.primary : Color.red)
                                        Text(s.authoritative ? "да" : (s.responded ? s.status : "—"))
                                            .foregroundStyle(s.authoritative ? Color.green : Color.red)
                                        Text(s.serial.map(String.init) ?? "—").font(.system(.body, design: .monospaced))
                                        Text(s.axfr > 0 ? "открыт" : "закрыт")
                                            .foregroundStyle(s.axfr > 0 ? Color.red : Color.green)
                                    }
                                }
                            }
                            .textSelection(.enabled)
                        }
                    }
                    ForEach(ZoneSection.allCases, id: \.self) { s in
                        let items = model.checks.filter { $0.section == s }
                        if !items.isEmpty {
                            Card(title: s.rawValue) {
                                ForEach(items) { ZoneCheckRow(check: $0) }
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct ZoneCheckRow: View {
    let check: ZoneCheck

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: check.level.icon).foregroundStyle(check.level.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(check.title)
                if !check.detail.isEmpty {
                    Text(check.detail)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}
