import Foundation

/// Правило уведомлений: своё у узла, иначе у его группы, иначе общее.
struct AlertRule: Codable, Hashable {
    enum Channel: String, Codable, CaseIterable, Identifiable {
        case all, device, telegram, none
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: "программа и Telegram"
            case .device: "только программа"
            case .telegram: "только Telegram"
            case .none: "никуда, только в журнал"
            }
        }
        var toDevice: Bool { self == .all || self == .device }
        var toTelegram: Bool { self == .all || self == .telegram }
    }

    /// Сколько неудач подряд считать падением.
    var fails = 2
    /// Предупреждать, если отклик дольше стольких мс; 0 — не следить.
    var slow = 0
    /// Сообщать только в эти часы, минуты от начала суток; nil — всегда.
    var from: Int?, to: Int?
    var weekdays = false
    var channel = Channel.all
    /// Сообщать и в тихие часы.
    var always = false

    static let failChoices = [1, 2, 3, 5, 10], maxSlow = 60_000
    /// Столько медленных ответов подряд — предупреждение, столько же нормальных — отбой.
    static let slowStreak = 3

    var hours: (from: Int, to: Int)? {
        guard let f = from, let t = to, f != t else { return nil }
        return (f, t)
    }

    /// Можно ли сообщать в этот день недели (1 — понедельник) и минуту суток.
    func open(day: Int, minute: Int) -> Bool {
        if weekdays, day > 5 { return false }
        return hours.map { QuietHours.contains(minute, from: $0.from, to: $0.to) } ?? true
    }

    static func moment(_ d: Date) -> (day: Int, minute: Int) {
        let c = Calendar.current.dateComponents([.weekday, .hour, .minute], from: d)
        return (((c.weekday ?? 2) + 5) % 7 + 1, (c.hour ?? 0) * 60 + (c.minute ?? 0))
    }

    /// Сейчас сообщать нельзя: не те часы или тихие часы.
    func silent(_ now: Date = Date(), quiet: Bool = QuietHours.active) -> Bool {
        let m = Self.moment(now)
        return !open(day: m.day, minute: m.minute) || (quiet && !always)
    }

    /// Через сколько минут правило снова разрешит сообщения; 0 — уже разрешает.
    func wait(day: Int, minute: Int) -> Int {
        var d = day, m = minute
        for k in 0..<(8 * 1440) {
            if open(day: d, minute: m) { return k }
            m += 1
            if m == 1440 { m = 0; d = d % 7 + 1 }
        }
        return 0
    }

    func nextOpen(_ now: Date = Date()) -> Date? {
        let m = Self.moment(now), k = wait(day: m.day, minute: m.minute)
        return k == 0 ? nil : now.addingTimeInterval(Double(k) * 60)
    }

    static func time(_ m: Int) -> String { String(format: "%02d:%02d", m / 60, m % 60) }

    /// «после 3 неудач, дольше 200 мс, 08:00–20:00 по будням, только Telegram».
    var summary: String {
        var s = [fails == 1 ? "после первой неудачи" : "после \(fails) неудач"]
        if slow > 0 { s.append("отклик дольше \(slow) мс") }
        if let h = hours { s.append("\(Self.time(h.from))–\(Self.time(h.to))" + (weekdays ? " по будням" : "")) } else if weekdays { s.append("по будням") }
        if channel != .all { s.append(channel.title) }
        if always { s.append("и в тихие часы") }
        return s.joined(separator: ", ")
    }

    // MARK: Резервная копия

    var json: [String: Any] {
        var o: [String: Any] = ["fails": fails, "channel": channel.rawValue]
        if slow > 0 { o["slow"] = slow }
        if let h = hours { o["from"] = h.from; o["to"] = h.to }
        if weekdays { o["weekdays"] = true }
        if always { o["always"] = true }
        return o
    }
}
