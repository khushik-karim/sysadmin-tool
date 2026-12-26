import SwiftUI

enum HistoryPeriod: String, CaseIterable, Identifiable {
    case day = "Сутки", week = "Неделя", month = "Месяц"
    var id: String { rawValue }
    /// Отрезок графика в секундах и их число.
    var chart: (Double, Int) { switch self { case .day: (600, 144); case .week: (3600, 168); case .month: (6 * 3600, 120) } }
    /// Строка таблицы: час или день.
    var rows: (Double, Int) { switch self { case .day: (3600, 24); case .week: (86400, 7); case .month: (86400, 30) } }
}

/// История узла: доступность за сутки, неделю и месяц, график отклика, таблица по часам или дням.
struct MonitorHistorySheet: View {
    @ObservedObject var model: MonitorModel
    let target: MonitorTarget
    @Environment(\.dismiss) private var dismiss
    @State private var period = HistoryPeriod.day

    private struct Row: Identifiable { let id: Int; let b: MonitorHistory.Bucket; let falls: Int }

    static func color(_ share: Double?) -> Color {
        guard let s = share else { return .gray.opacity(0.25) }
        return s >= 0.999 ? .green : s >= 0.95 ? .orange : .red
    }

    var body: some View {
        let h = MonitorHistory.shared
        let sums = [86400.0, 7 * 86400, 30 * 86400].map { h.total(target.id, last: $0) }
        let (cs, cn) = period.chart, (rs, rn) = period.rows
        let falls = model.outages.filter { $0.target == target.id }
        let rows = h.series(target.id, seconds: rs, count: rn).enumerated().filter { $0.element.total > 0 }.reversed().map { i, b in
            Row(id: i, b: b, falls: falls.filter { $0.start >= b.start && $0.start < b.start.addingTimeInterval(rs) }.count)
        }
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("История: \(target.label)").font(.title2.bold()).lineLimit(1)
                if let c = target.comment { Text(c).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                Picker("", selection: $period) { ForEach(HistoryPeriod.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            HStack(spacing: 10) {
                StatCard(title: "Доступность за сутки", value: MonitorHistory.percent(sums[0].share))
                StatCard(title: "За 7 дней", value: MonitorHistory.percent(sums[1].share))
                StatCard(title: "За 30 дней", value: MonitorHistory.percent(sums[2].share))
                StatCard(title: "Средний отклик, 30 дней", value: sums[2].avg.map { "\($0.fmt()) мс" } ?? "—")
            }
            HistoryChart(buckets: h.series(target.id, seconds: cs, count: cn), daily: period != .day).frame(height: 210)
            Table(rows) {
                TableColumn(period == .day ? "Час" : "День") { r in
                    Text(period == .day ? HistoryChart.text(r.b.start, "HH:mm") : HistoryChart.text(r.b.start, "dd.MM, EE")).monospacedDigit()
                }
                TableColumn("Доступность") { r in
                    HStack(spacing: 6) {
                        Circle().fill(Self.color(r.b.share)).frame(width: 8, height: 8)
                        Text(MonitorHistory.percent(r.b.share)).monospacedDigit()
                    }
                }
                TableColumn("Средний отклик") { r in Text(r.b.avg.map { "\($0.fmt()) мс" } ?? "—").monospacedDigit() }
                TableColumn("Наибольший") { r in Text(r.b.ok > 0 ? "\(r.b.max.fmt()) мс" : "—").monospacedDigit() }
                TableColumn("Проверок") { r in Text("\(r.b.total)").monospacedDigit() }
                TableColumn("Падений") { r in Text(r.falls > 0 ? "\(r.falls)" : "—").monospacedDigit() }
            }
            .overlay { if rows.isEmpty { Text("За этот период проверок не было").foregroundStyle(.secondary) } }
            HStack {
                Text("Доступность — доля удачных проверок. Время на паузе и когда мониторинг не работал не учитывается.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 820, minHeight: 600)
    }
}

/// Линия среднего отклика, под ней полоса доступности; при наведении — подробности отрезка.
struct HistoryChart: View {
    let buckets: [MonitorHistory.Bucket]
    let daily: Bool
    @State private var hover: Int?

    static func text(_ d: Date, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = format
        return f.string(from: d)
    }

    static func niceCeil(_ v: Double) -> Double {
        guard v > 0 else { return 1 }
        let e = pow(10, floor(log10(v)))
        return [1, 2, 2.5, 5, 10].map { $0 * e }.first { $0 >= v } ?? 10 * e
    }

    private let left = 52.0, bottom = 40.0, top = 8.0

    var body: some View {
        GeometryReader { g in
            let step = (g.size.width - left) / Double(max(1, buckets.count))
            Canvas { ctx, size in
                let plot = size.height - top - bottom
                let peak = Self.niceCeil(max(1, buckets.compactMap(\.avg).max() ?? 1))
                func label(_ s: String) -> GraphicsContext.ResolvedText { ctx.resolve(Text(s).font(.system(size: 10)).foregroundStyle(.secondary)) }
                for i in 0...4 {
                    let y = top + plot * Double(i) / 4
                    ctx.stroke(Path { $0.move(to: CGPoint(x: left, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }, with: .color(.gray.opacity(0.2)), lineWidth: 1)
                    let v = peak * Double(4 - i) / 4
                    ctx.draw(label(v.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US"))) + (i == 0 ? " мс" : "")), at: CGPoint(x: left - 6, y: y), anchor: .trailing)
                }
                var line = Path(), open = false
                for (i, b) in buckets.enumerated() {
                    let x = left + step * (Double(i) + 0.5)
                    ctx.fill(Path(CGRect(x: left + step * Double(i), y: top + plot + 8, width: max(1, step - (step > 4 ? 1 : 0)), height: 8)), with: .color(MonitorHistorySheet.color(b.share)))
                    guard let a = b.avg else { open = false; continue }
                    let p = CGPoint(x: x, y: top + plot * (1 - a / peak))
                    if open { line.addLine(to: p) } else { line.move(to: p) }
                    if !open, i + 1 == buckets.count || buckets[i + 1].avg == nil {
                        ctx.fill(Path(ellipseIn: CGRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4)), with: .color(.accentColor))
                    }
                    open = true
                }
                ctx.stroke(line, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                for k in 0...4 {
                    let i = min(buckets.count - 1, buckets.count * k / 4)
                    guard i >= 0 else { break }
                    let t = label(Self.text(buckets[i].start, daily ? "dd.MM" : "HH:mm"))
                    ctx.draw(t, at: CGPoint(x: k == 4 ? size.width : left + step * Double(i), y: size.height - 8), anchor: k == 0 ? .leading : k == 4 ? .trailing : .center)
                }
                if let hover, buckets.indices.contains(hover) {
                    let x = left + step * (Double(hover) + 0.5)
                    ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: top)); $0.addLine(to: CGPoint(x: x, y: top + plot + 16)) }, with: .color(.primary.opacity(0.5)), lineWidth: 1)
                }
            }
            .onContinuousHover { p in
                if case .active(let at) = p, at.x >= left { hover = min(buckets.count - 1, Int((at.x - left) / step)) } else { hover = nil }
            }
            .overlay(alignment: .topLeading) {
                if let hover, buckets.indices.contains(hover) {
                    let b = buckets[hover], x = left + step * Double(hover)
                    Text(tip(b)).font(.caption).monospacedDigit().padding(6)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                        .fixedSize()
                        .offset(x: x > g.size.width / 2 ? x - 190 : x + 14, y: 10)
                        .allowsHitTesting(false)
                }
            }
        }
        .accessibilityLabel("График отклика и доступности; те же данные в таблице ниже")
    }

    private func tip(_ b: MonitorHistory.Bucket) -> String {
        let head = "\(Self.text(b.start, "dd.MM HH:mm")) – \(Self.text(b.start.addingTimeInterval(b.seconds), "HH:mm"))"
        guard b.total > 0 else { return head + "\nпроверок не было" }
        return head + "\nотклик \(b.avg.map { "\($0.fmt()) мс" } ?? "—")" + (b.ok > 0 ? ", до \(b.max.fmt()) мс" : "")
            + "\nдоступность \(MonitorHistory.percent(b.share)) (\(b.ok) из \(b.total))"
    }
}
