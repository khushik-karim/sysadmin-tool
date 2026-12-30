import SwiftUI

// MARK: - Списки

struct DNSBLZone: Hashable {
    let name: String
    let zone: String
    let forDomains: Bool
}

enum DNSBL {
    /// Проверены вручную: отвечают на тестовую запись 127.0.0.2 (декабрь 2026).
    static let ipLists: [DNSBLZone] = [
        .init(name: "Spamhaus ZEN", zone: "zen.spamhaus.org", forDomains: false),
        .init(name: "SpamCop", zone: "bl.spamcop.net", forDomains: false),
        .init(name: "Barracuda", zone: "b.barracudacentral.org", forDomains: false),
        .init(name: "UCEPROTECT L1", zone: "dnsbl-1.uceprotect.net", forDomains: false),
        .init(name: "PSBL", zone: "psbl.surriel.com", forDomains: false),
        .init(name: "Mailspike", zone: "bl.mailspike.net", forDomains: false),
        .init(name: "SpamRATS", zone: "all.spamrats.com", forDomains: false),
        .init(name: "Blocklist.de", zone: "bl.blocklist.de", forDomains: false),
        .init(name: "DroneBL", zone: "dnsbl.dronebl.org", forDomains: false),
        .init(name: "GBUdb", zone: "truncate.gbudb.net", forDomains: false),
        .init(name: "JustSpam", zone: "dnsbl.justspam.org", forDomains: false),
        .init(name: "s5h.net", zone: "all.s5h.net", forDomains: false),
        .init(name: "0spam", zone: "bl.0spam.org", forDomains: false),
        .init(name: "SPFBL", zone: "dnsbl.spfbl.net", forDomains: false),
        .init(name: "NordSpam", zone: "bl.nordspam.com", forDomains: false),
    ]

    static let domainLists: [DNSBLZone] = [
        .init(name: "Spamhaus DBL", zone: "dbl.spamhaus.org", forDomains: true),
        .init(name: "SURBL", zone: "multi.surbl.org", forDomains: true),
        .init(name: "NordSpam DBL", zone: "dbl.nordspam.com", forDomains: true),
    ]

    enum State: Int, Comparable {
        case clean, info, refused, error, listed
        static func < (a: State, b: State) -> Bool { a.rawValue < b.rawValue }
    }

    /// Разбор ответа списка: внесён ли адрес, или сервис отклонил запрос.
    static func interpret(zone: String, codes: [String]) -> (State, String) {
        guard !codes.isEmpty else { return (.clean, "не найден") }
        if codes.contains(where: { $0.hasPrefix("127.255.255.") }) || (zone == "dbl.spamhaus.org" && codes.contains("127.0.1.255")) {
            return (.refused, "сервис отклонил запрос: он не отвечает публичным DNS-серверам или превышен лимит")
        }
        if zone == "multi.surbl.org", codes == ["127.0.0.1"] {
            return (.refused, "сервис отклонил запрос с этого DNS-сервера")
        }
        if zone == "zen.spamhaus.org" {
            let parts = codes.compactMap { c -> (String, State)? in
                switch c {
                case "127.0.0.2": ("SBL — источник спама", .listed)
                case "127.0.0.3": ("CSS — рассылка спама", .listed)
                case "127.0.0.4", "127.0.0.5", "127.0.0.6", "127.0.0.7": ("XBL — заражённый узел или прокси", .listed)
                case "127.0.0.9": ("DROP — сеть злоумышленников", .listed)
                case "127.0.0.10", "127.0.0.11": ("PBL — адрес из диапазона, откуда почту отправлять не должны (обычно домашний или динамический)", .info)
                default: nil
                }
            }
            if !parts.isEmpty {
                let worst = parts.map(\.1).max()!
                return (worst, Array(Set(parts.map(\.0))).sorted().joined(separator: "; "))
            }
        }
        guard codes.allSatisfy({ $0.hasPrefix("127.") }) else {
            return (.error, "непонятный ответ: \(codes.joined(separator: ", "))")
        }
        return (.listed, "в списке (\(codes.joined(separator: ", ")))")
    }

    static func reversed(_ ip: String) -> String {
        ip.split(separator: ".").reversed().joined(separator: ".")
    }
}

struct DNSBLResult: Identifiable {
    let id = UUID()
    let list: DNSBLZone
    var state: DNSBL.State
    var detail: String
    var reason = ""
}

struct DNSBLTarget: Identifiable {
    let id = UUID()
    let value: String      // IP или домен
    let origin: String     // откуда взят: «A домена», «MX mx1.example.com»
    var results: [DNSBLResult] = []

    var listedCount: Int { results.filter { $0.state == .listed }.count }
}

// MARK: - Модель

@MainActor
final class DNSBLModel: ObservableObject {
    @Published var input = "gmail.com"
    @Published var targets: [DNSBLTarget] = []
    @Published var running = false
    @Published var status: String?
    @Published var done = 0
    @Published var total = 0

    var listed: Int { targets.reduce(0) { $0 + $1.listedCount } }
    var refused: Int { targets.reduce(0) { $0 + $1.results.filter { $0.state == .refused }.count } }

    func run() async {
        guard var q = Validator.host(input) else { status = "Введите домен или IPv4-адрес"; return }
        if let at = q.lastIndex(of: "@") { q = String(q[q.index(after: at)...]) }
        q = q.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        running = true
        targets = []
        status = "Определяю адреса…"
        let start = Date()

        var list: [DNSBLTarget] = []
        if Validator.isIPv6(q) {
            status = "IPv6 почти не поддерживается спам-списками: проверьте IPv4-адрес сервера"
            running = false
            return
        } else if Validator.isIPv4(q) {
            list.append(DNSBLTarget(value: q, origin: "адрес"))
        } else {
            list.append(DNSBLTarget(value: q, origin: "домен"))
            var seen = Set<String>()
            for ip in await MailDNS.ipv4(q).prefix(2) where seen.insert(ip).inserted {
                list.append(DNSBLTarget(value: ip, origin: "A-запись \(q)"))
            }
            let mx = await MailDNS.query(q, "MX").compactMap { l -> String? in
                let p = l.split(separator: " ")
                return p.count == 2 ? String(p[1]).trimmingCharacters(in: CharacterSet(charactersIn: ".")) : nil
            }.filter { !$0.isEmpty }
            for host in mx.prefix(4) {
                for ip in await MailDNS.ipv4(host).prefix(1) where seen.insert(ip).inserted {
                    list.append(DNSBLTarget(value: ip, origin: "MX \(host)"))
                }
            }
            if list.count == 1, mx.isEmpty, await MailDNS.query(q, "SOA").isEmpty, await MailDNS.query(q, "NS").isEmpty {
                status = "Домен \(q) не найден в DNS"
                running = false
                return
            }
        }

        for i in list.indices {
            let zones = Validator.isIPv4(list[i].value) ? DNSBL.ipLists : DNSBL.domainLists
            list[i].results = zones.map { DNSBLResult(list: $0, state: .info, detail: "…") }
        }
        targets = list
        total = list.reduce(0) { $0 + $1.results.count }
        done = 0
        status = "Проверяю \(list.count) адресов по спискам…"

        // Не больше 16 одновременных запросов к DNS.
        let jobs = list.enumerated().flatMap { ti, t in t.results.indices.map { (ti, $0, t.value, t.results[$0].list) } }
        await withTaskGroup(of: (Int, Int, DNSBL.State, String, String).self) { group in
            var next = 0
            func add() {
                guard next < jobs.count else { return }
                let (ti, ri, value, zone) = jobs[next]
                next += 1
                group.addTask {
                    let name = (Validator.isIPv4(value) ? DNSBL.reversed(value) : value) + "." + zone.zone
                    let codes = await MailDNS.ipv4(name)
                    let (state, detail) = DNSBL.interpret(zone: zone.zone, codes: codes)
                    var reason = ""
                    if state == .listed { reason = await MailDNS.txt(name).first ?? "" }
                    return (ti, ri, state, detail, reason)
                }
            }
            for _ in 0..<16 { add() }
            for await (ti, ri, state, detail, reason) in group {
                targets[ti].results[ri].state = state
                targets[ti].results[ri].detail = detail
                targets[ti].results[ri].reason = reason
                done += 1
                add()
            }
        }
        for i in targets.indices { targets[i].results.sort { $0.state != $1.state ? $0.state > $1.state : $0.list.name < $1.list.name } }
        let secs = Date().timeIntervalSince(start)
        status = "\(q): проверено за \(secs.fmt()) с"
        running = false
    }

    var report: Report {
        guard !targets.isEmpty else { return Report() }
        var r = Report("Проверка: \(input)")
        let listed = targets.reduce(0) { $0 + $1.listedCount }
        r.metrics([
            RMetric("Адресов проверено", "\(targets.count)"),
            RMetric("Попаданий в списки", "\(listed)", listed > 0 ? .bad : .good),
        ])
        if let s = status { r.notes([(listed > 0 ? .bad : .good, s)]) }
        for t in targets {
            r.heading("\(t.value) — \(t.origin)", t.listedCount > 0 ? "В списках: \(t.listedCount)" : "Ни в одном списке")
            r.table(["Список", "Зона", "Результат", "Подробности"], t.results.map { x in
                let (word, tone): (String, RTone) = switch x.state {
                case .listed: ("в списке", .bad)
                case .clean: ("чисто", .good)
                case .info: ("инфо", .accent)
                case .refused: ("отказ", .warn)
                case .error: ("ошибка", .warn)
                }
                return [RCell(x.list.name), RCell(x.list.zone, .muted, mono: true), RCell(word, tone),
                        RCell(x.detail + (x.reason.isEmpty ? "" : " — \(x.reason)"))]
            })
        }
        return r
    }
}

// MARK: - UI

struct DNSBLView: View {
    @ObservedObject var model: DNSBLModel

    var body: some View {
        ToolPage(tool: .dnsbl, subtitle: "Не попал ли почтовый сервер или домен в чёрные списки спама", report: { model.report }) {
            Bar {
                TextField("домен, адрес почты или IPv4", text: $model.input)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit { go() }
                RunButton(isRunning: model.running, startTitle: "Проверить", start: go, stop: {})
                    .disabled(model.running)
            }
            if let s = model.status { Text(s).foregroundStyle(.secondary) }
            if model.running, model.total > 0 {
                ProgressView(value: Double(model.done), total: Double(model.total))
            }
            if !model.targets.isEmpty {
                Bar(spacing: 10) {
                    StatCard(title: "Адресов и доменов", value: "\(model.targets.count)")
                    StatCard(title: "Списков", value: "\(DNSBL.ipLists.count) + \(DNSBL.domainLists.count) для доменов")
                    StatCard(title: "Попаданий", value: "\(model.listed)",
                             color: model.listed > 0 ? .red : .green, icon: model.listed > 0 ? "exclamationmark.octagon.fill" : "checkmark.circle.fill")
                    StatCard(title: "Отказали в проверке", value: "\(model.refused)", color: model.refused > 0 ? .orange : .primary)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.targets) { t in targetCard(t) }
                        Text("Некоторые списки (например Spamhaus) не отвечают на запросы через публичные DNS-серверы Google, Cloudflare и т.п. В таком случае они отмечены как «отказ», а не как чистые.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func go() { Task { await model.run() } }

    private func targetCard(_ t: DNSBLTarget) -> some View {
        Card {
            HStack {
                Text(t.value).font(.system(.headline, design: .monospaced)).textSelection(.enabled)
                Text(t.origin).foregroundStyle(.secondary)
                Spacer()
                if !model.running {
                    Text(t.listedCount > 0 ? "в \(t.listedCount) списках" : "чисто")
                        .foregroundStyle(t.listedCount > 0 ? .red : .green)
                }
            }
            ForEach(t.results) { r in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: icon(r.state)).foregroundStyle(color(r.state))
                    Text(r.list.name).frame(width: 130, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.detail).foregroundStyle(r.state == .clean ? .secondary : .primary)
                        if !r.reason.isEmpty {
                            Text(r.reason).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    Spacer()
                    if !Platform.isPhone { Text(r.list.zone).font(.caption.monospaced()).foregroundStyle(.tertiary) }
                }
            }
        }
    }

    private func icon(_ s: DNSBL.State) -> String {
        switch s {
        case .clean: "checkmark.circle.fill"
        case .info: "info.circle.fill"
        case .refused: "questionmark.circle.fill"
        case .error: "exclamationmark.circle.fill"
        case .listed: "xmark.octagon.fill"
        }
    }

    private func color(_ s: DNSBL.State) -> Color {
        switch s {
        case .clean: .green
        case .info: .blue
        case .refused, .error: .orange
        case .listed: .red
        }
    }
}
