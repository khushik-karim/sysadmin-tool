import SwiftUI

/// Отчёт о доступности узлов за месяц: для руководителя или заказчика.
/// Доступность — доля удачных проверок, падения и простой — по журналу.
struct ReportPeriod: Identifiable, Hashable {
    var id: String
    var title: String
    var start: Date
    var end: Date

    /// Последние 30 дней, текущий и прошлый месяц.
    static func all(now: Date = Date(), calendar c: Calendar = .current) -> [ReportPeriod] {
        let month = c.dateInterval(of: .month, for: now)?.start ?? now
        let before = c.date(byAdding: .month, value: -1, to: month) ?? month
        let from = c.date(byAdding: .day, value: -29, to: c.startOfDay(for: now)) ?? now
        return [ReportPeriod(id: "30", title: "Последние 30 дней", start: from, end: now),
                ReportPeriod(id: "this", title: name(month), start: month, end: now),
                ReportPeriod(id: "last", title: name(before), start: before, end: month)]
    }

    private static func name(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "ru_RU"); f.dateFormat = "LLLL yyyy"
        let s = f.string(from: d)
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    var dates: String {
        let f = DateFormatter(); f.dateFormat = "dd.MM.yyyy"
        return "\(f.string(from: start)) – \(f.string(from: end.addingTimeInterval(-1)))"
    }

    /// Начала календарных дней периода.
    func days(_ c: Calendar = .current) -> [Date] {
        var out: [Date] = [], d = c.startOfDay(for: start)
        while d < end, out.count < 40 { out.append(d); d = c.date(byAdding: .day, value: 1, to: d) ?? end }
        return out
    }
}

struct NodeMonth: Identifiable {
    let target: MonitorTarget
    var id: UUID { target.id }
    /// Все проверки периода и по дням.
    var sum: MonitorHistory.Bucket
    var days: [MonitorHistory.Bucket]
    var falls = 0, down = 0.0, longest = 0.0
    /// Какую долю периода узел проверяли.
    var watched = 0.0
}

extension MonitorModel {
    /// Часть падения внутри периода, секунды.
    nonisolated static func overlap(_ o: MonitorOutage, _ p: ReportPeriod, now: Date) -> Double {
        max(0, min(o.end ?? now, p.end).timeIntervalSince(max(o.start, p.start)))
    }

    func months(_ p: ReportPeriod, now: Date = Date()) -> [NodeMonth] {
        let days = p.days()
        return sections.flatMap(\.items).map { t in
            let list = MonitorHistory.shared.range(t.id, from: p.start, to: p.end)
            var n = NodeMonth(target: t, sum: .init(start: p.start, seconds: p.end.timeIntervalSince(p.start)),
                              days: days.map { .init(start: $0, seconds: 86400) })
            var i = 0
            for b in list {
                n.sum.add(b)
                while i + 1 < days.count, days[i + 1] <= b.start { i += 1 }
                if !days.isEmpty { n.days[i].add(b) }
            }
            n.watched = min(1, Double(list.count) * MonitorHistory.slotSeconds / max(1, min(p.end, now).timeIntervalSince(p.start)))
            for o in outages where o.target == t.id && o.start < p.end && (o.end ?? now) > p.start {
                let d = Self.overlap(o, p, now: now)
                n.falls += 1; n.down += d; n.longest = max(n.longest, d)
            }
            return n
        }
    }

    /// Средняя доступность: у каждого узла равный вес, сколько бы раз его ни проверяли.
    static func average(_ list: [NodeMonth]) -> Double? {
        let s = list.compactMap(\.sum.share)
        return s.isEmpty ? nil : s.reduce(0, +) / Double(s.count)
    }

    static func shareTone(_ s: Double?) -> RTone { s.map { $0 >= 0.999 ? .good : $0 >= 0.95 ? .warn : .bad } ?? .muted }

    func monthReport(_ p: ReportPeriod, now: Date = Date()) -> Report {
        let all = months(p, now: now), list = all.filter { $0.sum.total > 0 }
        guard !list.isEmpty else { return Report() }
        var r = Report("\(p.title), \(p.dates)")
        let pct = MonitorHistory.percent, avg = Self.average(list), falls = list.reduce(0) { $0 + $1.falls }, down = list.reduce(0) { $0 + $1.down }
        let time: (Double) -> String = { $0 > 0 ? Self.duration($0) : "—" }
        r.metrics([
            RMetric("Средняя доступность", pct(avg), Self.shareTone(avg)),
            RMetric("Узлов", "\(list.count)", note: "без падений: \(list.filter { $0.falls == 0 }.count)"),
            RMetric("Падений", "\(falls)", falls > 0 ? .warn : .good),
            RMetric("Суммарный простой", time(down), down > 0 ? .warn : .good, note: "по всем узлам"),
        ])
        var notes: [(RTone, String)] = []
        if falls == 0 { notes.append((.good, "За период не было ни одного падения.")) }
        if let w = list.filter({ $0.down > 0 }).max(by: { $0.down < $1.down }) {
            notes.append((.bad, "Дольше всех не работал \(w.target.fullLabel): \(Self.duration(w.down)), падений: \(w.falls)."))
        }
        let part = list.filter { $0.watched < 0.9 }.count
        if part > 0 { notes.append((.warn, "Узлов, которые проверялись меньше 90 % времени: \(part). Для них доступность посчитана только за время проверок.")) }
        if all.count > list.count { notes.append((.muted, "Без проверок за период, в отчёт не вошли узлы: \(all.count - list.count).")) }
        if outages.count >= Self.maxOutages, let f = outages.first, f.start > p.start {
            notes.append((.warn, "Журнал хранит последние \(Self.maxOutages) падений. Падения до \(f.start.formatted(MonitorOutage.dateStyle)) в отчёт не вошли."))
        }
        r.notes(notes)

        let f = DateFormatter(); f.dateFormat = "dd.MM"
        let labels = p.days().map { f.string(from: $0) }
        let byDay = labels.indices.map { i -> Double? in
            let s = list.compactMap { $0.days[i].share }
            return s.isEmpty ? nil : s.reduce(0, +) / Double(s.count) * 100
        }
        r.chart(RChart(title: "Средняя доступность по дням", unit: "%", series: [RSeries(name: "", values: byDay)], xLabels: labels, zero: false))

        if hasGroups {
            r.heading("Группы")
            r.table(["Группа", ">Узлов", ">Доступность", ">Падений", ">Простой"], sections.compactMap { s in
                let g = list.filter { $0.target.group == s.group }
                guard !g.isEmpty else { return nil }
                let a = Self.average(g)
                return [RCell(s.title), RCell("\(g.count)"), RCell(pct(a), Self.shareTone(a)), RCell("\(g.reduce(0) { $0 + $1.falls })"), RCell(time(g.reduce(0) { $0 + $1.down }))]
            })
        }
        r.heading("Узлы")
        r.table(["Узел", "Комментарий", ">Доступность", ">Падений", ">Простой", ">Самое долгое", ">Средний отклик", ">Проверялся"], list.map { n in
            [RCell(n.target.label, mono: true), RCell(n.target.comment ?? ""), RCell(pct(n.sum.share), Self.shareTone(n.sum.share)), RCell("\(n.falls)"),
             RCell(time(n.down)), RCell(time(n.longest)), RCell(n.sum.avg.map { "\($0.fmt()) мс" } ?? "—"), RCell("\((n.watched * 100).fmt(0)) %", n.watched < 0.9 ? .warn : .plain)]
        })

        let ids = Set(list.map(\.id))
        let longest = outages.filter { ids.contains($0.target) && Self.overlap($0, p, now: now) > 0 }
            .sorted { Self.overlap($0, p, now: now) > Self.overlap($1, p, now: now) }
        if !longest.isEmpty {
            r.heading("Самые долгие падения", longest.count > 20 ? "20 из \(longest.count)" : nil)
            r.table(["Узел", "Комментарий", "Причина", "Начало", "Конец", ">Длительность"], longest.prefix(20).map { o in
                [RCell(o.label, mono: true), RCell(o.comment ?? ""), RCell(o.reason), RCell(o.start.formatted(MonitorOutage.dateStyle)),
                 RCell(o.endText, o.end == nil ? .bad : .plain), RCell(o.durationText)]
            })
        }
        let worst = list.filter { ($0.sum.share ?? 1) < 0.999 }.sorted { ($0.sum.share ?? 1) < ($1.sum.share ?? 1) }.prefix(6)
        if !worst.isEmpty { r.heading("Наименее доступные узлы, по дням") }
        for n in worst {
            r.chart(RChart(title: n.target.fullLabel, unit: "%", series: [RSeries(name: "", values: n.days.map { $0.share.map { $0 * 100 } })], xLabels: labels, zero: false))
        }
        r.text("Доступность — доля удачных проверок. Паузы и время, когда мониторинг не работал, не учитываются. Падение записывается после нескольких неудачных проверок подряд (сколько — задано в правилах уведомлений).")
        return r
    }
}

/// Окно «Отчёт за месяц»: период, итоги и сохранение.
struct MonthReportSheet: View {
    @ObservedObject var model: MonitorModel
    @Environment(\.dismiss) private var dismiss
    @State private var periods = ReportPeriod.all()
    @State private var chosen = "30"

    var body: some View {
        let p = periods.first { $0.id == chosen } ?? periods[0]
        let list = model.months(p).filter { $0.sum.total > 0 }
        let title = "Доступность за месяц", down = list.reduce(0) { $0 + $1.down }, avg = MonitorModel.average(list)
        VStack(alignment: .leading, spacing: 12) {
            Bar {
                Text("Отчёт о доступности").font(.title2.bold())
                Spacer()
                Picker("", selection: $chosen) { ForEach(periods) { Text($0.title).tag($0.id) } }.labelsHidden().fixedSize()
            }
            Bar(spacing: 10) {
                StatCard(title: "Средняя доступность", value: MonitorHistory.percent(avg), color: SnmpView.color(MonitorModel.shareTone(avg)))
                StatCard(title: "Узлов", value: "\(list.count)")
                StatCard(title: "Падений", value: "\(list.reduce(0) { $0 + $1.falls })")
                StatCard(title: "Суммарный простой", value: down > 0 ? MonitorModel.duration(down) : "—")
            }
            Table(list) {
                TableColumn("Узел") { n in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(n.target.label).font(.system(.body, design: .monospaced)).lineLimit(1)
                        if let c = n.target.comment { Text(c).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                }.width(min: 160, ideal: 220, max: .infinity)
                TableColumn("Доступность") { n in Text(MonitorHistory.percent(n.sum.share)).monospacedDigit().foregroundStyle(SnmpView.color(MonitorModel.shareTone(n.sum.share))) }.width(90)
                TableColumn("Падений") { n in Text("\(n.falls)").monospacedDigit() }.width(65)
                TableColumn("Простой") { n in Text(n.down > 0 ? MonitorModel.duration(n.down) : "—").monospacedDigit() }.width(100)
                TableColumn("Проверялся") { n in Text("\((n.watched * 100).fmt(0)) %").monospacedDigit().foregroundStyle(n.watched < 0.9 ? .orange : .primary) }.width(80)
            }
            .overlay { if list.isEmpty { Text("За этот период проверок не было").foregroundStyle(.secondary) } }
            Bar {
                Text(p.dates).foregroundStyle(.secondary)
                Spacer()
                if !Platform.isPhone { Button("Открыть в браузере") { ReportExporter.open(title: title, report: model.monthReport(p)) }.disabled(list.isEmpty) }
                Button("Сохранить PDF…") { ReportExporter.save(title: title, report: model.monthReport(p), kind: .pdf) }.disabled(list.isEmpty)
                Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .sheetSize(minWidth: 760, minHeight: 520)
    }
}
