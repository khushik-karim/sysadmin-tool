import SwiftUI

/// Публичный резолвер. Страна — по оператору: anycast-серверы отвечают из ближайшего к вам узла.
struct PublicResolver: Hashable {
    let name: String
    let ip: String
    let country: String
    let flag: String

    /// Проверены вручную: отвечают на запросы (декабрь 2026).
    static let all: [PublicResolver] = [
        .init(name: "Google", ip: "8.8.8.8", country: "США", flag: "🇺🇸"),
        .init(name: "Cloudflare", ip: "1.1.1.1", country: "США", flag: "🇺🇸"),
        .init(name: "Quad9", ip: "9.9.9.9", country: "Швейцария", flag: "🇨🇭"),
        .init(name: "OpenDNS", ip: "208.67.222.222", country: "США", flag: "🇺🇸"),
        .init(name: "Level3 / Lumen", ip: "4.2.2.1", country: "США", flag: "🇺🇸"),
        .init(name: "UltraDNS", ip: "156.154.70.1", country: "США", flag: "🇺🇸"),
        .init(name: "Verisign", ip: "64.6.64.6", country: "США", flag: "🇺🇸"),
        .init(name: "Comodo", ip: "8.26.56.26", country: "США", flag: "🇺🇸"),
        .init(name: "Hurricane Electric", ip: "74.82.42.42", country: "США", flag: "🇺🇸"),
        .init(name: "CleanBrowsing", ip: "185.228.168.9", country: "США", flag: "🇺🇸"),
        .init(name: "Control D", ip: "76.76.2.0", country: "Канада", flag: "🇨🇦"),
        .init(name: "UOL", ip: "200.221.11.100", country: "Бразилия", flag: "🇧🇷"),
        .init(name: "AdGuard", ip: "94.140.14.14", country: "Кипр", flag: "🇨🇾"),
        .init(name: "DNS.Watch", ip: "84.200.69.80", country: "Германия", flag: "🇩🇪"),
        .init(name: "SafeDNS", ip: "195.46.39.39", country: "Европа", flag: "🇪🇺"),
        .init(name: "Яндекс", ip: "77.88.8.8", country: "Россия", flag: "🇷🇺"),
        .init(name: "KT", ip: "168.126.63.1", country: "Южная Корея", flag: "🇰🇷"),
        .init(name: "Quad101", ip: "101.101.101.101", country: "Тайвань", flag: "🇹🇼"),
        .init(name: "AliDNS", ip: "223.5.5.5", country: "Китай", flag: "🇨🇳"),
        .init(name: "DNSPod (Tencent)", ip: "119.29.29.29", country: "Китай", flag: "🇨🇳"),
        .init(name: "Baidu", ip: "180.76.76.76", country: "Китай", flag: "🇨🇳"),
    ]
}

struct PropagationRow: Identifiable {
    var id: String { resolver.ip }
    let resolver: PublicResolver
    var answers: [String] = []
    var ttl: Int?
    var ms: Int?
    var status = "…"
    var done = false

    /// Ответ без учёта порядка записей — по нему сравниваем серверы.
    var key: String { answers.isEmpty ? "∅ \(status)" : answers.sorted().joined(separator: "\n") }
    var ok: Bool { status == "NOERROR" }
}

@MainActor
final class PropagationModel: ObservableObject {
    @Published var name = "example.com"
    @Published var type = "A"
    @Published var rows: [PropagationRow] = []
    @Published var running = false
    @Published var status: String?

    static let types = ["A", "AAAA", "CNAME", "MX", "NS", "TXT", "SOA", "CAA", "SRV", "PTR"]

    /// Варианты ответа, от самого частого к редкому.
    var groups: [(key: String, count: Int)] {
        var counts: [String: Int] = [:]
        for r in rows where r.done && r.ok { counts[r.key, default: 0] += 1 }
        return counts.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 }
    }

    var majorityKey: String? { groups.first?.key }

    func groupIndex(_ r: PropagationRow) -> Int? {
        guard r.ok else { return nil }
        return groups.firstIndex { $0.key == r.key }
    }

    func run() async {
        guard let n = Validator.host(name) else { status = "Некорректное имя"; return }
        running = true
        status = nil
        rows = PublicResolver.all.map { PropagationRow(resolver: $0) }
        let t = type
        let start = Date()
        await withTaskGroup(of: (Int, PropagationRow).self) { group in
            for (i, r) in rows.enumerated() {
                group.addTask {
                    var args = ["@\(r.resolver.ip)"]
                    if t == "PTR", Validator.isIPv4(n) || Validator.isIPv6(n) { args += ["-x", n] } else { args += [n, t] }
                    args += ["+time=3", "+tries=2", "+noall", "+answer", "+comments", "+stats"]
                    let out = await Shell.run("/usr/bin/dig", args)
                    let p = DNSModel.parse(out.output)
                    var row = r
                    // В ответе могут быть CNAME по пути: показываем записи запрошенного типа, если они есть.
                    let typed = p.records.filter { $0.type == t || t == "PTR" }
                    let recs = typed.isEmpty ? p.records : typed
                    row.answers = recs.map { $0.type == t ? $0.data : "\($0.type) \($0.data)" }
                    row.ttl = recs.map(\.ttl).min()
                    row.ms = p.time
                    row.status = p.status ?? "нет ответа"
                    row.done = true
                    return (i, row)
                }
            }
            for await (i, row) in group { rows[i] = row }
        }
        let ok = rows.filter(\.ok).count
        let g = groups
        let agree = g.first?.count ?? 0
        status = "\(n) \(t): ответили \(ok) из \(rows.count) за \(Date().timeIntervalSince(start).fmt()) с · "
            + (g.count <= 1 ? "ответ везде одинаковый" : "вариантов ответа: \(g.count), основной у \(agree)")
        running = false
    }

    var report: Report {
        guard !rows.isEmpty else { return Report() }
        var r = Report("\(name) · \(type)")
        let done = rows.filter(\.done)
        let agree = groups.first?.count ?? 0
        r.metrics([
            RMetric("Серверов", "\(rows.count)"),
            RMetric("Ответили", "\(done.filter(\.ok).count)"),
            RMetric("Вариантов ответа", "\(groups.count)", groups.count > 1 ? .warn : .good),
            RMetric("С большинством", "\(agree) из \(done.count)", agree == done.count ? .good : .warn),
        ])
        if let s = status { r.text(s) }
        if !groups.isEmpty {
            r.heading("Варианты ответа")
            r.table(["Вариант", ">Серверов", "Ответ"], groups.enumerated().map { i, g in
                [RCell("\(i + 1)", i == 0 ? .good : .warn), RCell("\(g.count)"), RCell(g.key, mono: true)]
            })
        }
        r.heading("По серверам")
        r.table(["Сервер", "Адрес", "Страна", "Ответ", ">TTL", ">Время"], rows.map { x in
            let v = groupIndex(x).map { "вариант \($0 + 1)" } ?? x.status
            return [RCell(x.resolver.name), RCell(x.resolver.ip, mono: true), RCell(x.resolver.country),
                    RCell(v, groupIndex(x) == 0 ? .good : x.ok ? .warn : .bad),
                    RCell(x.ttl.map(String.init) ?? "—"), RCell(x.ms.map { "\($0) мс" } ?? "—")]
        })
        return r
    }
}

struct PropagationView: View {
    @ObservedObject var model: PropagationModel

    private static let palette: [Color] = [.green, .orange, .purple, .pink, .teal, .yellow]

    var body: some View {
        ToolPage(tool: .propagation, subtitle: "Одна запись у \(PublicResolver.all.count) публичных DNS-серверов в разных странах: обновилась ли она везде",
                 report: { model.report }) {
            HStack {
                TextField("домен", text: $model.name)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit { go() }
                Picker("Тип", selection: $model.type) {
                    ForEach(PropagationModel.types, id: \.self) { Text($0) }
                }
                .frame(width: 120)
                RunButton(isRunning: model.running, startTitle: "Проверить", start: go, stop: {})
                    .disabled(model.running)
            }
            if let s = model.status { Text(s).foregroundStyle(.secondary) }
            let groups = model.groups
            if groups.count > 1 {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(groups.enumerated()), id: \.offset) { i, g in
                        HStack(alignment: .firstTextBaseline) {
                            Circle().fill(Self.palette[i % Self.palette.count]).frame(width: 9, height: 9)
                            Text("Вариант \(i + 1) — \(g.count) серв.:").bold()
                            Text(g.key.replacingOccurrences(of: "\n", with: ", "))
                                .font(.system(.callout, design: .monospaced)).lineLimit(2).textSelection(.enabled)
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            }
            Table(model.rows) {
                TableColumn("Сервер") { r in
                    HStack(spacing: 6) {
                        Text(r.resolver.flag)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(r.resolver.name)
                            Text("\(r.resolver.ip) · \(r.resolver.country)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .width(min: 170, ideal: 210)
                TableColumn("Ответ") { r in
                    HStack(alignment: .top, spacing: 6) {
                        if let g = model.groupIndex(r), groups.count > 1 {
                            Circle().fill(Self.palette[g % Self.palette.count]).frame(width: 9, height: 9).padding(.top, 4)
                        }
                        if !r.done {
                            ProgressView().controlSize(.small)
                        } else if r.answers.isEmpty {
                            Text(r.ok ? "нет записей" : r.status).foregroundStyle(r.ok ? Color.secondary : Color.red)
                        } else {
                            Text(r.answers.joined(separator: "\n"))
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }
                TableColumn("TTL") { r in Text(r.ttl.map(String.init) ?? "—").monospacedDigit() }.width(60)
                TableColumn("Время") { r in Text(r.ms.map { "\($0) мс" } ?? "—").monospacedDigit() }.width(70)
            }
            Text("Страна указана по оператору: крупные сервисы работают через anycast и отвечают из ближайшего к вам узла. Разные ответы сразу после смены записи — нормально: серверы держат старое значение до истечения TTL.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func go() { Task { await model.run() } }
}
