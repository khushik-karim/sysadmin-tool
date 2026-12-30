import Foundation

/// Сводка в Telegram: раз в день или в неделю одно сообщение о том, что было и что скоро истечёт.
@MainActor
final class Digest: ObservableObject {
    static let shared = Digest()
    static let modes = [(0, "не присылать"), (1, "каждый день"), (7, "по понедельникам")]

    /// 0 — выключена, 1 — каждый день, 7 — по понедельникам.
    @Published var mode: Int { didSet { UserDefaults.standard.set(mode, forKey: "digest.mode"); skip() } }
    /// Минуты от начала суток.
    @Published var minute: Int { didSet { UserDefaults.standard.set(minute, forKey: "digest.minute"); skip() } }

    private init() {
        let d = UserDefaults.standard, m = d.integer(forKey: "digest.mode")
        mode = Self.modes.contains { $0.0 == m } ? m : 0
        minute = min(1439, max(0, d.object(forKey: "digest.minute") as? Int ?? 9 * 60))
    }

    /// Настройку изменили: уже прошедшее сегодня время не считается пропущенным.
    private func skip() { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "digest.last") }

    /// Последний назначенный момент не позже now.
    nonisolated static func scheduled(_ mode: Int, _ minute: Int, now: Date, calendar c: Calendar = .current) -> Date? {
        guard mode > 0 else { return nil }
        for back in 0...7 {
            guard let day = c.date(byAdding: .day, value: -back, to: c.startOfDay(for: now)),
                  let t = c.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day), t <= now else { continue }
            if mode == 1 || c.component(.weekday, from: day) == 2 { return t }
        }
        return nil
    }

    /// Пора ли отправить. Если компьютер был выключен, сводка приходит позже, но не через полсуток.
    nonisolated static func due(_ mode: Int, _ minute: Int, last: Date, now: Date) -> Bool {
        guard let t = scheduled(mode, minute, now: now) else { return false }
        return last < t && now.timeIntervalSince(t) < 12 * 3600
    }

    func loop() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(30))
            guard Telegram.shared.on, Self.due(mode, minute, last: Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: "digest.last")), now: Date()) else { continue }
            skip()
            await CertsModel.shared.retryUnknown()
            Telegram.shared.note(text())
        }
    }

    func text(now: Date = Date()) -> String {
        let days = mode == 7 ? 7 : 1
        let start = now.addingTimeInterval(-Double(days) * 86400), m = MonitorModel.shared
        var out = ["📋 Сводка за \(days == 7 ? "неделю" : "сутки")"]
        func list(_ l: [String], _ max: Int = 5) -> String { l.prefix(max).map { "\n• " + $0 }.joined() + (l.count > max ? "\n• и ещё: \(l.count - max)" : "") }

        if !m.targets.isEmpty {
            let all = m.months(ReportPeriod(id: "digest", title: "", start: start, end: now), now: now), seen = all.filter { $0.sum.total > 0 }
            var s = "Мониторинг: узлов \(m.targets.count)" + (m.running ? "" : ", сейчас остановлен")
            if let a = MonitorModel.average(seen) { s += ", доступность \(MonitorHistory.percent(a))" }
            let bad = all.filter { $0.falls > 0 }.sorted { $0.down > $1.down }
            s += bad.isEmpty ? (seen.isEmpty ? "" : "\n✅ Падений не было") : "\n🔴 Падений: \(bad.reduce(0) { $0 + $1.falls })" + list(bad.map { "\($0.target.fullLabel): \($0.falls), простой \(MonitorModel.duration($0.down))" })
            let down = m.downTargets
            if m.running, !down.isEmpty { s += "\nСейчас недоступны:" + list(down.map(\.fullLabel)) }
            out.append(s)
        }
        let snmp = SnmpWatch.shared.devices.filter { $0.on && !$0.active.isEmpty }
        if !snmp.isEmpty { out.append("🟠 SNMP, выше порога:" + list(snmp.flatMap { d in d.active.values.sorted().map { "\(d.title): \($0)" } })) }
        let fresh = LanWatch.shared.found.filter { $0.date >= start }
        if !fresh.isEmpty { out.append("🔵 Новых устройств: \(fresh.count)" + list(fresh.map(\.text))) }
        #if os(macOS)
        let configs = ConfigWatch.shared.digest(since: start)
        #else
        let configs: [String] = []
        #endif
        if !configs.isEmpty { out.append("🟣 Конфигурации:" + list(configs)) }
        let certs = CertsModel.shared.expiring
        if !certs.isEmpty { out.append("⏳ Скоро истекает:" + list(certs, 8)) }
        let unknown = CertsModel.shared.unknown.map(\.label)
        if !unknown.isEmpty { out.append("⚪️ Не удалось проверить сертификат:" + list(unknown)) }
        if out.count == 1 { out.append("Следить пока не за чем: добавьте узлы в мониторинг.") }
        else if snmp.isEmpty, fresh.isEmpty, configs.isEmpty, certs.isEmpty, unknown.isEmpty { out.append("Новых устройств и истекающих сертификатов нет.") }
        return out.joined(separator: "\n\n")
    }
}
