import SwiftUI

/// Проверка безопасности: опасные службы у устройств сети и ошибки в сохранённых настройках.
@MainActor
final class SecurityModel: ObservableObject {
    struct Device: Identifiable {
        var id: String { host }
        var host: String, name: String, findings: [SecurityFinding] = [], mac = ""
        var worst: Int { findings.map(\.level).max() ?? -1 }
        var order: UInt32 { IPv4Calc.parse(host) ?? .max }
    }

    @AppStorage("security.net") var checkNet = true
    @AppStorage("security.configs") var checkConfigs = true
    @Published var devices: [Device] = []
    @Published var running = false
    @Published var progress = 0.0
    @Published var status = ""
    @Published var notes: [String] = []
    @Published var finished: Date?
    @Published var hidden = false
    @Published var diff: SecurityHistory.Diff?
    @Published private(set) var ignored = Store.load("security.ignored", as: [SecurityHistory.Ignored].self) ?? []
    /// Проверенное до конца в этот раз: только об этом можно сказать «исправлено».
    private var doneNet: Set<String> = [], doneConfigs: Set<String> = []
    private var task: Task<Void, Never>?

    private func rule(_ d: Device, _ key: String) -> SecurityHistory.Ignored? { ignored.first { $0.hides(d.host, d.mac, key) } }
    /// Устройства без скрытых замечаний.
    var view: [Device] {
        devices.map { d in var v = d; v.findings.removeAll { rule(d, $0.key) != nil }; return v }
    }
    /// Скрытые, которые нашлись и в этот раз.
    var muted: [(device: Device, rule: SecurityHistory.Ignored)] {
        devices.flatMap { d in d.findings.compactMap { f in rule(d, f.key).map { (d, $0) } } }
    }
    func isNew(_ d: Device, _ f: SecurityFinding) -> Bool { diff?.fresh.contains(SecurityHistory.Ignored.id(d.host, f.key)) ?? false }

    func ignore(_ d: Device, _ f: SecurityFinding, reason: String) {
        ignored.removeAll { $0.hides(d.host, d.mac, f.key) }
        ignored.append(.init(host: d.host, key: f.key, title: f.title, reason: String(reason.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)), date: Date(), mac: d.mac))
        Store.save("security.ignored", ignored)
    }

    func restore(_ i: SecurityHistory.Ignored) { ignored.removeAll { $0.id == i.id }; Store.save("security.ignored", ignored) }

    /// Сравнить с прошлой проверкой и запомнить эту.
    func remember() {
        var h = SecurityHistory(hosts: Store.load("security.last", as: [String: SecurityHistory.Host].self) ?? [:])
        diff = h.update(devices.map { ($0.host, $0.name, $0.mac, $0.findings) }, net: doneNet, configs: doneConfigs,
                        ignored: Set(devices.flatMap { d in d.findings.filter { rule(d, $0.key) != nil }.map { SecurityHistory.Ignored.id(d.host, $0.key) } }))
        Store.save("security.last", h.hosts)
    }

    /// Сначала самые опасные, внутри — по адресу.
    var sorted: [Device] { view.filter { !$0.findings.isEmpty }.sorted { ($0.worst, $1.order) > ($1.worst, $0.order) } }
    var clean: [Device] { view.filter(\.findings.isEmpty).sorted { $0.order < $1.order } }
    func count(_ level: Int) -> Int { view.reduce(0) { $0 + $1.findings.filter { $0.level == level }.count } }

    private func add(_ host: String, _ name: String = "", _ f: [SecurityFinding] = []) {
        let i = devices.firstIndex { $0.host == host } ?? { devices.append(Device(host: host, name: name)); return devices.count - 1 }()
        if !name.isEmpty { devices[i].name = name }
        devices[i].findings = (devices[i].findings + f).sorted { $0.level > $1.level }
    }

    func start() {
        guard !running else { return }
        guard let rules = SecurityRules.shared else { status = "Не найден файл правил. Переустановите программу"; return }
        running = true; progress = 0; devices = []; notes = []; finished = nil; hidden = false; diff = nil; doneNet = []; doneConfigs = []
        task = Task {
            #if os(macOS)
            if checkConfigs { await configs(rules) }
            #endif
            if checkNet || Platform.isPhone, !Task.isCancelled { await network(rules) }
            running = false
            if Task.isCancelled { status = "Остановлено: показано то, что успели проверить" }
            else { finished = Date(); remember(); status = devices.isEmpty ? "" : "Проверено устройств: \(devices.count)" }
        }
    }

    func stop() { task?.cancel(); status = "Останавливаю…" }

    nonisolated static func time(_ d: Date) -> String { let f = DateFormatter(); f.dateFormat = "dd.MM.yyyy HH:mm"; return f.string(from: d) }

    #if os(macOS)
    private func configs(_ rules: SecurityRules) async {
        let w = ConfigWatch.shared
        status = "Проверяю копии конфигураций…"
        var empty = 0
        for d in w.devices {
            if Task.isCancelled { return }
            guard let v = w.versions[d.id]?.first else { empty += 1; continue }
            let text = w.text(v), kind = d.kind.rawValue
            let found: [SecurityFinding]? = await Task.detached {
                guard let k = kind == "custom" ? SecurityConfig.detect(text, rules) : kind else { return nil }
                return SecurityConfig.check(k, text, rules)
            }.value
            guard let found else { notes.append("\(d.title): по настройкам не удалось понять тип устройства, правила не применялись"); continue }
            let day = Self.time(v.date)
            doneConfigs.insert(d.host)
            add(d.host, d.name, found.map { f in var f = f; f.detail = "Копия от \(day), " + f.detail; return f })
        }
        if w.devices.isEmpty { notes.append("Копий конфигураций пока нет. Добавьте роутеры и коммутаторы в «Копии конфигураций», и программа проверит их настройки") }
        else if empty > 0 { notes.append("Устройств без снятых настроек: \(empty). Снимите их в «Копиях конфигураций»") }
    }

    #endif

    private func network(_ rules: SecurityRules) async {
        status = "Ищу устройства в сети…"
        let route = await NetInfo.defaultRoute(), all = NetInfo.interfaces()
        guard let iface = all.first(where: { $0.name == route.interface && !$0.ipv4.isEmpty }) ?? all.first(where: { !$0.isLoopback && !$0.ipv4.isEmpty }),
              let a = iface.ipv4.first, let ip = IPv4Calc.parse(a.address), let full = IPv4Calc.prefix(fromMask: a.netmask), full <= 30, NetInfo.isPrivateIPv4(a.address) else {
            notes.append("Нет подключения к локальной сети: устройства не проверялись"); return
        }
        let r = IPv4Result(address: ip, prefix: max(full, 22)), subnet = "\(IPv4Calc.str(r.network))/\(r.prefix)"
        if full < 22 { notes.append("Сеть больше /22, проверена часть вокруг вашего адреса: \(subnet)") }
        let targets = (r.firstHost...r.lastHost).map(IPv4Calc.str)
        // Обращение к роутеру вызывает запрос доступа к локальной сети.
        if let gw = route.gateway, Validator.isIPv4(gw) { _ = await PortProbe.check(host: gw, port: 80, timeout: 0.5) }
        for pass in 0..<2 {
            for i in stride(from: 0, to: targets.count, by: 64) {
                if Task.isCancelled { return }
                let s = Array(targets[i..<min(i + 64, targets.count)])
                await Task.detached { ARPTable.poke(s) }.value
                try? await Task.sleep(for: .milliseconds(25))
            }
            try? await Task.sleep(for: .seconds(1.5))
            progress = pass == 0 ? 0.05 : 0.1
        }
        let inside = Set(targets), own = Set(all.flatMap { $0.ipv4.map(\.address) })
        let entries = await Task.detached { ARPTable.read() }.value.filter { inside.contains($0.ip) && !own.contains($0.ip) }
        let hosts = LANModel.withoutProxy(entries, gateway: route.gateway).list
        if Task.isCancelled { return }
        if hosts.isEmpty { notes.append("В сети \(subnet) устройства не найдены. Проверьте доступ программы к локальной сети в настройках \(Platform.system)"); return }
        await withTaskGroup(of: (String, String).self) { g in
            for h in hosts { let l = LANModel.shared.label(h.mac); g.addTask { if let l { (h.ip, l) } else { (h.ip, await LANModel.name(h.ip)) } } }
            for await (ip, name) in g where devices.first(where: { $0.host == ip })?.name.isEmpty ?? true { add(ip, name) }
        }
        for h in hosts { if let i = devices.firstIndex(where: { $0.host == h.ip }) { devices[i].mac = h.mac } }
        status = "Проверяю устройства: \(hosts.count), сеть \(subnet)…"
        await probe(hosts.map(\.ip), rules)
        if !Task.isCancelled { doneNet = Set(hosts.map(\.ip)) }
    }

    func probe(_ hosts: [String], _ rules: SecurityRules) async {
        typealias Job = @Sendable () async -> (String, SecurityFinding?)
        var jobs: [Job] = []
        // Порты одного устройства не идут подряд: так его не перегрузить.
        for p in rules.ports { for h in hosts { jobs.append { (h, await SecurityProbe.check(h, p)) } } }
        for p in rules.web.ports { for h in hosts { jobs.append { (h, await SecurityProbe.check(h, web: rules.web, port: p)) } } }
        for s in rules.snmp { for h in hosts { jobs.append { (h, await SecurityProbe.check(h, snmp: s)) } } }
        let total = jobs.count
        await withTaskGroup(of: (String, SecurityFinding?).self) { g in
            var next = 0, done = 0
            while next < min(64, total) { g.addTask(operation: jobs[next]); next += 1 }
            for await (ip, f) in g {
                done += 1
                if let f { add(ip, "", [f]) }
                if done % 16 == 0 || done == total { progress = 0.1 + 0.9 * Double(done) / Double(total) }
                if Task.isCancelled { continue }
                if next < total { g.addTask(operation: jobs[next]); next += 1 }
            }
        }
    }

    static let levels = ["К сведению", "Внимание", "Опасно"]
    var verdict: (text: String, level: Int) {
        count(2) > 0 ? ("Есть опасные проблемы: начните с них", 2) : count(1) > 0 ? ("Опасного не найдено, но есть что исправить", 1) : ("Серьёзных проблем не найдено", 0)
    }

    var report: Report {
        guard !devices.isEmpty else { return Report() }
        var r = Report(finished.map { "Проверено \(Self.time($0))" } ?? "Проверка не закончена")
        r.metrics([RMetric("Опасно", "\(count(2))", count(2) > 0 ? .bad : .good), RMetric("Внимание", "\(count(1))", count(1) > 0 ? .warn : .good),
                   RMetric("К сведению", "\(count(0))", .muted), RMetric("Устройств", "\(devices.count)")])
        r.notes([(verdict.level == 2 ? .bad : verdict.level == 1 ? .warn : .good, verdict.text)] + notes.map { (.accent, $0) })
        if let x = diff {
            r.heading("С прошлой проверки", Self.time(x.since))
            r.text(Self.summary(x))
            if !x.fixed.isEmpty { r.table(["Исправлено", "Устройство", "Почему так считаем"], x.fixed.map { [RCell($0.title, .good), RCell($0.name.isEmpty ? $0.host : "\($0.name) (\($0.host))"), RCell($0.how)] }) }
        }
        for d in sorted {
            r.heading(d.name.isEmpty ? d.host : d.name, d.name.isEmpty ? nil : d.host)
            r.table(["Уровень", "Замечание", "Где", "Что сделать"], d.findings.map { f in
                [RCell(Self.levels[f.level], f.level == 2 ? .bad : f.level == 1 ? .warn : .muted), RCell(f.title + (isNew(d, f) ? " (новое)" : "")), RCell(f.detail), RCell(f.advice)]
            })
        }
        if !clean.isEmpty { r.heading("Без замечаний"); r.text(clean.map { $0.name.isEmpty ? $0.host : "\($0.name) (\($0.host))" }.joined(separator: ", ")) }
        if !muted.isEmpty {
            r.heading("Скрытые замечания")
            r.table(["Замечание", "Устройство", "Причина", "Скрыто"], muted.map { [RCell($0.rule.title), RCell($0.device.name.isEmpty ? $0.device.host : "\($0.device.name) (\($0.device.host))"), RCell($0.rule.reason.isEmpty ? "не указана" : $0.rule.reason), RCell(Self.time($0.rule.date))] })
        }
        return r
    }

    static func summary(_ d: SecurityHistory.Diff) -> String { "Исправлено: \(d.fixed.count) · Новых: \(d.fresh.count) · Осталось: \(d.same)" }
}

struct SecurityView: View {
    @ObservedObject var model: SecurityModel
    @State private var hiding: (device: SecurityModel.Device, finding: SecurityFinding)?
    @State private var reason = ""
    @State private var showMuted = false

    var body: some View {
        ToolPage(tool: .security, subtitle: Platform.isPhone ? "Опасные службы у устройств вашей сети" : "Опасные службы у устройств сети и ошибки в сохранённых настройках", report: { model.report }) {
            Bar(spacing: 14) {
                #if os(macOS)
                Toggle("Устройства сети", isOn: $model.checkNet).disabled(model.running)
                Toggle("Копии конфигураций", isOn: $model.checkConfigs).disabled(model.running)
                Spacer(minLength: 0)
                #endif
                RunButton(isRunning: model.running, startTitle: "Проверить", start: model.start, stop: model.stop)
                    .disabled(!model.running && !model.checkNet && !model.checkConfigs && !Platform.isPhone)
            }
            if model.running { ProgressView(value: model.progress) }
            if !model.status.isEmpty { Text(model.status).font(.callout).foregroundStyle(.secondary) }
            ForEach(model.notes, id: \.self) { Label($0, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary) }
            if model.devices.isEmpty {
                ContentUnavailableView(model.running ? "Идёт проверка" : model.finished == nil ? "Проверка ещё не запускалась" : "Проверять было нечего", systemImage: "lock.shield",
                                       description: Text("Программа найдёт в вашей сети Telnet, базы и службы без пароля, стандартные строки SNMP, страницы входа без шифрования\(Platform.isPhone ? "" : ", а в снятых настройках роутеров — опасные параметры")."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Bar(spacing: 10) {
                    StatCard(title: "Опасно", value: "\(model.count(2))", color: model.count(2) > 0 ? .red : .green)
                    StatCard(title: "Внимание", value: "\(model.count(1))", color: model.count(1) > 0 ? .orange : .green)
                    StatCard(title: "К сведению", value: "\(model.count(0))")
                    StatCard(title: "Устройств", value: "\(model.devices.count)")
                }
                if !model.running { Text(model.verdict.text).font(.headline).foregroundStyle([Color.green, .orange, .red][model.verdict.level]) }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if let x = model.diff { changes(x) }
                        ForEach(model.sorted) { d in device(d) }
                        if !model.running, !model.clean.isEmpty {
                            DisclosureGroup("Без замечаний: \(model.clean.count)", isExpanded: $model.hidden) {
                                Text(model.clean.map { $0.name.isEmpty ? $0.host : "\($0.name) (\($0.host))" }.joined(separator: "\n"))
                                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                            }
                        }
                        if !model.muted.isEmpty { muted }
                    }
                }
            }
            Text("Проверяйте только свою сеть. Пароли не подбираются и настройки не меняются: программа лишь смотрит, какие службы отвечают, и пробует стандартные строки SNMP. Само это устройство не проверяется. Итог последней проверки хранится только на нём, чтобы показать, что изменилось.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .alert("Скрыть «\(hiding?.finding.title ?? "")»?", isPresented: Binding(get: { hiding != nil }, set: { if !$0 { hiding = nil } })) {
            TextField("Причина, необязательно", text: $reason)
            Button("Скрыть") { if let h = hiding { model.ignore(h.device, h.finding, reason: reason) }; hiding = nil }
            Button("Отмена", role: .cancel) { hiding = nil }
        } message: { Text("Для устройства \(hiding.map { $0.device.name.isEmpty ? $0.device.host : $0.device.name } ?? "") это замечание больше не будет считаться проблемой. Вернуть его можно внизу списка.") }
    }

    private func changes(_ x: SecurityHistory.Diff) -> some View {
        Card {
            Bar {
                Text("С прошлой проверки").font(.headline)
                Text(SecurityModel.time(x.since)).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Text(SecurityModel.summary(x)).monospacedDigit()
            }
            ForEach(x.fixed) { f in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).frame(width: 18)
                    Text(f.title); Text((f.name.isEmpty ? f.host : f.name) + " · " + f.how).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var muted: some View {
        DisclosureGroup("Скрытые замечания: \(model.muted.count)", isExpanded: $showMuted) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.muted, id: \.rule.id) { m in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.rule.title)
                            Text((m.device.name.isEmpty ? m.device.host : m.device.name) + (m.rule.reason.isEmpty ? "" : " · " + m.rule.reason)).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Вернуть") { model.restore(m.rule) }
                    }
                }
            }.padding(.top, 6)
        }
    }

    private func device(_ d: SecurityModel.Device) -> some View {
        Card {
            HStack {
                Text(d.name.isEmpty ? d.host : d.name).font(.headline)
                if !d.name.isEmpty { Text(d.host).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary) }
            }
            ForEach(d.findings) { f in
                Divider()
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: ["info.circle", "exclamationmark.triangle.fill", "xmark.octagon.fill"][f.level])
                        .foregroundStyle([Color.secondary, .orange, .red][f.level]).frame(width: 18).help(SecurityModel.levels[f.level])
                        .accessibilityLabel(SecurityModel.levels[f.level])
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(f.title).fontWeight(.medium)
                            if model.isNew(d, f) { Text("новое").font(.caption).padding(.horizontal, 6).padding(.vertical, 1).background(Capsule().fill(Color.accentColor.opacity(0.25))) }
                        }
                        Text(f.detail).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        Text(f.advice).font(.callout)
                    }
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    Button { reason = ""; hiding = (d, f) } label: { Image(systemName: "eye.slash") }.buttonStyle(.borderless).disabled(model.running)
                        .help("Скрыть: об этом известно, так и задумано").accessibilityLabel("Скрыть замечание")
                }
            }
        }
    }
}
