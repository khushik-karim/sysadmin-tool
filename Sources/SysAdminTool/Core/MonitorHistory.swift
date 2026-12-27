import Foundation

/// История проверок за 70 дней (отчёту нужен весь прошлый месяц): по каждому узлу суммы за каждые 10 минут.
/// Файл узла только дописывается; строки одной десятиминутки при чтении складываются, поэтому сбой ничего не портит.
/// Строка: номер_десятиминутки удачно неудачно сумма_мс макс_мс
@MainActor
final class MonitorHistory {
    static let shared = MonitorHistory()
    static let slotSeconds = 600.0
    static let keepDays = 70.0

    struct Bucket {
        var start: Date
        var seconds: Double
        var ok = 0, fail = 0, sum = 0.0, max = 0.0

        var total: Int { ok + fail }
        var avg: Double? { ok > 0 ? sum / Double(ok) : nil }
        var share: Double? { total > 0 ? Double(ok) / Double(total) : nil }
        mutating func add(_ b: Bucket) { ok += b.ok; fail += b.fail; sum += b.sum; max = Swift.max(max, b.max) }
    }

    private var data: [UUID: [Bucket]] = [:]
    private var pending: [UUID: (b: Bucket, since: Date)] = [:]
    private let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.sysadmintool").appendingPathComponent("history")
    }()

    private static func slot(_ d: Date) -> Int { Int((d.timeIntervalSince1970 / slotSeconds).rounded(.down)) }
    private func file(_ id: UUID) -> URL { dir.appendingPathComponent("\(id.uuidString).txt") }

    func record(_ id: UUID, ms: Double?) {
        let now = Date()
        let start = Date(timeIntervalSince1970: Double(Self.slot(now)) * Self.slotSeconds)
        var one = Bucket(start: start, seconds: Self.slotSeconds)
        if let ms { one.ok = 1; one.sum = ms; one.max = ms } else { one.fail = 1 }
        var list = load(id)
        if let last = list.last, last.start >= start { list[list.count - 1].add(one) } else { list.append(one) }
        data[id] = list
        if let p = pending[id], p.b.start != start { flush(id) }
        if pending[id] == nil { pending[id] = (one, now) } else { pending[id]!.b.add(one) }
        if now.timeIntervalSince(pending[id]!.since) >= 120 { flush(id) }
    }

    func flushAll() { for id in Array(pending.keys) { flush(id) } }

    private func flush(_ id: UUID) {
        guard let b = pending.removeValue(forKey: id)?.b, let line = Self.line(b).data(using: .utf8) else { return }
        let url = file(id)
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: line)
        } else {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? line.write(to: url)
        }
    }

    private static func line(_ b: Bucket) -> String {
        String(format: "%d %d %d %.1f %.1f\n", locale: Locale(identifier: "en_US_POSIX"), slot(b.start), b.ok, b.fail, b.sum, b.max)
    }

    private func load(_ id: UUID) -> [Bucket] {
        if let d = data[id] { return d }
        guard let text = try? String(contentsOf: file(id), encoding: .utf8) else { data[id] = []; return [] }
        let now = Self.slot(Date()), oldest = now - Int(Self.keepDays * 86400 / Self.slotSeconds)
        var by: [Int: Bucket] = [:], lines = 0
        for l in text.split(separator: "\n") {
            lines += 1
            let f = l.split(separator: " ")
            guard f.count == 5, let s = Int(f[0]), let ok = Int(f[1]), let fail = Int(f[2]), let sum = Double(f[3]), let mx = Double(f[4]),
                  s >= oldest, s <= now, ok >= 0, fail >= 0, sum.isFinite, mx.isFinite else { continue }
            let b = Bucket(start: Date(timeIntervalSince1970: Double(s) * Self.slotSeconds), seconds: Self.slotSeconds, ok: ok, fail: fail, sum: sum, max: mx)
            if by[s] == nil { by[s] = b } else { by[s]!.add(b) }
        }
        let list = by.values.sorted { $0.start < $1.start }
        // Старое и лишние строки убираем, чтобы файл не рос.
        if lines > list.count * 3 / 2 + 50 { try? list.map(Self.line).joined().write(to: file(id), atomically: true, encoding: .utf8) }
        data[id] = list
        return list
    }

    func remove(_ id: UUID) {
        data[id] = nil
        pending[id] = nil
        try? FileManager.default.removeItem(at: file(id))
    }

    /// Сумма за последние секунды.
    func total(_ id: UUID, last seconds: Double) -> Bucket {
        let from = Date().addingTimeInterval(-seconds)
        var r = Bucket(start: from, seconds: seconds)
        for b in load(id) where b.start > from { r.add(b) }
        return r
    }

    /// Десятиминутки с `from` до `to`, по порядку.
    func range(_ id: UUID, from: Date, to: Date) -> [Bucket] { load(id).filter { $0.start >= from && $0.start < to && $0.total > 0 } }

    /// Отрезки подряд по `seconds`, последний включает текущий момент; пустые — без проверок.
    func series(_ id: UUID, seconds: Double, count: Int) -> [Bucket] {
        let shift = Double(TimeZone.current.secondsFromGMT())
        let end = (((Date().timeIntervalSince1970 + shift) / seconds).rounded(.down) + 1) * seconds - shift
        let begin = end - seconds * Double(count)
        var out = (0..<count).map { Bucket(start: Date(timeIntervalSince1970: begin + Double($0) * seconds), seconds: seconds) }
        for b in load(id) {
            let i = Int(((b.start.timeIntervalSince1970 - begin) / seconds).rounded(.down))
            if out.indices.contains(i) { out[i].add(b) }
        }
        return out
    }

    /// 99,996 % не должно выглядеть как 100 %.
    static func percent(_ share: Double?) -> String {
        guard let s = share else { return "—" }
        return s >= 1 ? "100%" : "\(((s * 10000).rounded(.down) / 100).fmt(2))%"
    }
}
