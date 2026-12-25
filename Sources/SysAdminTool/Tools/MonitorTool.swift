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

    static func clean(_ s: String) -> String? {
        let t = s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : String(t.prefix(200))
    }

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
    @Published var editing: MonitorTarget?
    @Published var error: String?
    @Published var lastRound: Date?

    /// Сколько неудач подряд считать падением (защита от единичных потерь).
    static let failThreshold = 2
    static let intervals: [(Double, String)] = [(10, "10 с"), (30, "30 с"), (60, "1 мин"), (300, "5 мин")]

    private var task: Task<Void, Never>?

    var upCount: Int { targets.filter { status[$0.id]?.up == true }.count }
    var downCount: Int { targets.filter { status[$0.id]?.up == false }.count }

    func add() {
        let a = newAddress.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty else { return }
        if newKind != .http, Validator.host(a) == nil { error = "Некорректный адрес: \(a)"; return }
        if newKind == .tcp, !(1...65535).contains(newPort) { error = "Порт от 1 до 65535"; return }
        error = nil
        let t = MonitorTarget(kind: newKind, address: a, port: newKind == .tcp ? newPort : 0,
                              comment: MonitorTarget.clean(newComment))
        targets.append(t)
        Store.save("monitor.targets", targets)
        newAddress = ""
        newComment = ""
        if running { Task { await probe(t) } }
    }

    func remove(_ t: MonitorTarget) {
        targets.removeAll { $0.id == t.id }
        status[t.id] = nil
        Store.save("monitor.targets", targets)
    }

    func setComment(_ id: UUID, _ text: String) {
        guard let i = targets.firstIndex(where: { $0.id == id }) else { return }
        targets[i].comment = MonitorTarget.clean(text)
        Store.save("monitor.targets", targets)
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
        guard let t = targets.first(where: { $0.id == target.id }) else { return }
        var s = status[t.id] ?? MonitorStatus()
        s.checks += 1
        s.history.append(ms)
        if s.history.count > 60 { s.history.removeFirst(s.history.count - 60) }
        s.lastMs = ms
        s.lastError = err
        if ms != nil {
            s.successes += 1
            s.failStreak = 0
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
            if s.up == nil || (s.up == true && s.failStreak >= Self.failThreshold) {
                s.up = false
                s.since = Date()
            }
            if s.up == false, !s.alertedDown, s.failStreak >= Self.failThreshold {
                s.alertedDown = true
                if notify { Notifier.send("Недоступен: \(t.fullLabel)", err ?? "нет ответа", id: "mon-\(t.id)") }
            }
        }
        status[t.id] = s
    }

    static func duration(_ secs: TimeInterval) -> String {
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
        r.table(["Узел"] + (withComments ? ["Комментарий"] : []) + ["Тип", "Состояние", ">Отклик", ">Доступность", ">Проверок", "В состоянии"], targets.map { t in
            let s = status[t.id]
            let (state, tone): (String, RTone) = s?.up == true ? ("доступен", .good) : s?.up == false ? ("недоступен", .bad) : ("не проверен", .muted)
            let head = [RCell(t.label, mono: true)] + (withComments ? [RCell(t.comment ?? "")] : [])
            return head + [RCell(t.kind.rawValue), RCell(state, tone),
                    RCell(s?.lastMs.map { "\($0.fmt()) мс" } ?? s?.lastError ?? "—"),
                    RCell(s?.uptime.map { "\($0.fmt()) %" } ?? "—", (s?.uptime ?? 100) < 99 ? .warn : .plain),
                    RCell(s.map { "\($0.checks)" } ?? "—"), RCell(s.map { Self.duration(Date().timeIntervalSince($0.since)) } ?? "—")]
        })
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
                    .frame(width: 190)
                    .onSubmit { model.add() }
                Button { model.add() } label: { Label("Добавить", systemImage: "plus") }
            }
            HStack(spacing: 14) {
                RunButton(isRunning: model.running, startTitle: "Начать мониторинг", start: model.start, stop: model.stop)
                Picker("Интервал", selection: $model.interval) {
                    ForEach(MonitorModel.intervals, id: \.0) { Text($0.1).tag($0.0) }
                }
                .frame(width: 160)
                Toggle("Уведомления", isOn: $model.notify).toggleStyle(.checkbox)
                Spacer()
                if let d = model.lastRound {
                    Text("последняя проверка \(d.formatted(date: .omitted, time: .standard))").foregroundStyle(.secondary)
                }
            }
            if let e = model.error { Text(e).foregroundStyle(.red) }
            HStack(spacing: 10) {
                StatCard(title: "Узлов", value: "\(model.targets.count)")
                StatCard(title: "Доступны", value: "\(model.upCount)", color: .green)
                StatCard(title: "Недоступны", value: "\(model.downCount)", color: model.downCount > 0 ? .red : .primary)
                StatCard(title: "Состояние", value: model.running ? "идёт" : "остановлен", color: model.running ? .green : .secondary)
            }
            Table(model.targets) {
                TableColumn("") { t in
                    let up = model.status[t.id]?.up
                    Circle().fill(up == true ? Color.green : up == false ? Color.red : Color.gray.opacity(0.4)).frame(width: 10, height: 10)
                }
                .width(16)
                TableColumn("Узел") { t in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(t.label).font(.system(.body, design: .monospaced)).lineLimit(1)
                        HStack(spacing: 4) {
                            Text(t.kind.rawValue).foregroundStyle(.secondary)
                            if let c = t.comment { Text("· \(c)").lineLimit(1) }
                        }
                        .font(.caption)
                    }
                    .help(t.fullLabel)
                }
                .width(min: 160, ideal: 200, max: .infinity)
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
                .width(min: 70, ideal: 90)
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
                .width(min: 90, ideal: 100)
                TableColumn("") { t in
                    HStack(spacing: 8) {
                        Button { model.editing = t } label: { Image(systemName: "pencil") }
                            .help("Комментарий")
                        Button { model.remove(t) } label: { Image(systemName: "trash") }
                            .help("Убрать")
                    }
                    .buttonStyle(.borderless)
                }
                .width(48)
            }
            .contextMenu(forSelectionType: MonitorTarget.ID.self) { ids in
                if let t = model.targets.first(where: { ids.contains($0.id) }) {
                    Button("Комментарий…") { model.editing = t }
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
            .sheet(item: $model.editing) { MonitorCommentSheet(model: model, target: $0) }
            Text("Мониторинг работает, пока приложение открыто (окно можно свернуть), и продолжается после перезапуска. Узел считается упавшим после \(MonitorModel.failThreshold) неудачных проверок подряд.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Комментарий к узлу мониторинга.
struct MonitorCommentSheet: View {
    @ObservedObject var model: MonitorModel
    let target: MonitorTarget
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Комментарий к узлу").font(.title2.bold())
            Text("\(target.label) · \(target.kind.rawValue)")
                .font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
            TextField("например, сервер 1С, отвечает Иванов", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            Text("Виден в списке, в уведомлениях и в отчётах. Пустое поле убирает комментарий.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Сохранить", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { text = target.comment ?? "" }
    }

    private func save() {
        model.setComment(target.id, text)
        dismiss()
    }
}
