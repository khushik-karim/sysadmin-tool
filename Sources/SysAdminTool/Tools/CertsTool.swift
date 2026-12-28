import SwiftUI
import Network
import Security

struct CertTarget: Codable, Hashable, Identifiable {
    var host: String
    var port: UInt16 = 443
    var id: String { "\(host):\(port)" }
    var label: String { port == 443 ? host : "\(host):\(port)" }
}

struct CertCheck {
    var notAfter: Date?
    var notBefore: Date?
    var subject = ""
    var issuer = ""
    var tls = ""
    var trusted = false
    var trustError: String?
    var error: String?
    var checkedAt = Date()

    var daysLeft: Int? {
        notAfter.map { Int(floor($0.timeIntervalSinceNow / 86400)) }
    }
}

enum CertFetcher {
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var trust: SecTrust?
        var trusted = false
        var trustError: String?
        var tls = ""
        var resumed = false
        func once() -> Bool { lock.lock(); defer { lock.unlock() }; if resumed { return false }; resumed = true; return true }
    }

    /// TLS-рукопожатие с сервером: забираем цепочку даже у недействительного сертификата,
    /// а проверку доверия (включая имя хоста) записываем отдельно.
    static func fetch(_ t: CertTarget, timeout: Double = 8) async -> CertCheck {
        let box = Box()
        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        sec_protocol_options_set_tls_server_name(sec, t.host)
        sec_protocol_options_set_verify_block(sec, { meta, trust, complete in
            let ref = sec_trust_copy_ref(trust).takeRetainedValue()
            var err: CFError?
            box.trusted = SecTrustEvaluateWithError(ref, &err)
            box.trustError = err.map { CFErrorCopyDescription($0) as String }
            box.trust = ref
            switch sec_protocol_metadata_get_negotiated_tls_protocol_version(meta) {
            case .TLSv13: box.tls = "TLS 1.3"
            case .TLSv12: box.tls = "TLS 1.2"
            case .TLSv11: box.tls = "TLS 1.1"
            case .TLSv10: box.tls = "TLS 1.0"
            default: box.tls = ""
            }
            complete(true)
        }, DispatchQueue.global())
        guard let port = NWEndpoint.Port(rawValue: t.port) else { return CertCheck(error: "Некорректный порт") }
        let conn = NWConnection(host: NWEndpoint.Host(t.host), port: port, using: NWParameters(tls: tls))

        let failure: String? = await withCheckedContinuation { cont in
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if box.once() { cont.resume(returning: nil) }
                case .failed(let e), .waiting(let e):
                    if box.once() { cont.resume(returning: box.trust == nil ? e.localizedDescription : nil) }
                default: break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if box.once() { cont.resume(returning: box.trust == nil ? "Нет ответа за \(Int(timeout)) с" : nil) }
            }
        }
        conn.cancel()

        guard let trust = box.trust, let leaf = HTTPModel.certificates(trust).first else {
            return CertCheck(error: translate(failure ?? "Сервер не прислал сертификат"))
        }
        return CertCheck(notAfter: leaf.notAfter, notBefore: leaf.notBefore, subject: leaf.subject, issuer: leaf.issuer,
                         tls: box.tls, trusted: box.trusted, trustError: box.trustError.map(translate))
    }

    /// Частые ошибки системы — по-русски, остальные как есть.
    static func translate(_ e: String) -> String {
        let l = e.lowercased()
        if l.contains("expired") || l.contains("истек") { return "срок действия истёк" }
        if l.contains("does not match") || l.contains("не соответствует") { return "имя сервера не совпадает с сертификатом" }
        if l.contains("not trusted") || l.contains("не является надежным") { return "не доверенный: самоподписанный или неизвестный издатель" }
        if l.contains("revoked") || l.contains("отозван") { return "сертификат отозван" }
        if l.contains("nosuchrecord") || l.contains("-65554") { return "имя не найдено в DNS" }
        if l.contains("refused") || l.contains("posix error 61") { return "соединение отклонено: порт закрыт" }
        return e
    }
}

@MainActor
final class CertsModel: ObservableObject {
    static let shared = CertsModel()

    @Published var targets: [CertTarget] = Store.load("certs.targets", as: [CertTarget].self)
        ?? [CertTarget(host: "github.com"), CertTarget(host: "wikipedia.org"), CertTarget(host: "expired.badssl.com")]
    @Published var results: [String: CertCheck] = [:]
    /// Сроки регистрации по доменам; хранятся между запусками, чтобы не спрашивать реестры лишний раз.
    @Published var domains: [String: DomainExpiry.Info] = Store.load("certs.domains", as: [String: DomainExpiry.Info].self) ?? [:]
    @Published var newHost = ""
    @Published var running = false
    private var asking = false
    @Published var error: String?
    @Published var notify = UserDefaults.standard.bool(forKey: "certs.notify") {
        didSet {
            UserDefaults.standard.set(notify, forKey: "certs.notify")
            if notify { Task { _ = await Notifier.requestPermission() } }
        }
    }

    /// Порог, о котором уже предупредили, для каждого сертификата: повторно не напоминаем.
    private var notified: [String: Int] = Store.load("certs.notified", as: [String: Int].self) ?? [:]
    private var lastAuto = Date.distantPast
    static let thresholds = [30, 14, 7, 1, 0]

    var sorted: [CertTarget] {
        targets.sorted { a, b in
            let da = results[a.id]?.daysLeft ?? Int.max, db = results[b.id]?.daysLeft ?? Int.max
            return da != db ? da < db : a.label < b.label
        }
    }

    func domain(_ t: CertTarget) -> (name: String, info: DomainExpiry.Info?)? { DomainExpiry.registered(t.host).map { ($0, domains[$0]) } }
    private var domainNames: [String] { Array(Set(targets.compactMap { DomainExpiry.registered($0.host) })).sorted() }
    var domainsSoon: Int { domainNames.filter { (domains[$0]?.daysLeft ?? 999) <= 30 }.count }

    /// Сертификаты и домены, которым осталось не больше 30 дней: для сводки.
    var expiring: [String] {
        let c = targets.compactMap { t in results[t.id]?.daysLeft.map { ("Сертификат \(t.label)", $0) } }
        let d = domainNames.compactMap { n in domains[n]?.daysLeft.map { ("Домен \(n)", $0) } }
        return (c + d).filter { $0.1 <= 30 }.sorted { $0.1 < $1.1 }.map { "\($0.0): \(Self.daysText($0.1))" }
    }

    var expiringSoon: Int { results.values.filter { ($0.daysLeft ?? 999) <= 30 }.count }
    var problems: Int { results.values.filter { $0.error != nil || !$0.trusted }.count }

    func add() {
        var raw = newHost.trimmingCharacters(in: .whitespaces).lowercased()
        if let u = URL(string: raw), raw.contains("://"), let h = u.host { raw = h + (u.port.map { ":\($0)" } ?? "") }
        var t = CertTarget(host: raw)
        if let c = raw.lastIndex(of: ":"), !raw.contains("::"), let p = UInt16(raw[raw.index(after: c)...]) {
            t = CertTarget(host: String(raw[..<c]), port: p)
        }
        guard let h = Validator.host(t.host), !h.isEmpty else { error = "Некорректное имя: \(newHost)"; return }
        t.host = h
        error = nil
        guard !targets.contains(t) else { newHost = ""; return }
        targets.append(t)
        Store.save("certs.targets", targets)
        newHost = ""
        Task { await check([t]) }
    }

    /// Сайты из резервной копии; если список ещё не меняли, примеры из него не нужны.
    func merge(_ list: [CertTarget]) -> String {
        if UserDefaults.standard.data(forKey: "certs.targets") == nil, !list.isEmpty { targets = []; results = [:] }
        let new = list.filter { !targets.contains($0) }
        targets += new
        Store.save("certs.targets", targets)
        if !new.isEmpty { Task { await check(new) } }
        return Backup.summary(new.count, 0, list.count - new.count)
    }

    func remove(_ t: CertTarget) {
        targets.removeAll { $0 == t }
        results[t.id] = nil
        Store.save("certs.targets", targets)
    }

    func checkAll() async { await check(targets) }

    /// Сайты, срок которых узнать не удалось или ещё не успели.
    var unknown: [CertTarget] { targets.filter { results[$0.id]?.daysLeft == nil } }
    func retryUnknown() async { if !unknown.isEmpty { await check(unknown) } }

    /// Реестры спрашиваем по одному и не чаще раза в сутки.
    private func checkDomains() async {
        guard !asking else { return }
        asking = true
        defer { asking = false }
        while let n = domainNames.first(where: { domains[$0]?.stale ?? true }) {
            var i = await DomainExpiry.fetch(n)
            // Реестр не ответил или отказал: прежний срок остаётся верным.
            if i.until == nil, i.error != DomainExpiry.missing { i.until = domains[n]?.until }
            domains[n] = i
            Store.save("certs.domains", domains)
        }
        let keep = Set(domainNames)
        if domains.keys.contains(where: { !keep.contains($0) }) { domains = domains.filter { keep.contains($0.key) }; Store.save("certs.domains", domains) }
    }

    /// При запуске приложения и затем раз в 12 часов, пока оно открыто.
    func autoCheckLoop() async {
        while !Task.isCancelled {
            if Date().timeIntervalSince(lastAuto) > 12 * 3600, !targets.isEmpty {
                lastAuto = Date()
                await checkAll()
            }
            try? await Task.sleep(for: .seconds(600))
        }
    }

    private func check(_ list: [CertTarget]) async {
        running = true
        await withTaskGroup(of: (CertTarget, CertCheck).self) { group in
            for t in list { group.addTask { (t, await CertFetcher.fetch(t)) } }
            for await (t, r) in group { results[t.id] = r }
        }
        running = false
        if notify { notifyIfNeeded() }
        await checkDomains()
        if notify { notifyIfNeeded() }
    }

    private func notifyIfNeeded() {
        func warn(_ key: String, _ days: Int?, _ title: String, _ what: String) {
            guard let days else { return }
            guard let threshold = Self.thresholds.last(where: { days <= $0 }) else { notified[key] = nil; return }
            if let prev = notified[key], prev <= threshold { return }
            notified[key] = threshold
            Notifier.send(title, "\(what) " + (days < 0 ? "истёк \(-days) дн. назад" : days == 0 ? "истекает сегодня" : "истекает через \(days) дн."), id: "cert-\(key)")
        }
        for t in targets { warn(t.id, results[t.id]?.daysLeft, "SSL: \(t.label)", "Сертификат") }
        for n in domainNames { warn("domain/\(n)", domains[n]?.daysLeft, "Домен: \(n)", "Срок регистрации") }
        Store.save("certs.notified", notified)
    }

    static func daysText(_ d: Int) -> String {
        d < 0 ? "истёк \(-d) дн. назад" : d == 0 ? "сегодня" : "\(d) дн."
    }

    static func color(_ c: CertCheck?) -> Color {
        guard let c, c.error == nil else { return .secondary }
        return color(days: c.daysLeft)
    }

    static func color(days: Int?) -> Color {
        guard let d = days else { return .secondary }
        switch d {
        case ..<8: return .red
        case ..<15: return .orange
        case ..<31: return .yellow
        default: return .green
        }
    }

    var report: Report {
        guard !targets.isEmpty else { return Report() }
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMM yyyy"
        var r = Report("Сайтов: \(targets.count)")
        r.metrics([
            RMetric("Проверено", "\(results.count) из \(targets.count)"),
            RMetric("Истекают за 30 дней", "\(expiringSoon)", expiringSoon > 0 ? .warn : .good),
            RMetric("С ошибками", "\(problems)", problems > 0 ? .bad : .good),
            RMetric("Домены за 30 дней", "\(domainsSoon)", domainsSoon > 0 ? .warn : .good),
        ])
        r.table(["Сайт", ">Осталось", "Действует до", "Кем выдан", "TLS", "Доверие", "Домен до"], sorted.map { t in
            let i = domain(t)?.info, dom = i?.until.map { RCell(f.string(from: $0), (i?.daysLeft ?? 999) < 8 ? .bad : (i?.daysLeft ?? 999) < 31 ? .warn : .plain) } ?? RCell(i?.error ?? "", .muted)
            guard let c = results[t.id] else { return [RCell(t.label), RCell("не проверен", .muted), "", "", "", "", dom] }
            if let e = c.error { return [RCell(t.label), RCell("ошибка", .bad), RCell(e), "", "", "", dom] }
            let d = c.daysLeft
            let tone: RTone = d.map { $0 < 8 ? .bad : $0 < 31 ? .warn : .good } ?? .muted
            return [RCell(t.label, mono: true), RCell(d.map(Self.daysText) ?? "?", tone), RCell(c.notAfter.map(f.string) ?? "?"),
                    RCell(c.issuer), RCell(c.tls), RCell(c.trusted ? "да" : "нет: \(c.trustError ?? "")", c.trusted ? .good : .bad), dom]
        })
        return r
    }
}

struct CertsView: View {
    @ObservedObject var model: CertsModel

    private static let df: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMM yyyy"
        return f
    }()

    var body: some View {
        ToolPage(tool: .certs, subtitle: "Когда закончатся SSL-сертификаты и регистрация доменов, с предупреждениями за 30, 14 и 7 дней",
                 report: { model.report }) {
            HStack {
                TextField("домен или домен:порт (например mail.example.com:993)", text: $model.newHost)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit { model.add() }
                Button { model.add() } label: { Label("Добавить", systemImage: "plus") }
                    .disabled(model.newHost.trimmingCharacters(in: .whitespaces).isEmpty)
                Button { Task { await model.checkAll() } } label: { Label("Проверить все", systemImage: "arrow.clockwise") }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.running || model.targets.isEmpty)
            }
            HStack {
                Toggle("Уведомлять за 30, 14, 7 и 1 день", isOn: $model.notify).toggleStyle(.checkbox)
                Spacer()
                if model.running { ProgressView().controlSize(.small) }
            }
            if let e = model.error { Text(e).foregroundStyle(.red) }
            HStack(spacing: 10) {
                StatCard(title: "В списке", value: "\(model.targets.count)")
                StatCard(title: "Сертификаты за 30 дней", value: "\(model.expiringSoon)", color: model.expiringSoon > 0 ? .orange : .green)
                StatCard(title: "Домены за 30 дней", value: "\(model.domainsSoon)", color: model.domainsSoon > 0 ? .orange : .green)
                StatCard(title: "Ошибки и недоверенные", value: "\(model.problems)", color: model.problems > 0 ? .red : .green)
            }
            Table(model.sorted) {
                TableColumn("Сервер") { t in
                    Text(t.label).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }
                .width(min: 110, ideal: 135)
                TableColumn("Осталось") { t in
                    let r = model.results[t.id]
                    Text(r?.error != nil ? "ошибка" : r?.daysLeft.map(CertsModel.daysText) ?? "—")
                        .foregroundStyle(CertsModel.color(r))
                        .bold()
                }
                .width(min: 70, ideal: 130)
                TableColumn("Действует до") { t in
                    Text(model.results[t.id]?.notAfter.map { Self.df.string(from: $0) } ?? "—")
                }
                .width(min: 85, ideal: 92)
                TableColumn("Домен") { t in
                    if let d = model.domain(t) {
                        Text(d.info?.daysLeft.map(CertsModel.daysText) ?? (d.info == nil ? "…" : "неизвестно"))
                            .foregroundStyle(CertsModel.color(days: d.info?.daysLeft))
                            .help("\(d.name): " + (d.info?.until.map { "оплачен до " + Self.df.string(from: $0) } ?? d.info?.error ?? "ещё не проверен"))
                    } else { Text("—").foregroundStyle(.secondary) }
                }
                .width(min: 60, ideal: 68)
                TableColumn("Издатель") { t in
                    Text(model.results[t.id]?.issuer ?? "").lineLimit(1).help(model.results[t.id]?.issuer ?? "")
                }
                .width(min: 50, ideal: 62)
                TableColumn("Состояние") { t in
                    if let r = model.results[t.id] {
                        if let e = r.error {
                            Label(e, systemImage: "xmark.octagon.fill").foregroundStyle(.red).lineLimit(2)
                        } else if r.trusted {
                            Label("доверенный" + (r.tls.isEmpty ? "" : ", \(r.tls)"), systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                        } else {
                            Label(r.trustError ?? "не доверенный", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange).lineLimit(2).help(r.trustError ?? "")
                        }
                    } else {
                        Text("не проверен").foregroundStyle(.secondary)
                    }
                }
                .width(min: 120, ideal: 145)
                TableColumn("") { t in
                    Button { model.remove(t) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help("Убрать из списка")
                }
                .width(24)
            }
            Text("Список проверяется при запуске приложения и затем раз в 12 часов, пока оно открыто. Порт можно указать для любых TLS-сервисов (IMAPS 993, SMTPS 465 и т.п.); STARTTLS не поддерживается. Срок домена программа раз в сутки спрашивает у его реестра; некоторые реестры, например .de, его не сообщают.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task { if model.results.isEmpty, !model.targets.isEmpty { await model.checkAll() } }
    }
}
