import Foundation

/// Резервная копия настроек: один файл JSON для macOS, Windows и Android.
/// Токен Telegram, журнал падений и история проверок в файл не попадают.
struct Backup {
    struct Device: Equatable {
        /// Нижний регистр через двоеточие; пусто — MAC неизвестен (Android его не показывает).
        var mac = "", ip = "", name = ""
        var label: String?, note: String?, kind: DeviceKind?
        var first = Date(), last = Date()
    }

    struct Wake: Equatable { var name: String, mac: String, target: String, port: Int }

    struct Settings: Equatable {
        var interval: Int?, notify: Bool?, quiet: Bool?, quietFrom: Int?, quietTo: Int?, certsNotify: Bool?
        var isEmpty: Bool { self == Settings() }
    }

    /// Агент «Скорости LAN»; code — только если пользователь попросил сохранить коды.
    struct Agent: Equatable { var host: String, name: String, auto: Bool, code: String? }

    struct BadFile: LocalizedError { let errorDescription: String? }

    var nodes: [MonitorList.Row] = []
    var devices: [Device] = []
    var certs: [CertTarget] = []
    var wake: [Wake] = []
    var settings = Settings()
    /// Правила уведомлений групп; пустое имя — общее.
    var rules: [String: AlertRule] = [:]
    var plan: [IPPlan.Entry] = []
    var pools: [IPPlan.Pool] = []
    var agents: [Agent] = []

    // Заполняется при чтении
    var nodeErrors: [String] = []
    var skipped = 0
    var created: Date?
    var source = ""

    var isEmpty: Bool { nodes.isEmpty && devices.isEmpty && certs.isEmpty && wake.isEmpty && settings.isEmpty && rules.isEmpty && plan.isEmpty && pools.isEmpty && agents.isEmpty }

    static let format = "sysadmin-tool-backup"
    static let version = 1
    static let maxBytes = 10_000_000
    static let maxItems = 10_000
    static let intervals = [10, 30, 60, 300]

    static let notBackup = BadFile(errorDescription: "Это не файл резервной копии SysAdmin Tool.")
    static let tooBig = BadFile(errorDescription: "Файл слишком большой для резервной копии.")
    static let tooNew = BadFile(errorDescription: "Файл сделан в более новой версии программы. Обновите SysAdmin Tool и повторите.")

    // MARK: Запись

    func write(source: String, now: Date = Date()) throws -> Data {
        func item(_ pairs: [(String, Any?)]) -> [String: Any] {
            pairs.reduce(into: [:]) { d, p in if let v = p.1, (v as? String) != "" { d[p.0] = v } }
        }
        let s = settings
        let root: [String: Any] = [
            "format": Self.format, "version": Self.version, "source": source, "created": Int(now.timeIntervalSince1970),
            "nodes": nodes.prefix(Self.maxItems).map { r in
                item([("kind", Self.name(r.kind)), ("address", r.address), ("port", r.port > 0 ? r.port : nil), ("comment", r.comment),
                      ("group", r.group), ("parent", r.parent), ("paused", r.paused ? true : nil), ("rule", r.rule?.json)])
            },
            "devices": devices.sorted { $0.last > $1.last }.prefix(Self.maxItems).map { d in
                item([("mac", d.mac), ("ip", d.ip), ("name", d.name), ("label", d.label), ("note", d.note), ("kind", d.kind?.rawValue),
                      ("first", Int(d.first.timeIntervalSince1970)), ("last", Int(d.last.timeIntervalSince1970))])
            },
            "certs": certs.prefix(Self.maxItems).map { ["host": $0.host, "port": Int($0.port)] as [String: Any] },
            "wol": wake.prefix(Self.maxItems).map { ["name": $0.name, "mac": $0.mac, "target": $0.target, "port": $0.port] as [String: Any] },
            "settings": item([("interval", s.interval), ("notify", s.notify), ("quiet", s.quiet), ("quietFrom", s.quietFrom),
                              ("quietTo", s.quietTo), ("certsNotify", s.certsNotify)]),
            "rules": rules.sorted { $0.key < $1.key }.map { ["group": $0.key, "rule": $0.value.json] as [String: Any] },
            "ipplan": plan.sorted { ($0.last ?? .distantFuture) > ($1.last ?? .distantFuture) }.prefix(Self.maxItems).map { e in
                item([("ip", e.ip), ("reserved", e.reserved ? true : nil), ("name", e.name), ("note", e.note), ("owner", e.owner), ("mac", e.mac), ("host", e.host),
                      ("last", e.last.map { Int($0.timeIntervalSince1970) })])
            },
            "dhcp": pools.map { ["subnet": $0.subnet, "from": $0.from, "to": $0.to] },
            "agents": agents.map { a in item([("host", a.host), ("name", a.name), ("auto", a.auto), ("code", a.code)]) },
        ]
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    private static func name(_ k: MonitorTarget.Kind) -> String {
        switch k { case .ping: "ping"; case .tcp: "tcp"; case .http: "http" }
    }

    // MARK: Чтение

    /// Файл могли поправить руками или повредить: каждую запись проверяем, негодные пропускаем.
    static func read(_ data: Data) throws -> Backup {
        guard data.count <= maxBytes else { throw tooBig }
        let body = data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
        guard let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              str(root, "format") == format, let v = int(root, "version"), v >= 1 else { throw notBackup }
        guard v <= version else { throw tooNew }

        var b = Backup()
        b.source = line(str(root, "source"), 60) ?? ""
        b.created = date(root, "created")

        func items(_ key: String) -> [[String: Any]] {
            guard let list = root[key] as? [Any] else { return [] }
            let good = list.prefix(maxItems).compactMap { $0 as? [String: Any] }
            b.skipped += list.count - good.count
            return good
        }

        for o in items("nodes") {
            let address = (str(o, "address") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let kinds: [String: MonitorTarget.Kind] = ["ping": .ping, "tcp": .tcp, "http": .http]
            guard let kind = kinds[str(o, "kind") ?? ""] else { b.nodeErrors.append("\(address.prefix(60)): неизвестный тип"); continue }
            let port = kind == .tcp ? int(o, "port") ?? 0 : 0
            guard address.count <= 2000 else { b.nodeErrors.append("\(address.prefix(60))…: слишком длинный адрес"); continue }
            if let p = MonitorModel.problem(kind, address, port) { b.nodeErrors.append("\(address.prefix(60)): \(p)"); continue }
            b.nodes.append(.init(kind: kind, address: kind == .http ? address : Validator.host(address) ?? address, port: port, comment: line(str(o, "comment"), 200),
                                 group: line(str(o, "group"), 60), parent: line(str(o, "parent"), 2100), paused: bool(o, "paused") ?? false, rule: rule(o["rule"])))
        }

        var seen = Set<String>()
        for o in items("devices") {
            let mac = Self.mac(str(o, "mac")), ip = Self.ip(str(o, "ip"))
            guard mac != nil || ip != nil else { b.skipped += 1; continue }
            guard seen.insert(mac ?? ip!).inserted else { continue }
            let last = date(o, "last") ?? Date()
            b.devices.append(.init(mac: mac ?? "", ip: ip ?? "", name: line(str(o, "name"), 200) ?? "", label: line(str(o, "label"), 80),
                                   note: text(str(o, "note"), 500), kind: str(o, "kind").flatMap(DeviceKind.init(rawValue:)),
                                   first: min(date(o, "first") ?? last, last), last: last))
        }

        for o in items("certs") {
            guard let h = Validator.host((str(o, "host") ?? "").lowercased()), !h.isEmpty, let p = port(o, 443) else { b.skipped += 1; continue }
            let t = CertTarget(host: h, port: UInt16(p))
            if !b.certs.contains(t) { b.certs.append(t) }
        }

        seen = []
        for o in items("wol") {
            guard let mac = Self.mac(str(o, "mac")), let target = Validator.host(str(o, "target") ?? "255.255.255.255"), !target.isEmpty,
                  let p = port(o, 9) else { b.skipped += 1; continue }
            if seen.insert(mac).inserted { b.wake.append(.init(name: line(str(o, "name"), 200) ?? mac, mac: mac, target: target, port: p)) }
        }

        if let o = root["settings"] as? [String: Any] {
            func minute(_ k: String) -> Int? { int(o, k).flatMap { (0..<1440).contains($0) ? $0 : nil } }
            b.settings = Settings(interval: int(o, "interval").flatMap { intervals.contains($0) ? $0 : nil }, notify: bool(o, "notify"),
                                  quiet: bool(o, "quiet"), quietFrom: minute("quietFrom"), quietTo: minute("quietTo"), certsNotify: bool(o, "certsNotify"))
        }

        for o in items("rules") {
            guard let r = rule(o["rule"]) else { b.skipped += 1; continue }
            b.rules[line(str(o, "group"), 60) ?? ""] = r
        }

        seen = []
        for o in items("ipplan") {
            // 010.0.0.8 — тот же адрес, что 10.0.0.8, но под другим именем в списке; такие строки не берём.
            guard let ip = str(o, "ip"), Validator.isIPv4(ip), !ip.split(separator: ".").contains(where: { $0.count > 1 && $0.hasPrefix("0") }) else { b.skipped += 1; continue }
            guard seen.insert(ip).inserted else { continue }
            let e = IPPlan.Entry(ip: ip, reserved: bool(o, "reserved") ?? false, name: line(str(o, "name"), 80), note: text(str(o, "note"), 500),
                                 owner: Self.mac(str(o, "owner")), mac: Self.mac(str(o, "mac")), host: line(str(o, "host"), 200), last: date(o, "last"))
            if e.isEmpty { b.skipped += 1 } else { b.plan.append(e) }
        }

        for o in items("dhcp") {
            guard let r = IPPlan.parse(str(o, "subnet") ?? ""), let f = str(o, "from"), let t = str(o, "to"), let x = IPv4Calc.parse(f), let y = IPv4Calc.parse(t),
                  x <= y, x > r.network, y < r.network | ~r.mask else { b.skipped += 1; continue }
            b.pools.removeAll { $0.subnet == IPPlan.key(r) }
            b.pools.append(.init(subnet: IPPlan.key(r), from: f, to: t))
        }

        seen = []
        for o in items("agents") {
            let host = (str(o, "host") ?? "").trimmingCharacters(in: .whitespaces)
            guard host.count <= 300, LanSpeedModel.split(host) != nil else { b.skipped += 1; continue }
            let code = str(o, "code").map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { LanCode.clean($0).count >= LanCode.minimum && $0.count <= 100 ? $0 : nil }
            if seen.insert(host).inserted { b.agents.append(.init(host: host, name: LanSpeed.clean(str(o, "name") ?? ""), auto: bool(o, "auto") ?? true, code: code)) }
        }
        return b
    }

    /// Негодные значения заменяются обычными.
    private static func rule(_ any: Any?) -> AlertRule? {
        guard let o = any as? [String: Any] else { return nil }
        var r = AlertRule()
        if let v = int(o, "fails"), (1...100).contains(v) { r.fails = v }
        if let v = int(o, "slow"), (1...AlertRule.maxSlow).contains(v) { r.slow = v }
        if let f = int(o, "from"), let t = int(o, "to"), (0..<1440).contains(f), (0..<1440).contains(t), f != t { r.from = f; r.to = t }
        r.weekdays = bool(o, "weekdays") ?? false
        r.always = bool(o, "always") ?? false
        r.channel = str(o, "channel").flatMap(AlertRule.Channel.init(rawValue:)) ?? .all
        return r
    }

    private static func str(_ o: [String: Any], _ k: String) -> String? { o[k] as? String }
    private static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }
    private static func bool(_ o: [String: Any], _ k: String) -> Bool? { (o[k] as? NSNumber).flatMap { isBool($0) ? $0.boolValue : nil } }
    private static func number(_ o: [String: Any], _ k: String) -> Double? { (o[k] as? NSNumber).flatMap { isBool($0) ? nil : $0.doubleValue } }
    private static func int(_ o: [String: Any], _ k: String) -> Int? {
        number(o, k).flatMap { abs($0) < 1e9 && $0 == $0.rounded() ? Int($0) : nil }
    }
    private static func port(_ o: [String: Any], _ def: Int) -> Int? {
        guard o["port"] != nil else { return def }
        return int(o, "port").flatMap { (1...65535).contains($0) ? $0 : nil }
    }
    /// Секунды с 1970 года; даты из будущего и до 2000 года отбрасываем.
    private static func date(_ o: [String: Any], _ k: String) -> Date? {
        number(o, k).flatMap { $0 >= 946_684_800 && $0 <= Date().timeIntervalSince1970 + 86400 ? Date(timeIntervalSince1970: $0) : nil }
    }

    static func mac(_ s: String?) -> String? {
        let p = (s ?? "").lowercased().replacingOccurrences(of: "-", with: ":").split(separator: ":", omittingEmptySubsequences: false)
        guard p.count == 6, p.allSatisfy({ (1...2).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isHexDigit } }) else { return nil }
        let m = p.map { $0.count == 1 ? "0" + $0 : String($0) }.joined(separator: ":")
        return m == "00:00:00:00:00:00" ? nil : m
    }
    private static func ip(_ s: String?) -> String? { s.flatMap { Validator.isIPv4($0) || Validator.isIPv6($0) ? $0 : nil } }

    private static func line(_ s: String?, _ max: Int) -> String? {
        text(s?.split(whereSeparator: \.isWhitespace).joined(separator: " "), max)
    }
    /// Заметка может быть в несколько строк.
    private static func text(_ s: String?, _ max: Int) -> String? {
        let t = String((s ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(max)).trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// «Добавлено: 3, обновлено: 1, без изменений: 5».
    static func summary(_ added: Int, _ updated: Int, _ same: Int, noMac: Int = 0) -> String {
        var s = ["Добавлено: \(added)"]
        if updated > 0 { s.append("обновлено: \(updated)") }
        if same > 0 { s.append("без изменений: \(same)") }
        if noMac > 0 { s.append("пропущено без MAC-адреса: \(noMac)") }
        return s.joined(separator: ", ")
    }
}
