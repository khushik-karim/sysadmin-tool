import Foundation

/// Один опрос устройства для слежения. Блокирует поток: вызывать не из главного и по одному.
final class SnmpProbe: @unchecked Sendable {
    struct Port { var name: String; var up: Bool; var load: Double?; var errors: UInt64 }
    struct Reading { var time = Date(); var name = ""; var cpu: Double?; var sensors: [SnmpSensor] = []; var ports: [Port] = [] }

    private let host: String, port: Int, community: String, v2: Bool, v3: SnmpV3?
    private var client: SnmpClient?, dev: SnmpDevice?
    private var ports: [SnmpPort] = [], base: Date?, agent: Double?, agentAt = Date()

    init(host: String, port: Int, community: String, v2: Bool, v3: SnmpV3? = nil) { self.host = host; self.port = port; self.community = community; self.v2 = v2; self.v3 = v3 }

    func round() throws -> Reading {
        do {
            if dev == nil { let c = try SnmpClient(host: host, port: port, community: community, v2: v2, v3: v3); client = c; dev = SnmpDevice(c) }
            let d = dev!
            if ports.isEmpty { ports = try d.ports() }
            let k = try d.counters(), t = d.readAt, info = try d.info(), read = Date()
            if k.keys.contains(where: { i in !ports.contains { $0.id == i } }) {
                let known = Dictionary(uniqueKeysWithValues: ports.map { ($0.id, $0) })
                ports = try d.ports().map { known[$0.id] ?? $0 }
            }
            let first = base == nil, sec = base.map { t.timeIntervalSince($0) } ?? 0
            let reset = !first && SnmpMath.rebooted(agent, info.agentUptime, sec: read.timeIntervalSince(agentAt))
            var r = Reading(time: read, name: info.name, cpu: info.cpu, sensors: try d.sensors())
            for i in ports.indices {
                guard let v = k[ports[i].id] else { ports[i].oper = 0; ports[i].inRate = nil; ports[i].outRate = nil; continue }
                ports[i].admin = v.admin; ports[i].oper = v.oper
                let was = ports[i].newErrors
                if first || (ports[i].last.octIn == nil && ports[i].last.errIn == nil) { ports[i].last = v.c }
                else {
                    SnmpMath.apply(&ports[i], v.c, sec: sec, reset: reset, now: t)
                    ports[i].history = []
                    if Self.wraps(ports[i], sec) { ports[i].inRate = nil; ports[i].outRate = nil }
                }
                r.ports.append(Port(name: ports[i].name, up: ports[i].up, load: ports[i].load, errors: ports[i].newErrors - was))
            }
            base = t; agent = info.agentUptime; agentAt = read
            return r
        } catch { client = nil; dev = nil; throw error }
    }

    /// 32-битный счётчик быстрого порта между опросами успевает переполниться: скорости по нему верить нельзя.
    static func wraps(_ p: SnmpPort, _ sec: Double) -> Bool { !p.last.wide && p.speed / 8 * sec > 4_294_967_295 }
}

/// Слежение за устройствами по SNMP: загрузка портов, ошибки, температура, процессор. Работает без окна.
/// Список с community хранится только на этом устройстве и в резервную копию не попадает.
@MainActor
final class SnmpWatch: ObservableObject {
    static let shared = SnmpWatch()

    struct Device: Codable, Identifiable, Hashable {
        var id = UUID().uuidString
        var name = "", host = "", community = "public", v2 = true, on = true
        /// Есть — опрос по SNMPv3. Необязательное: в списках старых версий этого поля нет.
        var v3: SnmpV3?
        /// Пороги; 0 — не следить.
        var load = 80, errors = 100, temp = 70, cpu = 90
        /// Порты, за которыми не следим, через запятую.
        var skip = ""
        /// О чём уже сообщили: ключ → текст.
        var active: [String: String] = [:]
        var title: String { name.isEmpty ? host : name }
        var skipped: Set<String> { Set(skip.lowercased().split(whereSeparator: { ",;\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }) }
    }

    struct State {
        var at: Date?, error: String?
        var port: (name: String, load: Double)?, temp: Double?, cpu: Double?
        /// Нагрузка появляется со второго опроса.
        var measured = false
    }

    /// Показатель, который сравнивают с порогом. value nil — сейчас неизвестен.
    struct Value { var key: String, label: String, value: Double?, limit: Double, unit: String }
    struct Change: Equatable { var key: String, up: Bool, text: String }

    nonisolated static let schedules = [1, 5, 15], needed = 2
    nonisolated static let silent = "silent"

    @Published private(set) var devices: [Device]
    @Published private(set) var states: [String: State] = [:]
    @Published private(set) var busy: Set<String> = []
    /// Раз в сколько минут опрашивать.
    @Published var every: Int { didSet { UserDefaults.standard.set(every, forKey: "snmpwatch.every"); next = [:] } }

    private var probes: [String: SnmpProbe] = [:], strikes: [String: [String: Int]] = [:], next: [String: Date] = [:]
    /// Ошибки портов за последний час.
    private var errors: [String: [(time: Date, port: String, count: UInt64)]] = [:]

    private init() {
        devices = Store.load("snmpwatch.list", as: [Device].self) ?? []
        let e = UserDefaults.standard.integer(forKey: "snmpwatch.every")
        every = Self.schedules.contains(e) ? e : 5
    }

    var alerts: Int { devices.filter { $0.on && !$0.active.isEmpty }.count }
    func find(host: String) -> Device? { devices.first { $0.host == host } }

    /// Текст ошибки или nil.
    func save(_ device: Device) -> String? {
        var d = device
        d.host = d.host.trimmingCharacters(in: .whitespaces); d.name = LanSpeed.clean(d.name); d.skip = String(d.skip.prefix(500))
        if d.community.isEmpty { d.community = "public" }
        if let v = d.v3 {
            d.v3?.user = v.user.trimmingCharacters(in: .whitespaces)
            if let e = d.v3?.problem { return e }
        }
        guard SnmpModel.split(d.host) != nil else { return "Проверьте адрес: например, 192.168.1.1" }
        if devices.contains(where: { $0.host == d.host && $0.id != d.id }) { return "Устройство с таким адресом уже есть в списке" }
        guard (0...100).contains(d.load), (0...100).contains(d.cpu), (0...150).contains(d.temp), (0...1_000_000).contains(d.errors) else { return "Проверьте пороги: проценты от 0 до 100, температура до 150 °C" }
        if let i = devices.firstIndex(where: { $0.id == d.id }) {
            let old = devices[i]
            // Пороги могли измениться: пусть превышения определятся заново.
            d.active = old.host == d.host && d.on ? old.active : [:]
            devices[i] = d
        } else { devices.append(d) }
        forget(d.id); store()
        return nil
    }

    func remove(_ d: Device) { devices.removeAll { $0.id == d.id }; states[d.id] = nil; forget(d.id); store() }

    private func forget(_ id: String) { probes[id] = nil; strikes[id] = nil; next[id] = nil; errors[id] = nil }
    private func store() { Store.save("snmpwatch.list", devices) }

    // MARK: Пороги

    nonisolated static func values(_ d: Device, _ r: SnmpProbe.Reading, hour: [String: UInt64]) -> [Value] {
        let skip = d.skipped
        var out: [String: Value] = [:]
        func add(_ v: Value) {
            // Одинаковые имена портов и датчиков: берём худший.
            if let o = out[v.key], (o.value ?? -1) >= (v.value ?? -1) { return }
            out[v.key] = v
        }
        for p in r.ports where !skip.contains(p.name.lowercased()) {
            if d.load > 0 { add(Value(key: "load/" + p.name, label: "Порт \(p.name): загрузка", value: p.up ? p.load : 0, limit: Double(d.load), unit: " %")) }
            if d.errors > 0 { add(Value(key: "err/" + p.name, label: "Порт \(p.name): ошибок за час", value: Double(hour[p.name] ?? 0), limit: Double(d.errors), unit: "")) }
        }
        if d.temp > 0 { for s in r.sensors { add(Value(key: "temp/" + s.name, label: "Температура, \(s.name)", value: s.value, limit: Double(d.temp), unit: " °C")) } }
        if d.cpu > 0, r.cpu != nil { add(Value(key: "cpu", label: "Процессор", value: r.cpu, limit: Double(d.cpu), unit: " %")) }
        return out.values.sorted { $0.key < $1.key }
    }

    /// Превышение — две проверки подряд, чтобы не сообщать о коротком всплеске; возврат — ниже 90 % порога.
    nonisolated static func evaluate(_ values: [Value], active: [String: String], strikes: inout [String: Int]) -> [Change] {
        var out: [Change] = [], keys = Set<String>()
        for v in values {
            keys.insert(v.key)
            guard let x = v.value else { continue }
            let text = "\(v.label) \(x.fmt(0))\(v.unit)"
            if active[v.key] != nil {
                if x < v.limit * 0.9 { out.append(Change(key: v.key, up: false, text: text)); strikes[v.key] = nil }
            } else if x >= v.limit {
                strikes[v.key, default: 0] += 1
                if strikes[v.key]! >= needed { out.append(Change(key: v.key, up: true, text: text + " (порог \(v.limit.fmt(0))\(v.unit))")); strikes[v.key] = nil }
            } else { strikes[v.key] = nil }
        }
        for k in strikes.keys where !keys.contains(k) { strikes[k] = nil }
        return out
    }

    private func apply(_ id: String, _ changes: [Change], drop: [String] = []) {
        guard let i = devices.firstIndex(where: { $0.id == id }), !changes.isEmpty || !drop.isEmpty else { return }
        for k in drop { devices[i].active[k] = nil }
        for c in changes { devices[i].active[c.key] = c.up ? c.text : nil }
        store()
        let d = devices[i]
        for (up, icon, head) in [(true, "🟠", "Порог превышен: "), (false, "🟢", "Снова в норме: ")] {
            let l = changes.filter { $0.up == up }.map(\.text)
            guard !l.isEmpty else { continue }
            let body = l.prefix(10).joined(separator: "\n") + (l.count > 10 ? "\nи ещё: \(l.count - 10)" : "")
            Notifier.send(head + d.title, body, id: "snmp-\(id)-\(up)")
            Telegram.shared.note("\(icon) \(head)\(d.title)\n\(body)")
        }
    }

    // MARK: Опрос

    func check(_ d: Device) async {
        guard !busy.contains(d.id), let (h, port) = SnmpModel.split(d.host) else { return }
        busy.insert(d.id)
        defer { busy.remove(d.id) }
        let p = probes[d.id] ?? SnmpProbe(host: h, port: port, community: d.community, v2: d.v2, v3: d.v3)
        probes[d.id] = p
        let result: Result<SnmpProbe.Reading, Error> = await withCheckedContinuation { k in
            DispatchQueue.global(qos: .utility).async { k.resume(returning: Result { try p.round() }) }
        }
        // Пока шёл опрос, устройство могли изменить или удалить.
        guard probes[d.id] === p, let cur = devices.first(where: { $0.id == d.id }) else { return }
        var s = states[d.id] ?? State(), mark = strikes[d.id] ?? [:]
        let quiet = QuietHours.active
        switch result {
        case .failure(let e):
            s.error = e.localizedDescription
            if !quiet, cur.active[Self.silent] == nil {
                mark[Self.silent, default: 0] += 1
                if mark[Self.silent]! >= Self.needed { mark[Self.silent] = nil; apply(d.id, [Change(key: Self.silent, up: true, text: "Не отвечает по SNMP")]) }
            }
        case .success(let r):
            s = State(at: r.time, error: nil, port: r.ports.filter { $0.up && $0.load != nil && !cur.skipped.contains($0.name.lowercased()) }.max { $0.load! < $1.load! }.map { ($0.name, $0.load!) },
                      temp: r.sensors.map(\.value).max(), cpu: r.cpu, measured: s.at != nil && s.error == nil || s.measured)
            var log = (errors[d.id] ?? []).filter { r.time.timeIntervalSince($0.time) < 3600 }
            log += r.ports.filter { $0.errors > 0 }.map { (r.time, $0.name, $0.errors) }
            errors[d.id] = log
            if !quiet {
                mark[Self.silent] = nil
                let v = Self.values(cur, r, hour: log.reduce(into: [:]) { $0[$1.port, default: 0] += $1.count })
                var changes = Self.evaluate(v, active: cur.active, strikes: &mark)
                if cur.active[Self.silent] != nil { changes.insert(Change(key: Self.silent, up: false, text: "Отвечает по SNMP"), at: 0) }
                // Порог выключили, порт исчез или попал в исключения: превышение больше не наше.
                let keys = Set(v.map(\.key))
                apply(d.id, changes, drop: cur.active.keys.filter { $0 != Self.silent && !keys.contains($0) })
            }
        }
        states[d.id] = s; strikes[d.id] = mark
        // Подозрение перепроверяем через минуту, не дожидаясь расписания.
        next[d.id] = Date().addingTimeInterval(mark.isEmpty ? Double(every) * 60 : 60)
    }

    /// Идёт, пока работает программа, в том числе без окна.
    func loop() async {
        while !Task.isCancelled {
            let due = devices.filter { $0.on && Date() >= next[$0.id] ?? .distantPast }
            // Без сети виноваты не устройства.
            if !due.isEmpty, await NetInfo.defaultRoute().gateway != nil {
                for d in due { Task { await check(d) } }
            }
            try? await Task.sleep(for: .seconds(10))
        }
    }
}
