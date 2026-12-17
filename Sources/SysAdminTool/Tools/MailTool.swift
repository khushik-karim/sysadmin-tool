import SwiftUI

// MARK: - Результаты

enum CheckLevel: Int, Comparable {
    case ok, info, warn, fail
    static func < (a: CheckLevel, b: CheckLevel) -> Bool { a.rawValue < b.rawValue }

    var icon: String {
        switch self {
        case .ok: "checkmark.circle.fill"
        case .info: "info.circle.fill"
        case .warn: "exclamationmark.triangle.fill"
        case .fail: "xmark.octagon.fill"
        }
    }

    var color: Color {
        switch self {
        case .ok: .green
        case .info: .blue
        case .warn: .orange
        case .fail: .red
        }
    }

    var word: String {
        switch self {
        case .ok: "в порядке"
        case .info: "в порядке"
        case .warn: "есть замечания"
        case .fail: "проблема"
        }
    }
}

struct MailCheck: Identifiable {
    let id = UUID()
    let section: MailSection
    let level: CheckLevel
    let title: String
    var detail = ""
}

enum MailSection: String, CaseIterable {
    case mx = "MX"
    case spf = "SPF"
    case dkim = "DKIM"
    case dmarc = "DMARC"
    case extra = "Дополнительно"

    var hint: String {
        switch self {
        case .mx: "Почтовые серверы домена"
        case .spf: "Кому разрешено отправлять"
        case .dkim: "Подпись писем"
        case .dmarc: "Политика для подделок"
        case .extra: "MTA-STS, TLS-RPT, BIMI"
        }
    }
}

// MARK: - DNS через dig

enum MailDNS {
    static func query(_ name: String, _ type: String) async -> [String] {
        let r = await Shell.run("/usr/bin/dig", [name, type, "+short", "+time=3", "+tries=2"])
        guard r.status == 0 else { return [] }
        return r.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix(";") }
    }

    /// TXT-записи: каждая строка dig — одна запись из одной или нескольких строк в кавычках.
    static func txt(_ name: String) async -> [String] {
        await query(name, "TXT").compactMap { line in
            let parts = line.matches(of: #/"((?:[^"\\]|\\.)*)"/#).map { String($0.1) }
            guard !parts.isEmpty else { return nil }   // строки без кавычек — цели CNAME
            return parts.joined().replacingOccurrences(of: #"\""#, with: "\"")
        }
    }

    static func ipv4(_ name: String) async -> [String] {
        await query(name, "A").filter { Validator.isIPv4($0) }
    }

    static func ipv6(_ name: String) async -> [String] {
        await query(name, "AAAA").filter { Validator.isIPv6($0) }
    }

    static func ptr(_ ip: String) async -> String? {
        let r = await Shell.run("/usr/bin/dig", ["-x", ip, "+short", "+time=3", "+tries=2"])
        return r.output.split(separator: "\n").map(String.init).first { $0.hasSuffix(".") }
            .map { String($0.dropLast()) }
    }
}

// MARK: - Проверки

enum MailAnalyzer {
    static let dkimSelectors = [
        "default", "google", "selector1", "selector2", "k1", "k2", "k3", "s1", "s2", "dkim", "mail",
        "smtp", "mx", "sig1", "key1", "dk", "zoho", "yandex", "mailru", "protonmail", "fm1", "fm2",
        "mandrill", "sendgrid", "smtpapi", "everlytickey1", "mxvault", "pm", "cm", "20230601", "20221208",
    ]

    static func mx(_ domain: String) async -> [MailCheck] {
        let lines = await MailDNS.query(domain, "MX")
        let mx = lines.compactMap { l -> (pref: Int, host: String)? in
            let p = l.split(separator: " ")
            guard p.count == 2, let pref = Int(p[0]) else { return nil }
            return (pref, String(p[1]).trimmingCharacters(in: CharacterSet(charactersIn: ".")))
        }.sorted { $0.pref < $1.pref }

        if mx.count == 1, mx[0].host.isEmpty {
            return [MailCheck(section: .mx, level: .info, title: "Null MX: домен явно не принимает почту (RFC 7505)")]
        }
        if mx.isEmpty {
            let a = await MailDNS.ipv4(domain)
            if a.isEmpty {
                return [MailCheck(section: .mx, level: .fail, title: "Нет MX-записей: почта на этот домен не доставляется")]
            }
            return [MailCheck(section: .mx, level: .warn, title: "Нет MX-записей",
                              detail: "Почту будут доставлять на A-запись домена (\(a.joined(separator: ", "))). Лучше явно указать MX.")]
        }

        var out = [MailCheck(section: .mx, level: .ok, title: "Почтовых серверов: \(mx.count)",
                             detail: mx.map { "\($0.pref) \($0.host)" }.joined(separator: "\n"))]
        let hosts = Array(mx.prefix(6))
        let results = await withTaskGroup(of: (Int, MailCheck).self) { group in
            for (i, m) in hosts.enumerated() {
                group.addTask { (i, await checkMXHost(m.host)) }
            }
            var r: [(Int, MailCheck)] = []
            for await x in group { r.append(x) }
            return r.sorted { $0.0 < $1.0 }.map(\.1)
        }
        out += results
        if mx.count > hosts.count {
            out.append(MailCheck(section: .mx, level: .info, title: "Проверены первые \(hosts.count) из \(mx.count) серверов"))
        }
        return out
    }

    private static func checkMXHost(_ host: String) async -> MailCheck {
        if Validator.isIPv4(host) || Validator.isIPv6(host) {
            return MailCheck(section: .mx, level: .fail, title: "\(host): в MX указан IP-адрес",
                             detail: "По RFC 5321 в MX должно быть имя хоста, а не адрес.")
        }
        async let v4 = MailDNS.ipv4(host)
        async let v6 = MailDNS.ipv6(host)
        let (a, aaaa) = await (v4, v6)
        guard let ip = a.first else {
            if aaaa.isEmpty {
                return MailCheck(section: .mx, level: .fail, title: "\(host) не разрешается в IP-адрес")
            }
            return MailCheck(section: .mx, level: .ok, title: "\(host)", detail: "IPv6: \(aaaa.joined(separator: ", "))")
        }
        let addrs = (a + aaaa).joined(separator: ", ")
        guard let ptr = await MailDNS.ptr(ip) else {
            return MailCheck(section: .mx, level: .warn, title: "\(host): у \(ip) нет PTR-записи",
                             detail: "Адреса: \(addrs)\nБез обратной записи часть серверов отклоняет почту от этого узла.")
        }
        let forward = await MailDNS.ipv4(ptr)
        if forward.contains(ip) {
            return MailCheck(section: .mx, level: .ok, title: "\(host)", detail: "Адреса: \(addrs)\nPTR \(ip) → \(ptr) ✓")
        }
        return MailCheck(section: .mx, level: .info, title: "\(host): PTR не совпадает с прямой записью",
                         detail: "Адреса: \(addrs)\nPTR \(ip) → \(ptr), но \(ptr) → \(forward.isEmpty ? "нет адреса" : forward.joined(separator: ", "))")
    }

    // SPF

    private static func spfRecords(_ domain: String) async -> [String] {
        await MailDNS.txt(domain).filter { $0.lowercased() == "v=spf1" || $0.lowercased().hasPrefix("v=spf1 ") }
    }

    static func spf(_ domain: String) async -> [MailCheck] {
        let recs = await spfRecords(domain)
        guard let rec = recs.first else {
            return [MailCheck(section: .spf, level: .fail, title: "SPF не настроен",
                              detail: "Любой сервер может отправлять письма от имени домена. Пример: v=spf1 mx -all")]
        }
        if recs.count > 1 {
            return [MailCheck(section: .spf, level: .fail, title: "Несколько SPF-записей (\(recs.count))",
                              detail: "По RFC 7208 это ошибка: получатели считают SPF недействительным.\n" + recs.joined(separator: "\n"))]
        }
        var out = [MailCheck(section: .spf, level: .ok, title: "Запись SPF найдена", detail: rec)]

        let terms = rec.split(separator: " ").dropFirst().map { $0.lowercased() }
        let allTerm = terms.first { $0.hasSuffix("all") && ["all", "+all", "-all", "~all", "?all"].contains($0) }
        let hasRedirect = terms.contains { $0.hasPrefix("redirect=") }
        switch allTerm {
        case "-all": out.append(MailCheck(section: .spf, level: .ok, title: "Строгая политика -all: остальные серверы отклоняются"))
        case "~all": out.append(MailCheck(section: .spf, level: .ok, title: "Мягкая политика ~all: письма с других серверов помечаются (softfail)"))
        case "?all": out.append(MailCheck(section: .spf, level: .warn, title: "?all — нейтральная политика", detail: "SPF фактически не защищает: используйте ~all или -all."))
        case "all", "+all": out.append(MailCheck(section: .spf, level: .fail, title: "+all разрешает отправку с любого сервера", detail: "Замените на ~all или -all."))
        default:
            if !hasRedirect {
                out.append(MailCheck(section: .spf, level: .warn, title: "Нет завершающего механизма all", detail: "Без него политика для остальных серверов нейтральная. Добавьте ~all или -all."))
            }
        }
        if terms.contains(where: { $0.trimmingCharacters(in: CharacterSet(charactersIn: "+-~?")).hasPrefix("ptr") }) {
            out.append(MailCheck(section: .spf, level: .warn, title: "Механизм ptr устарел", detail: "RFC 7208 не рекомендует ptr: он медленный и ненадёжный."))
        }

        var visited: Set<String> = []
        var problems: [String] = []
        let lookups = await countLookups(domain, record: rec, depth: 0, visited: &visited, problems: &problems)
        if lookups > 10 {
            out.append(MailCheck(section: .spf, level: .fail, title: "DNS-запросов: \(lookups) из 10 допустимых",
                                 detail: "При превышении лимита SPF считается недействительным (permerror). Сократите число include."))
        } else {
            out.append(MailCheck(section: .spf, level: lookups >= 9 ? .warn : .ok,
                                 title: "DNS-запросов при проверке: \(lookups) из 10",
                                 detail: lookups >= 9 ? "Лимит почти исчерпан: новый include может сломать SPF." : ""))
        }
        for p in problems {
            out.append(MailCheck(section: .spf, level: .warn, title: p))
        }
        return out
    }

    /// Считает механизмы, требующие DNS-запроса (RFC 7208, §4.6.4), с учётом вложенных include.
    private static func countLookups(_ domain: String, record: String, depth: Int,
                                     visited: inout Set<String>, problems: inout [String]) async -> Int {
        guard depth < 10, visited.insert(domain.lowercased()).inserted else { return 0 }
        var count = 0
        for raw in record.split(separator: " ").dropFirst() {
            let t = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "+-~?"))
            var nested: String?
            if t.hasPrefix("include:") {
                count += 1
                nested = String(t.dropFirst(8))
            } else if t.hasPrefix("redirect=") {
                count += 1
                nested = String(t.dropFirst(9))
            } else if t == "a" || t.hasPrefix("a:") || t.hasPrefix("a/") || t == "mx" || t.hasPrefix("mx:") || t.hasPrefix("mx/")
                        || t == "ptr" || t.hasPrefix("ptr:") || t.hasPrefix("exists:") {
                count += 1
            }
            guard let target = nested, !target.contains("%"), count <= 20 else { continue }
            let sub = await spfRecords(target)
            if let r = sub.first {
                count += await countLookups(target, record: r, depth: depth + 1, visited: &visited, problems: &problems)
            } else {
                problems.append("\(t): у \(target) нет SPF-записи")
            }
        }
        return count
    }

    // DMARC

    static func dmarc(_ domain: String) async -> [MailCheck] {
        let recs = await MailDNS.txt("_dmarc." + domain).filter { $0.lowercased().hasPrefix("v=dmarc1") }
        guard let rec = recs.first else {
            return [MailCheck(section: .dmarc, level: .fail, title: "DMARC не настроен",
                              detail: "Получатели не знают, что делать с поддельными письмами. Начните с: v=DMARC1; p=none; rua=mailto:dmarc@\(domain)")]
        }
        if recs.count > 1 {
            return [MailCheck(section: .dmarc, level: .fail, title: "Несколько DMARC-записей",
                              detail: "Получатели проигнорируют DMARC.\n" + recs.joined(separator: "\n"))]
        }
        var tags: [String: String] = [:]
        for part in rec.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2 { tags[kv[0].lowercased()] = kv[1] }
        }
        var out = [MailCheck(section: .dmarc, level: .ok, title: "Запись DMARC найдена", detail: rec)]
        switch tags["p"]?.lowercased() {
        case "reject": out.append(MailCheck(section: .dmarc, level: .ok, title: "p=reject: поддельные письма отклоняются"))
        case "quarantine": out.append(MailCheck(section: .dmarc, level: .ok, title: "p=quarantine: поддельные письма попадают в спам"))
        case "none": out.append(MailCheck(section: .dmarc, level: .warn, title: "p=none: только мониторинг",
                                          detail: "Поддельные письма доставляются как обычно. После анализа отчётов переходите на quarantine или reject."))
        default: out.append(MailCheck(section: .dmarc, level: .fail, title: "Нет корректного тега p", detail: "Тег p обязателен: none, quarantine или reject."))
        }
        if let pct = tags["pct"].flatMap(Int.init), pct < 100 {
            out.append(MailCheck(section: .dmarc, level: .warn, title: "pct=\(pct): политика применяется только к \(pct)% писем"))
        }
        if let sp = tags["sp"] {
            out.append(MailCheck(section: .dmarc, level: sp.lowercased() == "none" ? .warn : .info, title: "Для поддоменов: sp=\(sp)"))
        }
        if let rua = tags["rua"] {
            out.append(MailCheck(section: .dmarc, level: .ok, title: "Сводные отчёты приходят", detail: rua))
        } else {
            out.append(MailCheck(section: .dmarc, level: .info, title: "Нет rua: сводные отчёты не собираются",
                                 detail: "Без отчётов не видно, кто отправляет почту от имени домена."))
        }
        return out
    }

    // DKIM

    static func dkim(_ domain: String, extra: String?) async -> [MailCheck] {
        var selectors = dkimSelectors
        if let extra, !extra.isEmpty { selectors.removeAll { $0 == extra }; selectors.insert(extra, at: 0) }
        let found = await withTaskGroup(of: (String, String?).self) { group in
            for s in selectors {
                group.addTask {
                    let recs = await MailDNS.txt("\(s)._domainkey.\(domain)")
                    return (s, recs.first { $0.contains("p=") })
                }
            }
            var r: [(String, String)] = []
            for await (s, rec) in group { if let rec { r.append((s, rec)) } }
            return r.sorted { (selectors.firstIndex(of: $0.0) ?? 0) < (selectors.firstIndex(of: $1.0) ?? 0) }
        }
        guard !found.isEmpty else {
            if let extra, !extra.isEmpty {
                return [MailCheck(section: .dkim, level: .fail, title: "DKIM не найден для селектора «\(extra)»",
                                  detail: "Нет записи \(extra)._domainkey.\(domain), а среди \(selectors.count - 1) распространённых селекторов тоже ничего нет.")]
            }
            return [MailCheck(section: .dkim, level: .warn, title: "DKIM не найден среди \(selectors.count) распространённых селекторов",
                              detail: "Селектор может быть другим: он указан в заголовке DKIM-Signature письма (параметр s=). Введите его в поле «Селектор DKIM».")]
        }
        var out = found.map { sel, rec in
            let key = describeKey(rec)
            return MailCheck(section: .dkim, level: key.level, title: "Селектор «\(sel)»: \(key.text)",
                             detail: rec.count > 140 ? String(rec.prefix(140)) + "…" : rec)
        }
        // Пустой ключ у многих селекторов сразу — это запись *._domainkey: домен явно отказался от DKIM.
        let revoked = out.filter { $0.level == .info }
        if revoked.count > 3 {
            out.removeAll { $0.level == .info }
            out.append(MailCheck(section: .dkim, level: .info,
                                 title: "Пустые ключи у \(revoked.count) селекторов",
                                 detail: "Похоже на запись *._domainkey с p=: домен явно отключил DKIM-подписи."))
        }
        if out.allSatisfy({ $0.level == .info }) {
            out.insert(MailCheck(section: .dkim, level: .warn, title: "Найдены только отозванные ключи",
                                 detail: "Действующий селектор может быть другим: он указан в заголовке DKIM-Signature письма (параметр s=)."), at: 0)
        }
        return out
    }

    private static func describeKey(_ rec: String) -> (level: CheckLevel, text: String) {
        var tags: [String: String] = [:]
        for part in rec.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2 { tags[kv[0].lowercased()] = kv[1].replacingOccurrences(of: " ", with: "") }
            else if kv.count == 1, kv[0].lowercased() == "p" { tags["p"] = "" }
        }
        let p = tags["p"] ?? ""
        if p.isEmpty { return (.info, "ключ отозван (пустой p=) — обычно это старый ключ после ротации") }
        if tags["k"]?.lowercased() == "ed25519" { return (.ok, "ключ Ed25519") }
        let bytes = Data(base64Encoded: p)?.count ?? p.count * 3 / 4
        // Размер SubjectPublicKeyInfo: ~162 байта для RSA-1024, ~294 для 2048, ~550 для 4096.
        let bits = bytes < 140 ? 512 : bytes < 200 ? 1024 : bytes < 420 ? 2048 : 4096
        if bits <= 1024 { return (.warn, "ключ RSA \(bits) бит — рекомендуется 2048") }
        return (.ok, "ключ RSA \(bits) бит")
    }

    // MTA-STS, TLS-RPT, BIMI

    static func extras(_ domain: String) async -> [MailCheck] {
        async let sts = MailDNS.txt("_mta-sts." + domain)
        async let rpt = MailDNS.txt("_smtp._tls." + domain)
        async let bimi = MailDNS.txt("default._bimi." + domain)
        let (s, r, b) = await (sts, rpt, bimi)
        var out: [MailCheck] = []
        if let rec = s.first(where: { $0.lowercased().hasPrefix("v=stsv1") }) {
            out.append(MailCheck(section: .extra, level: .ok, title: "MTA-STS включён", detail: rec))
        } else {
            out.append(MailCheck(section: .extra, level: .info, title: "MTA-STS не настроен",
                                 detail: "Защищает входящую почту от перехвата через отключение TLS."))
        }
        if let rec = r.first(where: { $0.lowercased().hasPrefix("v=tlsrptv1") }) {
            out.append(MailCheck(section: .extra, level: .ok, title: "TLS-RPT: отчёты о проблемах TLS включены", detail: rec))
        } else {
            out.append(MailCheck(section: .extra, level: .info, title: "TLS-RPT не настроен"))
        }
        if let rec = b.first(where: { $0.lowercased().hasPrefix("v=bimi1") }) {
            out.append(MailCheck(section: .extra, level: .ok, title: "BIMI: логотип в почтовых клиентах", detail: rec))
        }
        return out
    }
}

// MARK: - Модель

@MainActor
final class MailModel: ObservableObject {
    @Published var domain = "gmail.com"
    @Published var selector = ""
    @Published var checks: [MailCheck] = []
    @Published var running = false
    @Published var status: String?
    private var task: Task<Void, Never>?

    func start() {
        var d = domain.trimmingCharacters(in: .whitespaces).lowercased()
        if let at = d.lastIndex(of: "@") { d = String(d[d.index(after: at)...]) }
        guard let host = Validator.host(d), host.contains("."), !Validator.isIPv4(host), !Validator.isIPv6(host) else {
            status = "Введите домен, например example.com"
            return
        }
        let sel = selector.trimmingCharacters(in: .whitespaces).lowercased()
        guard sel.isEmpty || sel.allSatisfy({ $0.isLetter || $0.isNumber || "-_.".contains($0) }) else {
            status = "Некорректный селектор DKIM"
            return
        }
        task?.cancel()
        running = true
        checks = []
        status = "Проверяю \(host)…"
        let t0 = Date()
        task = Task {
            async let mx = MailAnalyzer.mx(host)
            async let spf = MailAnalyzer.spf(host)
            async let dkim = MailAnalyzer.dkim(host, extra: sel.isEmpty ? nil : sel)
            async let dmarc = MailAnalyzer.dmarc(host)
            async let extra = MailAnalyzer.extras(host)
            let all = await mx + spf + dkim + dmarc + extra
            guard !Task.isCancelled else { return }
            checks = all
            let soa = await MailDNS.query(host, "SOA")
            if soa.isEmpty, all.first(where: { $0.section == .mx })?.level == .fail {
                status = "Домен \(host) не найден в DNS"
            } else {
                status = "\(host): проверено за \(Date().timeIntervalSince(t0).fmt()) с"
            }
            running = false
        }
    }

    func stop() {
        task?.cancel()
        running = false
        status = "Остановлено"
    }

    func level(_ s: MailSection) -> CheckLevel? {
        checks.filter { $0.section == s }.map(\.level).max()
    }

    var report: Report {
        guard !checks.isEmpty else { return Report() }
        var r = Report("Домен \(domain)")
        func tone(_ l: CheckLevel) -> RTone { switch l { case .ok: .good; case .info: .accent; case .warn: .warn; case .fail: .bad } }
        let fails = checks.filter { $0.level == .fail }.count, warns = checks.filter { $0.level == .warn }.count
        r.metrics([
            RMetric("Проверок", "\(checks.count)"),
            RMetric("В порядке", "\(checks.filter { $0.level == .ok }.count)", .good),
            RMetric("Предупреждений", "\(warns)", warns > 0 ? .warn : .muted),
            RMetric("Ошибок", "\(fails)", fails > 0 ? .bad : .muted),
        ])
        for s in MailSection.allCases {
            let items = checks.filter { $0.section == s }
            guard !items.isEmpty else { continue }
            r.heading(s.rawValue, s.hint)
            r.notes(items.map { (tone($0.level), $0.title + ($0.detail.isEmpty ? "" : "\n" + $0.detail)) })
        }
        return r
    }
}

// MARK: - Интерфейс

struct MailView: View {
    @ObservedObject var model: MailModel

    var body: some View {
        ToolPage(tool: .mail, subtitle: "MX, SPF, DKIM и DMARC почтового домена с подсказками по исправлению", report: { model.report }) {
            HStack(spacing: 10) {
                TextField("Домен или адрес почты", text: $model.domain)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 240)
                    .onSubmit { if !model.running { model.start() } }
                TextField("Селектор DKIM (необязательно)", text: $model.selector)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 230)
                    .onSubmit { if !model.running { model.start() } }
                RunButton(isRunning: model.running, startTitle: "Проверить", start: model.start, stop: model.stop)
                Spacer()
                if !model.checks.isEmpty { CopyButton(text: ReportExporter.text(title: "Проверка почты", report: model.report)) }
            }

            HStack(spacing: 6) {
                if model.running { ProgressView().controlSize(.small) }
                if let s = model.status { Text(s).foregroundStyle(.secondary) }
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                ForEach([MailSection.mx, .spf, .dkim, .dmarc], id: \.self) { s in
                    let level = model.level(s)
                    StatCard(title: "\(s.rawValue) · \(s.hint)",
                             value: level?.word ?? "—",
                             color: level?.color ?? .secondary,
                             icon: level?.icon)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(MailSection.allCases, id: \.self) { s in
                        let items = model.checks.filter { $0.section == s }
                        if !items.isEmpty {
                            Card(title: s.rawValue) {
                                ForEach(items) { MailCheckRow(check: $0) }
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct MailCheckRow: View {
    let check: MailCheck

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: check.level.icon).foregroundStyle(check.level.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(check.title)
                if !check.detail.isEmpty {
                    Text(check.detail)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}
