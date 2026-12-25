import SwiftUI

struct MonitorTarget: Codable, Hashable, Identifiable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case ping = "Ping", tcp = "TCP-порт", http = "HTTP(S)"
        var id: String { rawValue }
    }

    var id = UUID()
    var kind: Kind
    var address: String
    var port: Int = 0
    /// Комментарий пользователя: что это за узел (nil — не задан).
    var comment: String?
    /// Группа, например «Камеры» (nil — без группы).
    var group: String?

    /// Проверяется ли тот же самый адрес (комментарий не важен).
    func sameEndpoint(_ o: MonitorTarget) -> Bool { kind == o.kind && address == o.address && port == o.port }

    static func clean(_ s: String) -> String? {
        let t = s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : String(t.prefix(200))
    }
    static func cleanGroup(_ s: String) -> String? { clean(s).map { String($0.prefix(60)) } }

    /// Адрес с комментарием — для уведомлений.
    var fullLabel: String { comment.map { "\(label) (\($0))" } ?? label }

    var label: String {
        switch kind {
        case .ping: address
        case .tcp: "\(address):\(port)"
        case .http: address
        }
    }
}

/// Запись журнала: одно падение узла.
struct MonitorOutage: Codable, Hashable, Identifiable {
    enum Mark: String, Codable {
        /// Узел поднялся, пока его не проверяли: точное время неизвестно.
        case approx
        /// Узел убрали из списка или сменили ему адрес.
        case stopped
    }

    var id = UUID()
    var target: UUID
    var label: String
    var comment: String?
    var reason: String
    var start: Date
    var end: Date?
    var mark: Mark?

    var durationText: String {
        let d = MonitorModel.duration(max(0, (end ?? Date()).timeIntervalSince(start)))
        return mark == .approx ? "не более \(d)" : d
    }
    var endText: String {
        guard let end else { return "ещё недоступен" }
        return mark == .stopped ? "наблюдение прекращено" : end.formatted(Self.dateStyle)
    }
    static let dateStyle = Date.FormatStyle().day(.twoDigits).month(.twoDigits).year(.twoDigits).hour().minute()
}

/// Узлы одной группы в таблице.
struct MonitorSection: Identifiable {
    var group: String?
    var items: [MonitorTarget]
    var id: String { group.map { "g:" + $0 } ?? "" }
    var title: String { group ?? "Без группы" }
}

struct MonitorStatus {
    var up: Bool?
    var lastMs: Double?
    var lastError: String?
    var history: [Double?] = []
    var checks = 0
    var successes = 0
    var failStreak = 0
    var since = Date()          // с какого момента текущее состояние
    var alertedDown = false
    var failSince = Date()      // первая неудача в текущей серии
    var lastCheck: Date?

    var uptime: Double? { checks > 0 ? Double(successes) / Double(checks) * 100 : nil }
}

enum MonitorProbe {
    /// Возвращает время ответа в мс или текст ошибки.
    static func check(_ t: MonitorTarget) async -> (Double?, String?) {
        switch t.kind {
        case .ping:
            guard let h = Validator.host(t.address) else { return (nil, "некорректный адрес") }
            let v6 = Validator.isIPv6(h)
            let args = v6 ? ["-c", "1", h] : ["-c", "1", "-t", "3", h]
            let r = await Shell.run(v6 ? "/sbin/ping6" : "/sbin/ping", args, timeout: 4)
            if let m = r.output.firstMatch(of: #/time[=<]([\d.]+) ?ms/#), let ms = Double(m.1) { return (ms, nil) }
            if r.output.contains("cannot resolve") || r.output.contains("Unknown host") { return (nil, "имя не найдено") }
            if r.output.contains("No route to host") { return (nil, "нет маршрута") }
            return (nil, "нет ответа")
        case .tcp:
            guard let h = Validator.host(t.address), let p = UInt16(exactly: t.port), p > 0 else { return (nil, "некорректный адрес") }
            let (state, ms) = await PortProbe.check(host: h, port: p, timeout: 3)
            return state == .open ? (Double(ms ?? 0), nil) : (nil, state == .closed ? "порт закрыт" : "нет ответа")
        case .http:
            var s = t.address.trimmingCharacters(in: .whitespaces)
            if !s.contains("://") { s = "https://" + s }
            guard let u = URL(string: s) else { return (nil, "некорректный URL") }
            var req = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
            req.setValue("SysAdminTool/1.2 monitor", forHTTPHeaderField: "User-Agent")
            let start = Date()
            do {
                let (_, resp) = try await URLSession(configuration: .ephemeral).data(for: req)
                let ms = Date().timeIntervalSince(start) * 1000
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                return code < 400 ? (ms, nil) : (nil, "HTTP \(code)")
            } catch {
                return (nil, (error as NSError).localizedDescription)
            }
        }
    }
}

@MainActor
final class MonitorModel: ObservableObject {
    @Published var targets: [MonitorTarget] = Store.load("monitor.targets", as: [MonitorTarget].self) ?? [
        MonitorTarget(kind: .ping, address: "8.8.8.8"),
        MonitorTarget(kind: .ping, address: "1.1.1.1"),
        MonitorTarget(kind: .http, address: "https://www.apple.com"),
        MonitorTarget(kind: .tcp, address: "github.com", port: 22),
    ]
    @Published var status: [UUID: MonitorStatus] = [:]
    @Published var running = false
    @Published var interval = UserDefaults.standard.object(forKey: "monitor.interval") as? Double ?? 30 {
        didSet { UserDefaults.standard.set(interval, forKey: "monitor.interval") }
    }
    @Published var notify = UserDefaults.standard.bool(forKey: "monitor.notify") {
        didSet {
            UserDefaults.standard.set(notify, forKey: "monitor.notify")
            if notify { Task { _ = await Notifier.requestPermission() } }
        }
    }
    @Published var newKind: MonitorTarget.Kind = .ping
    @Published var newAddress = ""
    @Published var newPort = 443
    @Published var newComment = ""
    @Published var newGroup = ""
    /// Сообщение после загрузки или сохранения списка.
    @Published var notice: String?
    @Published var editing: MonitorTarget?
    /// Журнал падений, новые записи в конце.
    @Published private(set) var outages: [MonitorOutage] = Store.load("monitor.log", as: [MonitorOutage].self) ?? []
    @Published var showLog = false
    @Published var error: String?
    @Published var lastRound: Date?

    /// Сколько неудач подряд считать падением (защита от единичных потерь).
    static let failThreshold = 2
    static let maxOutages = 500
    static let intervals: [(Double, String)] = [(10, "10 с"), (30, "30 с"), (60, "1 мин"), (300, "5 мин")]

    private var task: Task<Void, Never>?

    var upCount: Int { targets.filter { status[$0.id]?.up == true }.count }
    var downCount: Int { targets.filter { status[$0.id]?.up == false }.count }

    // MARK: Группы

    var hasGroups: Bool { targets.contains { $0.group != nil } }
    var groups: [String] { Set(targets.compactMap(\.group)).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    /// Группы по алфавиту, узлы без группы — в конце.
    var sections: [MonitorSection] {
        let by = Dictionary(grouping: targets, by: \.group)
        var out = groups.map { MonitorSection(group: $0, items: by[$0] ?? []) }
        if let rest = by[nil] { out.append(MonitorSection(group: nil, items: rest)) }
        return out
    }

    func groupSummary(_ items: [MonitorTarget]) -> (text: String, down: Bool) {
        let ups = items.map { status[$0.id]?.up }
        if ups.allSatisfy({ $0 == nil }) { return ("узлов: \(items.count)", false) }
        return ("доступны \(ups.filter { $0 == true }.count) из \(items.count)", ups.contains(false))
    }

    /// «камеры» и «Камеры» — одна группа: берём уже принятое написание.
    private func canonicalGroup(_ s: String) -> String? {
        guard let g = MonitorTarget.cleanGroup(s) else { return nil }
        return targets.lazy.compactMap(\.group).first { $0.caseInsensitiveCompare(g) == .orderedSame } ?? g
    }

    func setGroup(_ id: UUID, _ group: String) {
        let g = canonicalGroup(group)
        guard let i = targets.firstIndex(where: { $0.id == id }) else { return }
        targets[i].group = g
        Store.save("monitor.targets", targets)
    }

    // MARK: Импорт и экспорт списка

    /// Добавляет новые узлы; у тех, что уже есть, обновляет комментарий и группу, если они заданы в файле.
    func merge(_ p: MonitorList.Parsed) -> String {
        var added: [MonitorTarget] = [], updated = 0, same = 0
        for r in p.rows {
            let g = r.group.flatMap { canonicalGroup($0) }
            if let i = targets.firstIndex(where: { $0.kind == r.kind && $0.port == r.port && $0.address.caseInsensitiveCompare(r.address) == .orderedSame }) {
                var t = targets[i]
                if let c = r.comment { t.comment = c }
                if let g { t.group = g }
                if t == targets[i] { same += 1 } else { targets[i] = t; updated += 1 }
            } else {
                let t = MonitorTarget(kind: r.kind, address: r.address, port: r.port, comment: r.comment, group: g)
                targets.append(t)
                added.append(t)
            }
        }
        Store.save("monitor.targets", targets)
        if running { for t in added { Task { await probe(t) } } }
        return MonitorList.summary(added: added.count, updated: updated, same: same, errors: p.errors)
    }

    func importList() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.allowsOtherFileTypes = true
        panel.message = "Список узлов: CSV или текст, по одному адресу в строке"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= MonitorList.maxBytes else { notice = "Файл слишком большой для списка узлов."; return }
            notice = merge(MonitorList.parse(try Data(contentsOf: url)))
        } catch { notice = "Не удалось прочитать файл: \(error.localizedDescription)" }
    }

    func exportList() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Узлы мониторинга.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let rows = sections.flatMap(\.items).map {
            MonitorList.Row(kind: $0.kind, address: $0.address, port: $0.port, comment: $0.comment, group: $0.group)
        }
        do { try MonitorList.export(rows).write(to: url, options: .atomic) } catch { notice = "Не удалось сохранить файл: \(error.localizedDescription)" }
    }

    /// Текст ошибки или nil, если узел можно проверять.
    nonisolated static func problem(_ kind: MonitorTarget.Kind, _ address: String, _ port: Int) -> String? {
        if address.isEmpty { return "Введите адрес" }
        if kind != .http, Validator.host(address) == nil { return "Некорректный адрес: \(address)" }
        if kind == .http, address.contains(where: \.isWhitespace) { return "Некорректный адрес: \(address)" }
        if kind == .tcp, !(1...65535).contains(port) { return "Порт от 1 до 65535" }
        return nil
    }

    func add() {
        let a = newAddress.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty else { return }
        error = Self.problem(newKind, a, newPort)
        guard error == nil else { return }
        let t = MonitorTarget(kind: newKind, address: a, port: newKind == .tcp ? newPort : 0,
                              comment: MonitorTarget.clean(newComment), group: canonicalGroup(newGroup))
        targets.append(t)
        Store.save("monitor.targets", targets)
        newAddress = ""
        newComment = ""
        if running { Task { await probe(t) } }
    }

    func remove(_ t: MonitorTarget) {
        targets.removeAll { $0.id == t.id }
        status[t.id] = nil
        closeOutage(t.id, .stopped)
        Store.save("monitor.targets", targets)
    }

    /// Изменить узел. Возвращает текст ошибки. При смене адреса статистика начинается заново.
    func update(_ id: UUID, kind: MonitorTarget.Kind, address: String, port: Int, comment: String, group: String) -> String? {
        let a = address.trimmingCharacters(in: .whitespaces)
        if let p = Self.problem(kind, a, port) { return p }
        guard let i = targets.firstIndex(where: { $0.id == id }) else { return nil }
        var t = targets[i]
        t.kind = kind
        t.address = a
        t.port = kind == .tcp ? port : 0
        t.comment = MonitorTarget.clean(comment)
        t.group = canonicalGroup(group)
        let moved = !t.sameEndpoint(targets[i])
        targets[i] = t
        Store.save("monitor.targets", targets)
        if moved {
            status[id] = nil
            closeOutage(id, .stopped)
            if running { Task { await probe(t) } }
        }
        return nil
    }

    // MARK: Журнал падений

    private func openOutage(_ t: MonitorTarget, since: Date, reason: String) {
        // Запись могла остаться с прошлого запуска: узел всё это время лежал.
        guard !outages.contains(where: { $0.target == t.id && $0.end == nil }) else { return }
        outages.append(MonitorOutage(target: t.id, label: t.label, comment: t.comment, reason: reason, start: since))
        if outages.count > Self.maxOutages { outages.removeFirst(outages.count - Self.maxOutages) }
        Store.save("monitor.log", outages)
    }

    private func closeOutage(_ id: UUID, _ mark: MonitorOutage.Mark?) {
        guard let i = outages.lastIndex(where: { $0.target == id && $0.end == nil }) else { return }
        outages[i].end = Date()
        outages[i].mark = mark
        Store.save("monitor.log", outages)
    }

    /// Незавершённые падения остаются.
    func clearLog() {
        outages.removeAll { $0.end != nil }
        Store.save("monitor.log", outages)
    }

    func start() {
        guard !running else { return }
        running = true
        UserDefaults.standard.set(true, forKey: "monitor.running")
        task = Task {
            while !Task.isCancelled {
                await withTaskGroup(of: Void.self) { g in
                    for t in targets { g.addTask { await self.probe(t) } }
                }
                lastRound = Date()
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        running = false
        UserDefaults.standard.set(false, forKey: "monitor.running")
    }

    /// Возобновить мониторинг после перезапуска приложения, если он был включён.
    func resumeIfNeeded() {
        if UserDefaults.standard.bool(forKey: "monitor.running") { start() }
    }

    private func probe(_ target: MonitorTarget) async {
        let (ms, err) = await MonitorProbe.check(target)
        // Узел могли убрать или изменить комментарий, пока шла проверка.
        guard let t = targets.first(where: { $0.id == target.id }), t.sameEndpoint(target) else { return }
        var s = status[t.id] ?? MonitorStatus()
        // Был ли перерыв в проверках (перезапуск, пауза, сон компьютера).
        let gap = s.lastCheck.map { Date().timeIntervalSince($0) > interval * 2 + 60 } ?? true
        s.lastCheck = Date()
        s.checks += 1
        s.history.append(ms)
        if s.history.count > 60 { s.history.removeFirst(s.history.count - 60) }
        s.lastMs = ms
        s.lastError = err
        if ms != nil {
            s.successes += 1
            s.failStreak = 0
            closeOutage(t.id, gap ? .approx : nil)
            if s.up != true {
                if s.alertedDown, notify {
                    Notifier.send("Снова доступен: \(t.fullLabel)", "Был недоступен \(Self.duration(Date().timeIntervalSince(s.since)))", id: "mon-\(t.id)")
                }
                s.up = true
                s.since = Date()
                s.alertedDown = false
            }
        } else {
            s.failStreak += 1
            if s.failStreak == 1 { s.failSince = Date() }
            if s.up == nil || (s.up == true && s.failStreak >= Self.failThreshold) {
                s.up = false
                s.since = Date()
            }
            if s.up == false, !s.alertedDown, s.failStreak >= Self.failThreshold {
                s.alertedDown = true
                openOutage(t, since: s.failSince, reason: err ?? "нет ответа")
                if notify { Notifier.send("Недоступен: \(t.fullLabel)", err ?? "нет ответа", id: "mon-\(t.id)") }
            }
        }
        status[t.id] = s
    }

    nonisolated static func duration(_ secs: TimeInterval) -> String {
        let s = Int(secs)
        if s < 60 { return "\(s) с" }
        if s < 3600 { return "\(s / 60) мин" }
        if s < 86400 { return "\(s / 3600) ч \(s % 3600 / 60) мин" }
        return "\(s / 86400) дн \(s % 86400 / 3600) ч"
    }

    var report: Report {
        guard !targets.isEmpty else { return Report() }
        var r = Report("Интервал проверки \(Int(interval)) с")
        r.metrics([
            RMetric("Узлов", "\(targets.count)"),
            RMetric("Доступны", "\(upCount)", .good),
            RMetric("Недоступны", "\(downCount)", downCount > 0 ? .bad : .muted),
        ])
        let withComments = targets.contains { $0.comment != nil }
        let withGroups = hasGroups
        let ordered = withGroups ? sections.flatMap(\.items) : targets
        r.table((withGroups ? ["Группа"] : []) + ["Узел"] + (withComments ? ["Комментарий"] : []) + ["Тип", "Состояние", ">Отклик", ">Доступность", ">Проверок", "В состоянии"], ordered.map { t in
            let s = status[t.id]
            let (state, tone): (String, RTone) = s?.up == true ? ("доступен", .good) : s?.up == false ? ("недоступен", .bad) : ("не проверен", .muted)
            let head = (withGroups ? [RCell(t.group ?? "—")] : []) + [RCell(t.label, mono: true)] + (withComments ? [RCell(t.comment ?? "")] : [])
            return head + [RCell(t.kind.rawValue), RCell(state, tone),
                    RCell(s?.lastMs.map { "\($0.fmt()) мс" } ?? s?.lastError ?? "—"),
                    RCell(s?.uptime.map { "\($0.fmt()) %" } ?? "—", (s?.uptime ?? 100) < 99 ? .warn : .plain),
                    RCell(s.map { "\($0.checks)" } ?? "—"), RCell(s.map { Self.duration(Date().timeIntervalSince($0.since)) } ?? "—")]
        })
        if !outages.isEmpty {
            r.heading("Журнал падений", outages.count > 50 ? "последние 50 из \(outages.count)" : nil)
            r.table(["Узел", "Комментарий", "Причина", "Начало", "Конец", "Длительность"], outages.suffix(50).reversed().map { o in
                [RCell(o.label, mono: true), RCell(o.comment ?? ""), RCell(o.reason), RCell(o.start.formatted(MonitorOutage.dateStyle)),
                 RCell(o.endText, o.end == nil ? .bad : .plain), RCell(o.durationText)]
            })
        }
        for t in targets {
            guard let h = status[t.id]?.history, h.count > 1 else { continue }
            r.chart(RChart(title: t.fullLabel, unit: "мс", series: [RSeries(name: "", values: h)],
                           marks: h.enumerated().filter { $0.element == nil }.map(\.offset)))
        }
        return r
    }
}

struct MonitorView: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        ToolPage(tool: .monitor, subtitle: "Проверка узлов по расписанию: ping, TCP-порт или HTTP, с уведомлением о падении и восстановлении",
                 report: { model.report }) {
            HStack {
                Picker("", selection: $model.newKind) {
                    ForEach(MonitorTarget.Kind.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .frame(width: 110)
                TextField(model.newKind == .http ? "https://example.com/health" : "адрес или имя", text: $model.newAddress)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit { model.add() }
                if model.newKind == .tcp {
                    TextField("порт", value: $model.newPort, format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 70)
                }
                TextField("комментарий", text: $model.newComment)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
                    .onSubmit { model.add() }
                MonitorGroupField(text: $model.newGroup, groups: model.groups)
                    .frame(width: model.groups.isEmpty ? 100 : 124)
                Button { model.add() } label: { Label("Добавить", systemImage: "plus") }
            }
            HStack(spacing: 14) {
                RunButton(isRunning: model.running, startTitle: "Начать мониторинг", start: model.start, stop: model.stop)
                Picker("Интервал", selection: $model.interval) {
                    ForEach(MonitorModel.intervals, id: \.0) { Text($0.1).tag($0.0) }
                }
                .frame(width: 160)
                Toggle("Уведомления", isOn: $model.notify).toggleStyle(.checkbox)
                Button { model.showLog = true } label: { Label("Журнал (\(model.outages.count))", systemImage: "clock.arrow.circlepath") }
                    .help("Журнал падений: когда узел упал, сколько лежал и почему")
                Menu {
                    Button("Импорт из файла…") { model.importList() }
                    Button("Экспорт в файл…") { model.exportList() }.disabled(model.targets.isEmpty)
                } label: { Label("Список", systemImage: "list.bullet") }
                .fixedSize()
                .help("Загрузить узлы из CSV или сохранить список для другого компьютера, телефона или Excel")
                Spacer(minLength: 0)
                if let d = model.lastRound {
                    Text(d.formatted(date: .omitted, time: .standard)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                        .help("Время последней проверки")
                }
            }
            if let e = model.error { Text(e).foregroundStyle(.red) }
            HStack(spacing: 10) {
                StatCard(title: "Узлов", value: "\(model.targets.count)")
                StatCard(title: "Доступны", value: "\(model.upCount)", color: .green)
                StatCard(title: "Недоступны", value: "\(model.downCount)", color: model.downCount > 0 ? .red : .primary)
                StatCard(title: "Состояние", value: model.running ? "идёт" : "остановлен", color: model.running ? .green : .secondary)
            }
            Table(of: MonitorTarget.self) {
                TableColumn("") { t in
                    let up = model.status[t.id]?.up
                    Circle().fill(up == true ? Color.green : up == false ? Color.red : Color.gray.opacity(0.4)).frame(width: 10, height: 10)
                }
                .width(16)
                TableColumn("Узел") { t in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(t.label).font(.system(.body, design: .monospaced)).lineLimit(1)
                        Text(t.kind.rawValue).font(.caption).foregroundStyle(.secondary)
                    }
                    .help(t.label)
                }
                .width(min: 120, ideal: 150, max: .infinity)
                TableColumn("Комментарий") { t in
                    if let c = t.comment {
                        Text(c).lineLimit(2).help(c)
                    } else {
                        Text("—").foregroundStyle(.secondary)
                    }
                }
                .width(min: 90, ideal: 120, max: .infinity)
                TableColumn("Ответ") { t in
                    let s = model.status[t.id]
                    if let ms = s?.lastMs {
                        Text("\(ms.fmt()) мс").monospacedDigit()
                    } else if let e = s?.lastError {
                        Text(e).foregroundStyle(.red).lineLimit(1).help(e)
                    } else {
                        Text("—").foregroundStyle(.secondary)
                    }
                }
                .width(min: 70, ideal: 75)
                TableColumn("Доступность") { t in
                    let s = model.status[t.id]
                    Text(s?.uptime.map { "\($0.fmt())%" } ?? "—")
                        .monospacedDigit()
                        .foregroundStyle((s?.uptime ?? 100) < 99 ? .orange : .primary)
                }
                .width(80)
                TableColumn("В состоянии") { t in
                    if let s = model.status[t.id], s.up != nil {
                        Text(MonitorModel.duration(Date().timeIntervalSince(s.since))).foregroundStyle(.secondary)
                    } else {
                        Text("—").foregroundStyle(.secondary)
                    }
                }
                .width(90)
                TableColumn("История") { t in
                    MTRHistory(samples: model.status[t.id]?.history ?? [])
                }
                .width(min: 60, ideal: 70)
                TableColumn("") { t in
                    HStack(spacing: 8) {
                        Button { model.editing = t } label: { Image(systemName: "pencil") }
                            .help("Изменить")
                        Button { model.remove(t) } label: { Image(systemName: "trash") }
                            .help("Убрать")
                    }
                    .buttonStyle(.borderless)
                }
                .width(48)
            } rows: {
                if model.hasGroups {
                    ForEach(model.sections) { g in
                        Section {
                            ForEach(g.items) { TableRow($0) }
                        } header: {
                            let sum = model.groupSummary(g.items)
                            HStack(spacing: 6) {
                                Text(g.title).fontWeight(.semibold)
                                Text(sum.text).foregroundStyle(sum.down ? .red : .secondary)
                            }
                        }
                    }
                } else {
                    ForEach(model.targets) { TableRow($0) }
                }
            }
            .contextMenu(forSelectionType: MonitorTarget.ID.self) { ids in
                if let t = model.targets.first(where: { ids.contains($0.id) }) {
                    Button("Изменить…") { model.editing = t }
                    if model.hasGroups {
                        Menu("Группа") {
                            ForEach(model.groups, id: \.self) { g in Button(g) { model.setGroup(t.id, g) }.disabled(t.group == g) }
                            Divider()
                            Button("Без группы") { model.setGroup(t.id, "") }.disabled(t.group == nil)
                        }
                    }
                    Button("Скопировать адрес") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(t.label, forType: .string)
                    }
                    Divider()
                    Button("Убрать") { model.remove(t) }
                }
            } primaryAction: { ids in
                model.editing = model.targets.first { ids.contains($0.id) }
            }
            .sheet(item: $model.editing) { MonitorEditSheet(model: model, target: $0) }
            .sheet(isPresented: $model.showLog) { MonitorLogSheet(model: model) }
            .alert("Список узлов", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
                Button("OK") {}
            } message: {
                Text(model.notice ?? "")
            }
            Text("Мониторинг работает, пока приложение открыто (окно можно свернуть), и продолжается после перезапуска. Узел считается упавшим после \(MonitorModel.failThreshold) неудачных проверок подряд.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Поле группы: можно вписать новую или выбрать из существующих.
struct MonitorGroupField: View {
    @Binding var text: String
    let groups: [String]
    var prompt = "группа"

    var body: some View {
        HStack(spacing: 4) {
            TextField(prompt, text: $text).textFieldStyle(.roundedBorder)
            if !groups.isEmpty {
                Menu {
                    ForEach(groups, id: \.self) { g in Button(g) { text = g } }
                    Divider()
                    Button("Без группы") { text = "" }
                } label: { Image(systemName: "folder") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Выбрать группу")
            }
        }
    }
}

/// Правка узла: тип, адрес, порт, комментарий и группа.
struct MonitorEditSheet: View {
    @ObservedObject var model: MonitorModel
    let target: MonitorTarget
    @Environment(\.dismiss) private var dismiss
    @State private var kind = MonitorTarget.Kind.ping
    @State private var address = ""
    @State private var port = 443
    @State private var comment = ""
    @State private var group = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Узел").font(.title2.bold())
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Проверка").foregroundStyle(.secondary)
                    Picker("", selection: $kind) {
                        ForEach(MonitorTarget.Kind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 130, alignment: .leading)
                }
                GridRow {
                    Text("Адрес").foregroundStyle(.secondary)
                    TextField(kind == .http ? "https://example.com/health" : "адрес или имя", text: $address)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                }
                if kind == .tcp {
                    GridRow {
                        Text("Порт").foregroundStyle(.secondary)
                        TextField("порт", value: $port, format: .number.grouping(.never))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 80)
                    }
                }
                GridRow {
                    Text("Комментарий").foregroundStyle(.secondary)
                    TextField("например, сервер 1С, отвечает Иванов", text: $comment)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Группа").foregroundStyle(.secondary)
                    MonitorGroupField(text: $group, groups: model.groups, prompt: "например, Камеры или Филиал 2")
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            Text("Комментарий виден в списке, в уведомлениях и в отчётах. При смене адреса, порта или типа статистика узла начинается заново.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Сохранить") {
                    error = model.update(target.id, kind: kind, address: address, port: port, comment: comment, group: group)
                    if error == nil { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500)
        .onAppear {
            kind = target.kind
            address = target.address
            port = target.port > 0 ? target.port : 443
            comment = target.comment ?? ""
            group = target.group ?? ""
        }
    }
}

/// Журнал падений.
struct MonitorLogSheet: View {
    @ObservedObject var model: MonitorModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Журнал падений").font(.title2.bold())
                Spacer()
                Text("Всего: \(model.outages.count)").foregroundStyle(.secondary)
            }
            Text("Падение записывается после \(MonitorModel.failThreshold) неудачных проверок подряд; начало — время первой из них. «Не более» — узел поднялся, пока мониторинг не работал. Хранятся последние \(MonitorModel.maxOutages) записей.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Table(Array(model.outages.reversed())) {
                TableColumn("") { o in
                    Circle().fill(o.end == nil ? Color.red : Color.gray.opacity(0.4)).frame(width: 8, height: 8)
                }
                .width(12)
                TableColumn("Узел") { o in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(o.label).font(.system(.body, design: .monospaced)).lineLimit(1)
                        if let c = o.comment { Text(c).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    .help(o.comment.map { "\(o.label) (\($0))" } ?? o.label)
                }
                .width(min: 160, ideal: 220, max: .infinity)
                TableColumn("Причина") { o in Text(o.reason).lineLimit(1).help(o.reason) }
                    .width(min: 90, ideal: 120)
                TableColumn("Начало") { o in Text(o.start.formatted(MonitorOutage.dateStyle)).monospacedDigit() }
                    .width(min: 100, ideal: 110)
                TableColumn("Конец") { o in
                    Text(o.endText).monospacedDigit().foregroundStyle(o.end == nil ? .red : .primary).lineLimit(1).help(o.endText)
                }
                .width(min: 100, ideal: 130)
                TableColumn("Длительность") { o in Text(o.durationText).lineLimit(1) }
                    .width(min: 90, ideal: 120)
            }
            .overlay {
                if model.outages.isEmpty { Text("Падений не было").foregroundStyle(.secondary) }
            }
            HStack {
                Button("Очистить журнал", role: .destructive) { confirmClear = true }
                    .disabled(!model.outages.contains { $0.end != nil })
                Spacer()
                Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 820, minHeight: 440)
        .confirmationDialog("Очистить журнал падений?", isPresented: $confirmClear) {
            Button("Очистить", role: .destructive) { model.clearLog() }
        } message: {
            Text("Завершённые падения будут удалены. Узлы, которые недоступны сейчас, останутся в журнале.")
        }
    }
}
