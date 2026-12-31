import Foundation

/// План адресов: кто на каком IP отвечал, какие адреса закреплены и какие свободны.
/// Записи хранятся по IP, поэтому план работает и на iPhone, где MAC-адреса не видны.
@MainActor
final class IPPlan: ObservableObject {
    static let shared = IPPlan()

    struct Entry: Codable, Equatable, Identifiable {
        var id: String { ip }
        var ip: String
        /// Адрес закреплён: его не предлагаем как свободный.
        var reserved = false
        var name: String?, note: String?
        /// MAC устройства, за которым закреплён адрес.
        var owner: String?
        /// Кто отвечал последним и когда.
        var mac: String?, host: String?, last: Date?
        var isEmpty: Bool { !reserved && name == nil && note == nil && owner == nil && last == nil }
    }

    /// Диапазон, который раздаёт DHCP-сервер.
    struct Pool: Codable, Equatable { var subnet: String, from: String, to: String }

    enum State: String, CaseIterable {
        case online = "в сети", offline = "сейчас не в сети", stale = "давно не отвечал", reserved = "в резерве", free = "свободен", service = "служебный"
        var busy: Bool { self == .online || self == .offline || self == .stale }
    }

    enum Filter: String, CaseIterable, Identifiable {
        case all = "Все", busy = "Заняты", free = "Свободны", reserved = "Резерв", stale = "Давно молчат"
        var id: String { rawValue }
    }

    nonisolated static let staleDays = 30.0
    static let maxEntries = 5000

    @Published private(set) var entries: [String: Entry]
    @Published private(set) var pools: [Pool]
    @Published var subnet: String { didSet { UserDefaults.standard.set(subnet, forKey: "ipplan.subnet") } }
    @Published var filter = Filter.all

    private init() {
        entries = Store.load("ipplan.entries", as: [String: Entry].self) ?? [:]
        pools = Store.load("ipplan.pools", as: [Pool].self) ?? []
        subnet = UserDefaults.standard.string(forKey: "ipplan.subnet") ?? ""
    }

    private func store() { Store.save("ipplan.entries", entries) }

    // MARK: Подсеть

    nonisolated static func parse(_ s: String) -> IPv4Result? {
        let p = s.trimmingCharacters(in: .whitespaces).split(separator: "/")
        guard p.count == 2, let ip = IPv4Calc.parse(String(p[0])), let n = Int(p[1]), (22...30).contains(n) else { return nil }
        return IPv4Result(address: ip, prefix: n)
    }

    nonisolated static func key(_ r: IPv4Result) -> String { "\(IPv4Calc.str(r.network))/\(r.prefix)" }

    /// Все адреса подсети, включая служебные.
    nonisolated static func addresses(_ r: IPv4Result) -> [UInt32] { Array(r.network...(r.network | ~r.mask)) }

    // MARK: Состояние

    nonisolated static func state(_ a: UInt32, _ r: IPv4Result, _ e: Entry?, live: Bool, now: Date = Date()) -> State {
        if a == r.network || a == r.network | ~r.mask { return .service }
        if live { return .online }
        if let t = e?.last { return now.timeIntervalSince(t) > staleDays * 86400 ? .stale : .offline }
        return e?.reserved == true ? .reserved : .free
    }

    /// Закреплён за одним устройством, а отвечает другое.
    nonisolated static func conflict(_ e: Entry?) -> Bool {
        guard let e, let o = e.owner, let m = e.mac else { return false }
        return o != m
    }

    nonisolated static func passes(_ f: Filter, _ s: State, _ e: Entry?) -> Bool {
        switch f {
        case .all: true
        case .busy: s.busy
        case .free: s == .free
        case .reserved: e?.reserved == true
        case .stale: s == .stale
        }
    }

    func pool(_ r: IPv4Result) -> ClosedRange<UInt32>? {
        guard let p = pools.first(where: { $0.subnet == Self.key(r) }), let a = IPv4Calc.parse(p.from), let b = IPv4Calc.parse(p.to), a <= b else { return nil }
        return a...b
    }

    /// Текст ошибки или nil. Пустые поля убирают диапазон.
    func setPool(_ r: IPv4Result, _ from: String, _ to: String) -> String? {
        let f = from.trimmingCharacters(in: .whitespaces), t = to.trimmingCharacters(in: .whitespaces), k = Self.key(r)
        var list = pools.filter { $0.subnet != k }
        if !f.isEmpty || !t.isEmpty {
            guard let a = IPv4Calc.parse(f), let b = IPv4Calc.parse(t), a <= b, a > r.network, b < r.network | ~r.mask else {
                return "Укажите первый и последний адрес DHCP из подсети \(k)"
            }
            list.append(Pool(subnet: k, from: f, to: t))
        }
        if list != pools { pools = list; Store.save("ipplan.pools", pools) }
        return nil
    }

    struct Row: Identifiable {
        var id: UInt32 { address }
        let address: UInt32, state: State, entry: Entry?, name: String, dhcp: Bool
        var ip: String { IPv4Calc.str(address) }
        var reserved: Bool { entry?.reserved == true }
        var conflict: Bool { IPPlan.conflict(entry) }
    }

    func rows(_ r: IPv4Result, live: Set<String>, label: (String) -> String?) -> [Row] {
        let dhcp = pool(r), now = Date()
        return Self.addresses(r).map { a in
            let ip = IPv4Calc.str(a), e = entries[ip]
            return Row(address: a, state: Self.state(a, r, e, live: live.contains(ip), now: now), entry: e,
                       name: e?.name ?? e?.mac.flatMap(label) ?? e?.host ?? "", dhcp: dhcp?.contains(a) ?? false)
        }
    }

    /// Первый свободный адрес вне диапазона DHCP: его роутер никому не выдаст.
    nonisolated static func firstFree(_ rows: [Row]) -> Row? { rows.first { $0.state == .free && !$0.dhcp } }

    /// Свободные адреса подряд: «192.168.1.5 – 192.168.1.19».
    nonisolated static func freeRanges(_ rows: [Row]) -> [(text: String, count: Int)] {
        var out: [(UInt32, UInt32)] = []
        for r in rows where r.state == .free && !r.dhcp {
            if let l = out.last, l.1 + 1 == r.address { out[out.count - 1].1 = r.address } else { out.append((r.address, r.address)) }
        }
        return out.map { ($0.0 == $0.1 ? IPv4Calc.str($0.0) : "\(IPv4Calc.str($0.0)) – \(IPv4Calc.str($0.1))", Int($0.1 - $0.0) + 1) }
    }

    // MARK: Изменения

    struct Seen { var ip: String, mac: String, host: String }

    /// Ответившие адреса после сканирования LAN.
    func observe(_ list: [Seen]) {
        guard !list.isEmpty else { return }
        let now = Date()
        for s in list where IPv4Calc.parse(s.ip) != nil {
            var e = entries[s.ip] ?? Entry(ip: s.ip)
            let mac = Backup.mac(s.mac)
            // Адрес перешёл к другому устройству: старое имя из сети к нему не относится.
            if let mac, mac != e.mac { e.host = nil }
            if let mac { e.mac = mac }
            if !s.host.isEmpty { e.host = String(s.host.prefix(200)) }
            e.last = now
            entries[s.ip] = e
        }
        if entries.count > Self.maxEntries {
            let old = entries.values.filter { !$0.reserved && $0.name == nil && $0.note == nil }.sorted { ($0.last ?? .distantPast) < ($1.last ?? .distantPast) }
            for e in old.prefix(entries.count - Self.maxEntries) { entries[e.ip] = nil }
        }
        store()
    }

    /// Текст ошибки или nil.
    func save(_ ip: String, reserved: Bool, name: String, note: String, owner: String) -> String? {
        let o = owner.trimmingCharacters(in: .whitespaces)
        let mac = Backup.mac(o)
        if !o.isEmpty, mac == nil { return "MAC-адрес выглядит так: aa:bb:cc:dd:ee:ff" }
        var e = entries[ip] ?? Entry(ip: ip)
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines), t = note.trimmingCharacters(in: .whitespacesAndNewlines)
        e.reserved = reserved
        e.name = n.isEmpty ? nil : String(n.prefix(80))
        e.note = t.isEmpty ? nil : String(t.prefix(500))
        e.owner = reserved ? mac : nil
        entries[ip] = e.isEmpty ? nil : e
        store()
        return nil
    }

    /// Забыть всё об адресе: он снова свободен, пока кто-нибудь не ответит.
    func forget(_ ip: String) { entries[ip] = nil; store() }

    // MARK: Резервная копия

    func merge(_ list: [Entry], _ dhcp: [Pool]) -> String {
        var added = 0, updated = 0, same = 0
        for n in list {
            guard var e = entries[n.ip] else { entries[n.ip] = n; added += 1; continue }
            let was = e
            if n.reserved { e.reserved = true }
            e.name = n.name ?? e.name; e.note = n.note ?? e.note; e.owner = n.owner ?? e.owner
            if let t = n.last, t > e.last ?? .distantPast { e.last = t; e.mac = n.mac ?? e.mac; e.host = n.host ?? e.host }
            if e == was { same += 1 } else { entries[n.ip] = e; updated += 1 }
        }
        store()
        for p in dhcp { pools.removeAll { $0.subnet == p.subnet }; pools.append(p) }
        if !dhcp.isEmpty { Store.save("ipplan.pools", pools) }
        return Backup.summary(added, updated, same)
    }

    // MARK: Отчёт

    func report(_ r: IPv4Result, _ rows: [Row]) -> Report {
        var out = Report("Подсеть \(Self.key(r))")
        let count = { (f: (Row) -> Bool) in rows.filter(f).count }
        out.metrics([
            RMetric("Заняты", "\(count { $0.state.busy })"), RMetric("Свободны", "\(count { $0.state == .free })", .good),
            RMetric("В резерве", "\(count(\.reserved))"), RMetric("Давно молчат", "\(count { $0.state == .stale })", count { $0.state == .stale } > 0 ? .warn : .muted),
        ])
        if let p = pool(r) { out.text("Диапазон DHCP: \(IPv4Calc.str(p.lowerBound)) – \(IPv4Calc.str(p.upperBound))") }
        let used = rows.filter { $0.state.busy || $0.reserved || $0.entry != nil }
        if !used.isEmpty {
            out.table(["IP", "Состояние", "Имя", "MAC", "Последний ответ", "Заметка"], used.map { x in
                [RCell(x.ip, mono: true), RCell(x.state.rawValue + (x.reserved && x.state != .reserved ? ", в резерве" : "") + (x.conflict ? ", чужое устройство" : ""), x.conflict ? .bad : x.state == .stale ? .warn : x.state == .online ? .good : .plain),
                 RCell(x.name), RCell(x.entry?.mac ?? x.entry?.owner ?? "", mono: true), RCell(x.entry?.last.map { $0.formatted(MonitorOutage.dateStyle) } ?? "—"), RCell(x.entry?.note ?? "")]
            })
        }
        let free = Self.freeRanges(rows)
        if !free.isEmpty {
            out.heading("Свободные адреса", pool(r) == nil ? nil : "вне диапазона DHCP")
            out.table(["Адреса", ">Сколько"], free.map { [RCell($0.text, mono: true), RCell("\($0.count)")] })
        }
        return out
    }
}
