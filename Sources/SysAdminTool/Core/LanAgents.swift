import Foundation

/// Компьютеры с агентом «Скорость LAN»: список, замеры по расписанию и их история.
/// Работает без окна. Коды и история хранятся на этом устройстве; в резервную копию коды попадают, только если об этом попросить.
@MainActor
final class LanAgents: ObservableObject {
    static let shared = LanAgents()

    struct Agent: Codable, Identifiable, Hashable {
        var id = UUID().uuidString
        var name: String, host: String, code: String
        /// Мерить по расписанию.
        var auto = true
        /// Скорость сейчас ниже обычной, об этом уже сообщили.
        var low = false
        /// Обычная скорость считается по замерам не раньше этого времени (секунды Unix).
        var baseFrom = 0.0
        var title: String { name.isEmpty ? host : name }
    }

    /// Один замер. `error` — не удался, `low` — ниже обычного, в расчёт обычной скорости не идёт.
    struct Point: Codable, Hashable {
        var time: Double
        var down: Double?, up: Double?, ping: Double?, error: String?
        var low = false
        var date: Date { Date(timeIntervalSince1970: time) }
    }

    /// `failed` — почему не выйдет измерить: нет связи, неверный код.
    enum Link: Equatable { case unknown, online, failed(String) }

    static let schedules = [0, 1, 6, 24], seconds = 5, maxPoints = 1000, keepDays = 90.0

    @Published private(set) var agents: [Agent]
    @Published private(set) var history: [String: [Point]]
    @Published private(set) var links: [String: Link] = [:]
    @Published private(set) var current: String?
    @Published private(set) var live: Double?
    /// Раз в сколько часов мерить; 0 — не мерить.
    @Published var every: Int { didSet { UserDefaults.standard.set(every, forKey: "lanagents.every"); if every > 0, oldValue == 0 { lastRun = Date() } } }
    /// Идёт обычный замер из «Скорости LAN»: два замера сразу испортили бы друг друга.
    var manual = false

    private var client: LanSpeedClient?, stopped = false
    private(set) var busy = false
    private var lastRun: Date {
        get { Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: "lanagents.lastRun")) }
        set { UserDefaults.standard.set(newValue.timeIntervalSince1970, forKey: "lanagents.lastRun") }
    }

    private init() {
        agents = Store.load("lanagents.list", as: [Agent].self) ?? []
        history = Store.load("lanagents.history", as: [String: [Point]].self) ?? [:]
        every = Self.schedules.contains(UserDefaults.standard.integer(forKey: "lanagents.every")) ? UserDefaults.standard.integer(forKey: "lanagents.every") : 0
    }

    // MARK: Список

    func last(_ a: Agent) -> Point? { history[a.id]?.last }
    func find(host: String) -> Agent? { agents.first { $0.host == host } }

    /// Текст ошибки или nil.
    func save(_ a: Agent) -> String? {
        var a = a
        a.host = a.host.trimmingCharacters(in: .whitespaces)
        a.name = LanSpeed.clean(a.name)
        a.code = a.code.trimmingCharacters(in: .whitespaces)
        guard LanSpeedModel.split(a.host) != nil else { return "Проверьте адрес: например, 192.168.1.20" }
        guard LanCode.clean(a.code).count >= LanCode.minimum else { return "Введите код, который показал агент при установке" }
        if agents.contains(where: { $0.host == a.host && $0.id != a.id }) { return "Агент с таким адресом уже есть в списке" }
        if let i = agents.firstIndex(where: { $0.id == a.id }) { agents[i] = a } else { agents.append(a) }
        store()
        Task { await checkLinks([a]) }
        return nil
    }

    static let needCode = "Нет кода доступа. Нажмите «…», «Изменить» и введите код, который показал агент"

    /// Агенты из резервной копии. Без кода агент добавляется, но мерить не сможет, пока код не введут.
    func merge(_ list: [Backup.Agent]) -> String {
        var added = 0, updated = 0, same = 0, bare = 0, touched: [Agent] = []
        for n in list {
            var a = find(host: n.host) ?? Agent(name: "", host: n.host, code: "", auto: n.auto)
            let was = a, known = find(host: n.host) != nil
            if !n.name.isEmpty { a.name = n.name }
            if let c = n.code { a.code = c }
            if a.code.isEmpty { bare += 1 }
            if known, a == was { same += 1; continue }
            if let i = agents.firstIndex(where: { $0.id == a.id }) { agents[i] = a; updated += 1 } else { agents.append(a); added += 1 }
            touched.append(a)
        }
        store()
        Task { await checkLinks(touched) }
        return Backup.summary(added, updated, same) + (bare > 0 ? ", введите код: \(bare)" : "")
    }

    func remove(_ a: Agent) {
        agents.removeAll { $0.id == a.id }
        history[a.id] = nil; links[a.id] = nil
        store(); storeHistory()
    }

    /// Новая скорость теперь обычная: например, компьютер перевели с кабеля на Wi-Fi.
    func acceptAsNormal(_ a: Agent) {
        guard let i = agents.firstIndex(where: { $0.id == a.id }) else { return }
        agents[i].low = false
        agents[i].baseFrom = Self.lowStart(history[a.id] ?? []) ?? Date().timeIntervalSince1970
        for k in (history[a.id] ?? []).indices where history[a.id]![k].time >= agents[i].baseFrom { history[a.id]![k].low = false }
        store(); storeHistory()
    }

    private func store() { Store.save("lanagents.list", agents) }
    private func storeHistory() { Store.save("lanagents.history", history) }

    // MARK: Обычная скорость

    /// Медиана последних двадцати удачных замеров; пока их меньше трёх, сравнивать не с чем.
    nonisolated static func usual(_ points: [Point], from: Double) -> (down: Double, up: Double)? {
        let ok = points.filter { !$0.low && $0.time >= from && $0.down != nil && $0.up != nil }.suffix(20)
        guard ok.count >= 3, let d = LanSpeed.median(ok.compactMap(\.down)), let u = LanSpeed.median(ok.compactMap(\.up)) else { return nil }
        return (d, u)
    }

    /// Упала: меньше половины обычной в любую сторону. Вернулась: не меньше 70 % в обе.
    nonisolated static func isLow(down: Double, up: Double, usual: (down: Double, up: Double), wasLow: Bool) -> Bool {
        let k = wasLow ? 0.7 : 0.5
        return down < usual.down * k || up < usual.up * k
    }

    /// Начало последней полосы низких замеров.
    nonisolated static func lowStart(_ points: [Point]) -> Double? {
        var t: Double?
        for p in points.reversed() where p.error == nil { if p.low { t = p.time } else { break } }
        return t
    }

    // MARK: Связь и замеры

    func checkLinks(_ list: [Agent]? = nil) async {
        // Во время замера агент ответил бы «занят».
        guard !busy else { return }
        await withTaskGroup(of: (String, Link).self) { g in
            for a in list ?? agents {
                if a.code.isEmpty { links[a.id] = .failed(Self.needCode); continue }
                guard let (h, p) = LanSpeedModel.split(a.host) else { continue }
                g.addTask {
                    await withCheckedContinuation { k in
                        DispatchQueue.global().async { 
                            do { _ = try LanSpeedClient(code: a.code).probe(host: h, port: p); k.resume(returning: (a.id, .online)) }
                            catch { k.resume(returning: (a.id, Self.link(error.localizedDescription))) }
                        }
                    }
                }
            }
            for await (id, link) in g where agents.contains(where: { $0.id == id }) { links[id] = link }
        }
    }

    /// Занятый другим замером агент на связи.
    nonisolated static func link(_ error: String) -> Link { error.contains("занято") ? .online : .failed(error) }

    func stop() { stopped = true; client?.cancel() }

    func measure(_ list: [Agent], retryBusy: Bool = false) async {
        guard !busy, !manual, !list.isEmpty else { return }
        busy = true; stopped = false
        defer { busy = false; current = nil; live = nil; client = nil; storeHistory(); Task { await checkLinks(agents.filter { links[$0.id] == nil }) } }
        for a in list {
            guard !stopped, !a.code.isEmpty, agents.contains(where: { $0.id == a.id }) else { continue }
            current = a.id; live = nil
            var p = await one(a)
            // Другой компьютер мог мерить в то же время.
            var tries = 0
            while retryBusy, let e = p?.error, e.contains("занято"), tries < 3, !stopped { tries += 1; try? await Task.sleep(for: .seconds(15)); p = await one(a) }
            // Скорость могло занять копирование файла, поэтому низкий результат перепроверяем.
            if let x = p, !a.low, let b = Self.usual(history[a.id] ?? [], from: a.baseFrom), let d = x.down, let u = x.up,
               Self.isLow(down: d, up: u, usual: b, wasLow: false), !stopped {
                live = nil
                if let y = await one(a), let d2 = y.down, let u2 = y.up { p?.down = max(d, d2); p?.up = max(u, u2); p?.ping = y.ping }
            }
            guard let p, !stopped else { continue }
            record(p, a.id)
        }
    }

    private func one(_ a: Agent) async -> Point? {
        guard let (h, port) = LanSpeedModel.split(a.host) else { return nil }
        let c = LanSpeedClient(code: a.code), now = Date().timeIntervalSince1970
        client = c
        do {
            let r: LanSpeed.Result = try await withCheckedThrowingContinuation { k in
                DispatchQueue.global(qos: .userInitiated).async {
                    k.resume(with: Swift.Result { try c.run(host: h, port: port, ms: Self.seconds * 1000) { r in
                        Task { @MainActor in if self.client === c { self.live = r.live } }
                    } })
                }
            }
            return Point(time: now, down: r.down, up: r.up, ping: r.ping)
        } catch is CancellationError { return nil } catch { return Point(time: now, error: error.localizedDescription) }
    }

    func record(_ point: Point, _ id: String) {
        guard let i = agents.firstIndex(where: { $0.id == id }) else { return }
        var p = point, h = history[id] ?? []
        links[id] = p.error.map(Self.link) ?? .online
        if let d = p.down, let u = p.up, let b = Self.usual(h, from: agents[i].baseFrom) {
            let was = agents[i].low
            p.low = Self.isLow(down: d, up: u, usual: b, wasLow: was)
            if p.low != was {
                agents[i].low = p.low; store()
                let f = SpeedTestModel.fmtSpeed
                let title = (p.low ? "Скорость LAN упала: " : "Скорость LAN восстановилась: ") + agents[i].title
                let body = "Приём \(f(d)), передача \(f(u)) Мбит/с. Обычно \(f(b.down)) и \(f(b.up))"
                Notifier.send(title, body, id: "lan-\(id)")
                Telegram.shared.note((p.low ? "🟠 " : "🟢 ") + title + "\n" + body)
            }
        }
        h.append(p)
        let oldest = Date().timeIntervalSince1970 - Self.keepDays * 86400
        history[id] = Array(h.filter { $0.time >= oldest }.suffix(Self.maxPoints))
    }

    /// Расписание: идёт, пока работает программа, в том числе без окна.
    func loop() async {
        while !Task.isCancelled {
            let list = agents.filter { $0.auto && !$0.code.isEmpty }
            if every > 0, !list.isEmpty, !busy, !manual, Date().timeIntervalSince(lastRun) >= Double(every) * 3600 {
                lastRun = Date()
                await measure(list, retryBusy: true)
            }
            try? await Task.sleep(for: .seconds(60))
        }
    }
}
