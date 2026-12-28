import Foundation

/// Поиск новых устройств по расписанию. Работает без окна.
/// Привязан к одной сети (по MAC роутера): в чужой сети новым было бы всё подряд.
@MainActor
final class LanWatch: ObservableObject {
    static let shared = LanWatch()
    static let schedules = [0, 15, 60, 360]

    struct Net: Codable, Equatable { var id: String; var subnet: String }

    /// Раз в сколько минут искать; 0 — не искать.
    @Published private(set) var every: Int
    @Published private(set) var net: Net? { didSet { Store.save("lanwatch.net", net) } }
    @Published private(set) var status = ""
    /// Сейчас компьютер в другой сети.
    @Published private(set) var elsewhere = false
    @Published private(set) var busy = false
    /// Первая проверка только запоминает устройства.
    private var learned: Bool { didSet { UserDefaults.standard.set(learned, forKey: "lanwatch.learned") } }
    private var next = Date.distantPast
    /// Найденное в тихие часы ждёт их конца.
    struct Found: Codable { var date: Date; var text: String }
    /// Найденное за последние 8 дней: для сводки.
    private(set) var found: [Found] = Store.load("lanwatch.found", as: [Found].self) ?? [] { didSet { Store.save("lanwatch.found", found) } }
    private var waiting: [String] { didSet { Store.save("lanwatch.waiting", waiting) } }

    private init() {
        let e = UserDefaults.standard.integer(forKey: "lanwatch.every")
        every = Self.schedules.contains(e) ? e : 0
        net = Store.load("lanwatch.net", as: Net?.self) ?? nil
        learned = UserDefaults.standard.bool(forKey: "lanwatch.learned")
        waiting = Store.load("lanwatch.waiting", as: [String].self) ?? []
    }

    static func title(_ m: Int) -> String { m == 0 ? "выключено" : m < 60 ? "каждые \(m) минут" : m == 60 ? "каждый час" : "каждые \(m / 60) ч" }

    func change(_ m: Int) {
        let was = every
        every = m; UserDefaults.standard.set(m, forKey: "lanwatch.every")
        if m == 0 { status = ""; elsewhere = false } else if was == 0 { follow() } else { next = Date().addingTimeInterval(Double(m) * 60) }
    }

    /// Следить за сетью, в которой компьютер сейчас.
    func follow() {
        net = nil; learned = false; elsewhere = false
        Task { await scan() }
    }

    func scan() async {
        guard every > 0, !busy, !LANModel.shared.sweeping else { return }
        busy = true
        defer { busy = false }
        next = Date().addingTimeInterval(Double(every) * 60)
        let route = await NetInfo.defaultRoute()
        guard let gw = route.gateway, Validator.isIPv4(gw), let iface = NetInfo.interfaces().first(where: { $0.name == route.interface }),
              let a = iface.ipv4.first, let ip = IPv4Calc.parse(a.address), let full = IPv4Calc.prefix(fromMask: a.netmask) else {
            status = "Нет подключения к локальной сети"; next = Date().addingTimeInterval(60); return
        }
        // Сначала узнаём роутер: чужую сеть не опрашиваем.
        await Task.detached { ARPTable.poke([gw]) }.value
        try? await Task.sleep(for: .seconds(1))
        guard let router = await Task.detached(operation: { ARPTable.read() }).value.first(where: { $0.ip == gw })?.mac else {
            status = "Не удалось узнать роутер. Проверьте доступ программы к локальной сети в настройках macOS"; return
        }
        let r = IPv4Result(address: ip, prefix: max(full, 22)), subnet = "\(IPv4Calc.str(r.network))/\(r.prefix)"
        if let n = net, n.id != router { elsewhere = true; status = "Сейчас другая сеть, жду возвращения в \(n.subnet)"; return }
        elsewhere = false
        if net?.id != router || net?.subnet != subnet { net = Net(id: router, subnet: subnet) }
        status = "Проверяю \(subnet)…"
        let targets = r.lastHost >= r.firstHost ? (r.firstHost...r.lastHost).map(IPv4Calc.str) : []
        for _ in 0..<2 {
            for i in stride(from: 0, to: targets.count, by: 64) {
                let s = Array(targets[i..<min(i + 64, targets.count)])
                await Task.detached { ARPTable.poke(s) }.value
                try? await Task.sleep(for: .milliseconds(25))
            }
            try? await Task.sleep(for: .seconds(1.5))
        }
        let inside = Set(targets), own = Set(NetInfo.interfaces().flatMap { $0.ipv4.map(\.address) })
        let entries = await Task.detached { ARPTable.read() }.value.filter { inside.contains($0.ip) && !own.contains($0.ip) }
        let list = LANModel.withoutProxy(entries, gateway: gw).list
        // За время проверки слежение могли выключить.
        guard every > 0, net?.id == router else { return }
        let fresh = await LANModel.shared.absorb(list, mark: learned)
        let time = Date().formatted(date: .omitted, time: .shortened)
        status = learned ? "\(subnet) · проверено в \(time), " + (fresh.isEmpty ? "новых нет" : "новых: \(fresh.count)") : "\(subnet) · проверено в \(time), запомнено устройств: \(list.count)"
        if learned, !fresh.isEmpty {
            waiting += fresh.map(Self.line)
            found = Array((found.filter { $0.date > Date().addingTimeInterval(-8 * 86400) } + fresh.map { Found(date: Date(), text: Self.line($0)) }).suffix(500))
        }
        learned = true
        announce()
    }

    nonisolated static func line(_ d: KnownDevice) -> String { [d.ip, d.vendor, d.name, d.mac].filter { !$0.isEmpty }.joined(separator: " · ") }

    private func announce() {
        guard !waiting.isEmpty, !QuietHours.active else { return }
        let title = waiting.count == 1 ? "Новое устройство в сети" : "Новых устройств в сети: \(waiting.count)"
        let body = waiting.prefix(8).joined(separator: "\n") + (waiting.count > 8 ? "\nи ещё: \(waiting.count - 8)" : "")
        Notifier.send(title, body)
        Telegram.shared.note("🔵 \(title)\n\(body)")
        waiting = []
    }

    func loop() async {
        while !Task.isCancelled {
            announce()
            if every > 0, Date() >= next { await scan() }
            try? await Task.sleep(for: .seconds(20))
        }
    }
}
