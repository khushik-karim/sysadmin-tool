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
    /// До какого времени узел не проверять (nil — проверять, distantFuture — пока не возобновят).
    var pausedUntil: Date?
    /// Узел, через который виден этот (роутер филиала). Пока тот лежит, об этом не сообщаем.
    var parent: UUID?
    /// Своё правило уведомлений (nil — как у группы или общее).
    var rule: AlertRule?

    var paused: Bool { pausedUntil.map { $0 > Date() } ?? false }
    var pauseText: String {
        guard let d = pausedUntil, d != .distantFuture else { return "без срока" }
        let time = d.formatted(date: .omitted, time: .shortened)
        return "до " + (Calendar.current.isDateInToday(d) ? time : d.formatted(.dateTime.day(.twoDigits).month(.twoDigits)) + " " + time)
    }

    /// Проверяется ли тот же самый адрес (комментарий не важен).
    func sameEndpoint(_ o: MonitorTarget) -> Bool { kind == o.kind && address == o.address && port == o.port }

    static func clean(_ s: String) -> String? {
        let t = s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : String(t.prefix(200))
    }
    static func cleanGroup(_ s: String) -> String? { clean(s).map { String($0.prefix(60)) } }

    /// Комментарий, а без него адрес: «Роутер офиса».
    var shortName: String { comment ?? label }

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
    var cause: UUID?            // недоступен из-за этого узла
    var held = false            // лежал вместе с узлом, от которого зависит
    var freeSince: Date?        // когда тот узел поднялся
    var slowRun = 0             // медленных ответов подряд
    var okRun = 0               // нормальных ответов подряд
    var slowAlerted = false     // о медленном отклике уже сообщили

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

/// Тихие часы: каждый день с одного времени до другого, можно через полночь. Время — в минутах от начала суток.
enum QuietHours {
    static let onKey = "monitor.quiet", fromKey = "monitor.quiet.from", toKey = "monitor.quiet.to"
    static let defaultFrom = 23 * 60, defaultTo = 7 * 60

    static var active: Bool {
        let d = UserDefaults.standard
        guard d.bool(forKey: onKey) else { return false }
        let c = Calendar.current.dateComponents([.hour, .minute], from: Date())
        return contains((c.hour ?? 0) * 60 + (c.minute ?? 0),
                        from: d.object(forKey: fromKey) as? Int ?? defaultFrom, to: d.object(forKey: toKey) as? Int ?? defaultTo)
    }

    static func contains(_ m: Int, from: Int, to: Int) -> Bool {
        from <= to ? m >= from && m < to : m >= from || m < to
    }
}

@MainActor
final class MonitorModel: ObservableObject {
    static let shared = MonitorModel()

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
    @Published var historyOf: MonitorTarget?
    /// Журнал падений, новые записи в конце.
    @Published private(set) var outages: [MonitorOutage] = Store.load("monitor.log", as: [MonitorOutage].self) ?? []
    @Published var showLog = false
    @Published var showSettings = false
    @Published var showMonth = false
    @Published var error: String?
    @Published var lastRound: Date?

    /// Правила групп; пустое имя — общее правило.
    @Published private(set) var rules: [String: AlertRule] = Store.load("monitor.rules", as: [String: AlertRule].self) ?? [:]
    @Published var showRules = false

    static let maxOutages = 500
    /// Сколько ждать зависимые узлы после восстановления главного: им нужно время загрузиться.
    static let graceSeconds = 120.0
    static let intervals: [(Double, String)] = [(10, "10 с"), (30, "30 с"), (60, "1 мин"), (300, "5 мин")]

    private var task: Task<Void, Never>?
    /// Не даёт системе усыплять программу без окна (сну компьютера не мешает).
    private var activity: NSObjectProtocol?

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
        let ups = items.filter { !$0.paused }.map { status[$0.id]?.up }
        let paused = items.count - ups.count
        if ups.isEmpty { return ("на паузе", false) }
        let tail = paused > 0 ? ", на паузе \(paused)" : ""
        if ups.allSatisfy({ $0 == nil }) { return ("узлов: \(items.count)" + tail, false) }
        return ("доступны \(ups.filter { $0 == true }.count) из \(ups.count)" + tail, ups.contains(false))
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

    // MARK: Правила уведомлений

    func rule(_ t: MonitorTarget) -> AlertRule { t.rule ?? rule(group: t.group) }
    /// Правило для узлов группы без своих.
    func rule(group: String?) -> AlertRule { group.flatMap { rules[$0] } ?? rules[""] ?? AlertRule() }

    /// nil — убрать правило группы. Пустое имя — общее правило.
    func setRule(_ group: String, _ r: AlertRule?) {
        rules[group] = r
        Store.save("monitor.rules", rules)
    }

    /// Правила групп из резервной копии.
    func mergeRules(_ list: [String: AlertRule]) {
        for (g, r) in list { rules[g.isEmpty ? "" : canonicalGroup(g) ?? g] = r }
        if !list.isEmpty { Store.save("monitor.rules", rules) }
    }

    // MARK: Зависимости

    /// Узлы, через которые виден этот: ближайший первым.
    private func ancestors(_ t: MonitorTarget) -> [MonitorTarget] {
        var out: [MonitorTarget] = [], seen: Set<UUID> = [t.id], next = t.parent
        while let id = next, seen.insert(id).inserted, let p = targets.first(where: { $0.id == id }) {
            out.append(p)
            next = p.parent
        }
        return out
    }

    func depends(_ t: MonitorTarget, on id: UUID) -> Bool { ancestors(t).contains { $0.id == id } }

    /// Самый дальний узел в цепочке, который сейчас не отвечает. Узлы на паузе не проверяются, поэтому пропускаем их.
    private func rootCause(_ t: MonitorTarget) -> MonitorTarget? {
        var cause: MonitorTarget?
        for a in ancestors(t) where !a.paused {
            guard (status[a.id]?.failStreak ?? 0) > 0 else { break }
            cause = a
        }
        return cause
    }

    func parent(of t: MonitorTarget) -> MonitorTarget? { t.parent.flatMap { id in targets.first { $0.id == id } } }
    func cause(of t: MonitorTarget) -> MonitorTarget? { status[t.id]?.cause.flatMap { id in targets.first { $0.id == id } } }

    /// От каких узлов может зависеть этот (без него самого и тех, кто зависит от него).
    func possibleParents(_ t: MonitorTarget) -> [MonitorTarget] { targets.filter { $0.id != t.id && !depends($0, on: t.id) } }

    /// Остальные узлы группы, кроме тех, от которых зависит сам узел.
    func groupMates(_ id: UUID, _ group: String) -> [MonitorTarget] {
        guard let g = canonicalGroup(group), let node = targets.first(where: { $0.id == id }) else { return [] }
        return targets.filter { $0.id != id && $0.group == g && !depends(node, on: $0.id) }
    }
    func groupDepends(_ id: UUID, _ group: String) -> Bool {
        let m = groupMates(id, group)
        return !m.isEmpty && m.allSatisfy { depends($0, on: id) }
    }

    /// Привязать к узлу всю его группу или отвязать. Уже заданные зависимости не трогаем.
    private func bindGroup(_ id: UUID, _ on: Bool) {
        guard let node = targets.first(where: { $0.id == id }), let g = node.group else { return }
        for m in groupMates(id, g) {
            guard let i = targets.firstIndex(where: { $0.id == m.id }) else { continue }
            if !on { if m.parent == id { targets[i].parent = nil } }
            else if m.parent == nil { targets[i].parent = id }
        }
    }

    // MARK: Пауза

    /// Название и длительность в секундах; nil — пока не возобновят.
    static let pauses: [(String, Double?)] = [("30 минут", 1800), ("1 час", 3600), ("4 часа", 4 * 3600), ("24 часа", 24 * 3600), ("Пока не возобновлю", nil)]

    func pause(_ items: [MonitorTarget], _ seconds: Double?) {
        let until = seconds.map { Date().addingTimeInterval($0) } ?? .distantFuture
        for i in targets.indices where items.contains(where: { $0.id == targets[i].id }) {
            targets[i].pausedUntil = until
            let id = targets[i].id
            if var s = status[id] {
                s.up = nil
                s.lastMs = nil
                s.lastError = nil
                s.failStreak = 0
                s.alertedDown = false
                s.cause = nil
                s.held = false
                s.freeSince = nil
                s.slowRun = 0
                s.okRun = 0
                s.slowAlerted = false
                status[id] = s
            }
            closeOutage(id, .stopped)
        }
        Store.save("monitor.targets", targets)
    }

    func resume(_ items: [MonitorTarget]) {
        for i in targets.indices where targets[i].pausedUntil != nil && items.contains(where: { $0.id == targets[i].id }) {
            targets[i].pausedUntil = nil
            let t = targets[i]
            if running { Task { await probe(t) } }
        }
        Store.save("monitor.targets", targets)
    }

    // MARK: Импорт и экспорт списка

    /// Добавляет новые узлы; у тех, что уже есть, обновляет комментарий и группу, если они заданы в файле.
    /// restoring — из резервной копии: если список ещё не меняли, примеры из него не нужны.
    func merge(_ p: MonitorList.Parsed, restoring: Bool = false) -> String {
        if restoring, !p.rows.isEmpty, !running, UserDefaults.standard.data(forKey: "monitor.targets") == nil { targets = [] }
        var added: [MonitorTarget] = [], updated = 0, same = 0, lost = 0
        var ids: [UUID] = [], untouched: Set<UUID> = []
        for r in p.rows {
            let g = r.group.flatMap { canonicalGroup($0) }
            if let i = targets.firstIndex(where: { $0.kind == r.kind && $0.port == r.port && $0.address.caseInsensitiveCompare(r.address) == .orderedSame }) {
                var t = targets[i]
                if let c = r.comment { t.comment = c }
                if let g { t.group = g }
                if let x = r.rule { t.rule = x }
                if t == targets[i] { same += 1; untouched.insert(t.id) } else { targets[i] = t; updated += 1 }
                ids.append(t.id)
            } else {
                let t = MonitorTarget(kind: r.kind, address: r.address, port: r.port, comment: r.comment, group: g,
                                      pausedUntil: r.paused ? .distantFuture : nil, rule: r.rule)
                targets.append(t)
                added.append(t)
                ids.append(t.id)
            }
        }
        // Зависимости — когда все узлы уже в списке.
        for (r, id) in zip(p.rows, ids) {
            guard let name = r.parent, let i = targets.firstIndex(where: { $0.id == id }) else { continue }
            let same_ = targets.filter { $0.label.caseInsensitiveCompare(name) == .orderedSame }
            guard let up = [.ping, .tcp, .http].lazy.compactMap({ k in same_.first { $0.kind == k } }).first else { lost += 1; continue }
            if up.id == id || targets[i].parent == up.id || depends(up, on: id) { continue }
            targets[i].parent = up.id
            if untouched.remove(id) != nil { same -= 1; updated += 1 }
        }
        Store.save("monitor.targets", targets)
        if running { for t in added where !t.paused { Task { await probe(t) } } }
        return MonitorList.summary(added: added.count, updated: updated, same: same, lost: lost, errors: p.errors)
    }

    func importList() {
        Platform.openFile([.commaSeparatedText, .plainText], message: "Список узлов: CSV или текст, по одному адресу в строке") { self.importList($0) }
    }

    private func importList(_ url: URL) {
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= MonitorList.maxBytes else { notice = "Файл слишком большой для списка узлов."; return }
            notice = merge(MonitorList.parse(try Data(contentsOf: url)))
        } catch { notice = "Не удалось прочитать файл: \(error.localizedDescription)" }
    }

    func exportList() {
        let rows = sections.flatMap(\.items).map {
            MonitorList.Row(kind: $0.kind, address: $0.address, port: $0.port, comment: $0.comment, group: $0.group, parent: parent(of: $0)?.label)
        }
        Platform.saveFile("Узлы мониторинга.csv", .commaSeparatedText, write: { try MonitorList.export(rows).write(to: $0, options: .atomic) }) {
            if case .failure(let e) = $0 { self.notice = "Не удалось сохранить файл: \(e.localizedDescription)" }
        }
    }

    var downTargets: [MonitorTarget] { targets.filter { status[$0.id]?.up == false } }

    /// Состояние одной строкой — для строки меню.
    var summary: String {
        if !running { return "Мониторинг остановлен" }
        if targets.isEmpty { return "Нет узлов для проверки" }
        let paused = targets.filter(\.paused).count
        if paused == targets.count { return "Все узлы на паузе" }
        return "Доступны \(upCount) из \(targets.count - paused)" + (paused > 0 ? ", на паузе \(paused)" : "") + (QuietHours.active ? ". Тихие часы" : "")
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
        let up = targets.first { $0.id == t.id }?.parent
        for i in targets.indices where targets[i].parent == t.id { targets[i].parent = up }
        targets.removeAll { $0.id == t.id }
        status[t.id] = nil
        closeOutage(t.id, .stopped)
        MonitorHistory.shared.remove(t.id)
        Store.save("monitor.targets", targets)
    }

    /// Изменить узел. Возвращает текст ошибки. При смене адреса статистика начинается заново.
    func update(_ id: UUID, kind: MonitorTarget.Kind, address: String, port: Int, comment: String, group: String,
                parent: UUID?, wholeGroup: Bool?, rule: AlertRule?) -> String? {
        let a = address.trimmingCharacters(in: .whitespaces)
        if let p = Self.problem(kind, a, port) { return p }
        guard let i = targets.firstIndex(where: { $0.id == id }) else { return nil }
        var t = targets[i]
        t.kind = kind
        t.address = a
        t.port = kind == .tcp ? port : 0
        t.comment = MonitorTarget.clean(comment)
        t.group = canonicalGroup(group)
        t.rule = rule
        t.parent = possibleParents(t).contains { $0.id == parent } ? parent : nil
        let moved = !t.sameEndpoint(targets[i])
        targets[i] = t
        if let wholeGroup { bindGroup(id, wholeGroup) }
        Store.save("monitor.targets", targets)
        if moved {
            status[id] = nil
            closeOutage(id, .stopped)
            MonitorHistory.shared.remove(id)
            if running { Task { await probe(t) } }
        }
        return nil
    }

    // MARK: Журнал падений

    private func openOutage(_ t: MonitorTarget, since: Date, reason: String, behind: Int) {
        // Запись могла остаться с прошлого запуска: узел всё это время лежал.
        guard !outages.contains(where: { $0.target == t.id && $0.end == nil }) else { return }
        outages.append(MonitorOutage(target: t.id, label: t.label, comment: t.comment, reason: reason, start: since))
        Telegram.shared.down(outages[outages.count - 1], group: t.group, behind: behind, rule: rule(t))
        if outages.count > Self.maxOutages { outages.removeFirst(outages.count - Self.maxOutages) }
        Store.save("monitor.log", outages)
    }

    private func closeOutage(_ id: UUID, _ mark: MonitorOutage.Mark?) {
        guard let i = outages.lastIndex(where: { $0.target == id && $0.end == nil }) else { return }
        outages[i].end = Date()
        outages[i].mark = mark
        if mark != .stopped, let t = targets.first(where: { $0.id == id }) { Telegram.shared.up(outages[i], group: t.group, rule: rule(t)) }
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
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Мониторинг узлов")
        task = Task {
            while !Task.isCancelled {
                await withTaskGroup(of: Void.self) { g in
                    for t in targets { g.addTask { await self.probe(t) } }
                }
                if Task.isCancelled { break }
                settle()
                lastRound = Date()
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    #if os(iOS)
    /// Проверка, пока программа свёрнута: несколько кругов сразу, чтобы одна потеря не считалась падением.
    func checkInBackground() async {
        guard running else { return }
        for n in 0..<min(5, targets.map { rule($0).fails }.max() ?? 2) {
            if n > 0 { try? await Task.sleep(for: .seconds(2)) }
            let list = n == 0 ? targets : targets.filter { status[$0.id]?.lastError != nil }
            if list.isEmpty { break }
            await withTaskGroup(of: Void.self) { g in for t in list { g.addTask { await self.probe(t) } } }
        }
        settle()
        lastRound = Date()
        MonitorHistory.shared.flushAll()
    }
    #endif

    func stop() {
        task?.cancel()
        task = nil
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        running = false
        MonitorHistory.shared.flushAll()
        UserDefaults.standard.set(false, forKey: "monitor.running")
    }

    /// Возобновить мониторинг после перезапуска приложения, если он был включён.
    func resumeIfNeeded() {
        if UserDefaults.standard.bool(forKey: "monitor.running") { start() }
    }

    private func probe(_ target: MonitorTarget) async {
        guard !target.paused else { return }
        let (ms, err) = await MonitorProbe.check(target)
        // Узел могли убрать или изменить комментарий, пока шла проверка.
        guard let t = targets.first(where: { $0.id == target.id }), t.sameEndpoint(target), !t.paused else { return }
        MonitorHistory.shared.record(t.id, ms: ms)
        var s = status[t.id] ?? MonitorStatus()
        let rule = rule(t)
        // Был ли перерыв в проверках (перезапуск, пауза, сон компьютера).
        let gap = s.lastCheck.map { Date().timeIntervalSince($0) > interval * 2 + 60 } ?? true
        s.lastCheck = Date()
        s.checks += 1
        s.history.append(ms)
        if s.history.count > 60 { s.history.removeFirst(s.history.count - 60) }
        s.lastMs = ms
        s.lastError = err
        if let ms, rule.slow > 0, ms > Double(rule.slow) { s.slowRun += 1; s.okRun = 0 } else { s.slowRun = 0; s.okRun = ms == nil ? 0 : s.okRun + 1 }
        if ms != nil {
            s.successes += 1
            s.failStreak = 0
            s.cause = nil
            s.held = false
            s.freeSince = nil
            closeOutage(t.id, gap ? .approx : nil)
            if s.up != true {
                if s.alertedDown, notify, rule.channel.toDevice, !rule.silent() {
                    Notifier.send("Снова доступен: \(t.fullLabel)", "Был недоступен \(Self.duration(Date().timeIntervalSince(s.since)))", id: "mon-\(t.id)")
                }
                s.up = true
                s.since = Date()
                s.alertedDown = false
            }
        } else {
            s.failStreak += 1
            if s.failStreak == 1 { s.failSince = Date() }
            if s.up == nil || (s.up == true && s.failStreak >= rule.fails) {
                s.up = false
                s.since = Date()
            }
        }
        status[t.id] = s
    }

    /// После каждого круга проверок: о каких падениях сообщить. Ждём весь круг, чтобы знать, жив ли узел, от которого зависит упавший.
    private func settle() {
        for t in targets where !t.paused { checkSlow(t) }
        for t in targets where !t.paused {
            let rule = rule(t)
            guard var s = status[t.id], s.up == false, !s.alertedDown else { continue }
            defer { status[t.id] = s }
            if let c = rootCause(t) {
                s.cause = c.id
                if status[c.id]?.up == false { s.held = true }
                s.freeSince = nil
                continue
            }
            s.cause = nil
            if s.held {
                let since = s.freeSince ?? Date()
                s.freeSince = since
                if Date().timeIntervalSince(since) < Self.graceSeconds { continue }
                s.held = false
            }
            // В тихие часы ждём: если узел не поднимется до их конца, падение запишется тогда, с настоящим началом.
            guard s.failStreak >= rule.fails, !rule.silent() else { continue }
            s.alertedDown = true
            s.slowAlerted = false
            let reason = s.lastError ?? "нет ответа"
            let behind = targets.filter { !$0.paused && (status[$0.id]?.failStreak ?? 0) > 0 && status[$0.id]?.alertedDown == false && depends($0, on: t.id) }.count
            openOutage(t, since: s.failSince, reason: reason, behind: behind)
            if notify, rule.channel.toDevice { Notifier.send("Недоступен: \(t.fullLabel)", reason + (behind > 0 ? ". За ним недоступны ещё узлы: \(behind)" : ""), id: "mon-\(t.id)") }
        }
    }

    /// Узел отвечает, но долго: сообщаем один раз и ещё раз, когда отклик вернулся в норму.
    private func checkSlow(_ t: MonitorTarget) {
        guard var s = status[t.id], s.up == true else { return }
        let r = rule(t)
        if s.slowAlerted, r.slow == 0 { s.slowAlerted = false; status[t.id] = s; return }
        let start = !s.slowAlerted && r.slow > 0 && s.slowRun >= AlertRule.slowStreak
        guard start || (s.slowAlerted && s.okRun >= AlertRule.slowStreak), !r.silent() else { return }
        s.slowAlerted = start
        status[t.id] = s
        let title = (start ? "Медленно отвечает: " : "Отклик снова в норме: ") + t.fullLabel
        let body = "\(Int((s.lastMs ?? 0).rounded())) мс, порог \(r.slow) мс"
        if notify, r.channel.toDevice { Notifier.send(title, body, id: "slow-\(t.id)") }
        Telegram.shared.note((start ? "🟠 " : "🟢 ") + title + "\n" + body, rule: r)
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
            let (state, tone): (String, RTone) = t.paused ? ("на паузе", .muted) : s?.up == true ? ("доступен", .good) : s?.up == false ? (cause(of: t).map { ("недоступен из-за «\($0.shortName)»", .warn) } ?? ("недоступен", .bad)) : ("не проверен", .muted)
            let head = (withGroups ? [RCell(t.group ?? "—")] : []) + [RCell(t.label, mono: true)] + (withComments ? [RCell(t.comment ?? "")] : [])
            return head + [RCell(t.kind.rawValue), RCell(state, tone),
                    RCell(s?.lastMs.map { "\($0.fmt()) мс" } ?? s?.lastError ?? "—"),
                    RCell(s?.uptime.map { "\($0.fmt()) %" } ?? "—", (s?.uptime ?? 100) < 99 ? .warn : .plain),
                    RCell(s.map { "\($0.checks)" } ?? "—"), RCell(s.map { Self.duration(Date().timeIntervalSince($0.since)) } ?? "—")]
        })
        let past = ordered.map { t in (t, [1.0, 7, 30].map { MonitorHistory.shared.total(t.id, last: $0 * 86400) }) }.filter { $0.1[2].total > 0 }
        if !past.isEmpty {
            r.heading("Доступность за период", nil)
            r.table(["Узел", "Комментарий", ">Сутки", ">7 дней", ">30 дней", ">Средний отклик"], past.map { t, p in
                [RCell(t.label, mono: true), RCell(t.comment ?? "")] + p.map { RCell(MonitorHistory.percent($0.share), ($0.share ?? 1) < 0.99 ? .warn : .plain) } + [RCell(p[2].avg.map { "\($0.fmt()) мс" } ?? "—")]
            })
        }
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
    @AppStorage(Background.key) private var background = false

    var body: some View {
        ToolPage(tool: .monitor, subtitle: "Проверка узлов по расписанию: ping, TCP-порт или HTTP, с уведомлением о падении и восстановлении",
                 report: { model.report }) {
            Bar {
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
            Bar(spacing: 14) {
                RunButton(isRunning: model.running, startTitle: "Начать", start: model.start, stop: model.stop)
                Picker("Интервал", selection: $model.interval) {
                    ForEach(MonitorModel.intervals, id: \.0) { Text($0.1).tag($0.0) }
                }
                .frame(width: 160)
                Button { model.showSettings = true } label: { Label("Настройки", systemImage: "gearshape") }
                    .help("Уведомления, работа в фоне и автозапуск")
                Button { model.showLog = true } label: { Label("Журнал (\(model.outages.count))", systemImage: "clock.arrow.circlepath") }
                    .help("Журнал падений: когда узел упал, сколько лежал и почему")
                Button { model.showRules = true } label: { Label("Правила", systemImage: "bell") }
                    .help("Когда и куда сообщать: для всех узлов, для группы или для одного узла")
                Button { model.showMonth = true } label: { Label("Отчёт", systemImage: "doc.text") }
                    .help("Отчёт о доступности за месяц: PDF для руководителя или заказчика")
                Menu {
                    Button("Импорт из файла…") { model.importList() }
                    Button("Экспорт в файл…") { model.exportList() }.disabled(model.targets.isEmpty)
                } label: { Label("Список", systemImage: "list.bullet") }
                .fixedSize()
                .help("Загрузить узлы из CSV или сохранить список для другого компьютера, телефона или Excel")
                Spacer(minLength: 0)
            }
            if let e = model.error { Text(e).foregroundStyle(.red) }
            Bar(spacing: 10) {
                StatCard(title: "Узлов", value: "\(model.targets.count)")
                StatCard(title: "Доступны", value: "\(model.upCount)", color: .green)
                StatCard(title: "Недоступны", value: "\(model.downCount)", color: model.downCount > 0 ? .red : .primary)
                StatCard(title: model.lastRound.map { "Проверка в \($0.formatted(date: .omitted, time: .standard))" } ?? "Состояние", value: !model.running ? "остановлен" : QuietHours.active ? "тихие часы" : "идёт", color: model.running ? .green : .secondary)
            }
            Table(of: MonitorTarget.self) {
                TableColumn("") { t in
                    let up = model.status[t.id]?.up
                    Circle().fill(up == true ? Color.green : up == false ? (model.cause(of: t) != nil ? Color.orange : Color.red) : Color.gray.opacity(0.4)).frame(width: 10, height: 10)
                }
                .width(16)
                TableColumn("Узел") { t in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(t.label).font(.system(.body, design: .monospaced)).lineLimit(1)
                        Text(t.kind.rawValue + (model.parent(of: t).map { " · за «\($0.shortName)»" } ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .help(t.label + (model.parent(of: t).map { "\nЗависит от узла \($0.fullLabel)" } ?? ""))
                }
                .width(min: 120, ideal: 140, max: .infinity)
                TableColumn("Комментарий") { t in
                    if let c = t.comment {
                        Text(c).lineLimit(2).help(c)
                    } else {
                        Text("—").foregroundStyle(.secondary)
                    }
                }
                .width(min: 90, ideal: 105, max: .infinity)
                TableColumn("Ответ") { t in
                    let s = model.status[t.id]
                    if t.paused {
                        Text("пауза").foregroundStyle(.secondary)
                    } else if let ms = s?.lastMs {
                        let r = model.rule(t), slow = r.slow > 0 && ms > Double(r.slow)
                        Text("\(ms.fmt()) мс").monospacedDigit().foregroundStyle(slow ? .orange : .primary).help(slow ? "Дольше порога \(r.slow) мс" : "")
                    } else if let c = model.cause(of: t) {
                        Text("нет связи").foregroundStyle(.orange).lineLimit(1)
                            .help("Не отвечает узел \(c.fullLabel), от которого зависит этот. Отдельного уведомления и записи в журнале не будет.")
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
                    if t.paused {
                        Text(t.pauseText).foregroundStyle(.secondary).lineLimit(1).help("На паузе \(t.pauseText)")
                    } else if let s = model.status[t.id], s.up != nil {
                        Text(MonitorModel.duration(Date().timeIntervalSince(s.since))).foregroundStyle(.secondary)
                    } else {
                        Text("—").foregroundStyle(.secondary)
                    }
                }
                .width(90)
                TableColumn("История") { t in
                    Button { model.historyOf = t } label: {
                        if let h = model.status[t.id]?.history, !h.isEmpty {
                            MTRHistory(samples: h).contentShape(Rectangle())
                        } else {
                            Image(systemName: "chart.xyaxis.line").foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("История за 30 дней")
                    .accessibilityLabel("История за 30 дней")
                }
                .width(min: 60, ideal: 70)
                TableColumn("") { t in
                    HStack(spacing: 8) {
                        MonitorPauseButton(model: model, items: [t])
                        Button { model.editing = t } label: { Image(systemName: "pencil") }
                            .help("Изменить")
                        Button { model.remove(t) } label: { Image(systemName: "trash") }
                            .help("Убрать")
                    }
                    .buttonStyle(.borderless)
                }
                .width(72)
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
                                MonitorPauseButton(model: model, items: g.items).buttonStyle(.borderless)
                            }
                        }
                    }
                } else {
                    ForEach(model.targets) { TableRow($0) }
                }
            }
            .contextMenu(forSelectionType: MonitorTarget.ID.self) { ids in
                if let t = model.targets.first(where: { ids.contains($0.id) }) {
                    Button("История за 30 дней…") { model.historyOf = t }
                    Button("Изменить…") { model.editing = t }
                    if model.hasGroups {
                        Menu("Группа") {
                            ForEach(model.groups, id: \.self) { g in Button(g) { model.setGroup(t.id, g) }.disabled(t.group == g) }
                            Divider()
                            Button("Без группы") { model.setGroup(t.id, "") }.disabled(t.group == nil)
                        }
                    }
                    if t.paused {
                        Button("Возобновить проверки") { model.resume([t]) }
                    } else {
                        Menu("Приостановить") {
                            ForEach(MonitorModel.pauses, id: \.0) { p in Button(p.0) { model.pause([t], p.1) } }
                        }
                    }
                    Button("Скопировать адрес") {
                        Clipboard.copy(t.label)
                    }
                    Divider()
                    Button("Убрать") { model.remove(t) }
                }
            } primaryAction: { ids in
                model.editing = model.targets.first { ids.contains($0.id) }
            }
            .sheet(item: $model.editing) { MonitorEditSheet(model: model, target: $0) }
            .sheet(item: $model.historyOf) { MonitorHistorySheet(model: model, target: $0) }
            .sheet(isPresented: $model.showLog) { MonitorLogSheet(model: model) }
            .sheet(isPresented: $model.showMonth) { MonthReportSheet(model: model) }
            .sheet(isPresented: $model.showRules) { AlertRulesSheet(model: model) }
            .sheet(isPresented: $model.showSettings) { MonitorSettingsSheet(model: model) }
            .alert("Список узлов", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
                Button("OK") {}
            } message: {
                Text(model.notice ?? "")
            }
            #if os(iOS)
            Text("Проверки идут, пока программа открыта. Свёрнутую программу \(Platform.deviceWord) будит сам и лишь изредка, поэтому для постоянного наблюдения нужен компьютер. Сколько неудач подряд считать падением, задаётся в «Правилах» (сейчас \(model.rule(group: nil).fails)).")
                .font(.caption).foregroundStyle(.secondary)
            #else
            Text("\(background ? "Мониторинг работает и с закрытым окном: значок в строке меню." : "Мониторинг работает, пока приложение открыто. Чтобы он шёл и с закрытым окном, включите «Работать в фоне» в настройках.") Сколько неудач подряд считать падением, задаётся в «Правилах» (сейчас \(model.rule(group: nil).fails)). Нажмите на столбик «История», чтобы увидеть графики за 30 дней.")
                .font(.caption).foregroundStyle(.secondary)
            #endif
        }
    }
}

/// Пауза для узла или всей группы; если на паузе все — кнопка возобновляет.
struct MonitorPauseButton: View {
    let model: MonitorModel
    let items: [MonitorTarget]

    var body: some View {
        if items.allSatisfy(\.paused) {
            Button { model.resume(items) } label: { Image(systemName: "play.fill") }
                .help(items.count == 1 ? "Возобновить проверки (пауза \(items[0].pauseText))" : "Возобновить проверки группы")
                .accessibilityLabel("Возобновить")
        } else {
            Menu {
                Text(items.count == 1 ? "Не проверять" : "Не проверять всю группу")
                ForEach(MonitorModel.pauses, id: \.0) { p in Button(p.0) { model.pause(items, p.1) } }
                if items.contains(where: \.paused) {
                    Divider()
                    Button("Возобновить все") { model.resume(items) }
                }
            } label: { Image(systemName: "pause") }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(items.count == 1 ? "Приостановить проверки" : "Приостановить всю группу")
            .accessibilityLabel("Приостановить")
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
    @State private var parent: UUID?
    @State private var wholeGroup = false
    @State private var wasWhole = false
    @State private var ownRule = false
    @State private var rule = AlertRule()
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
                GridRow {
                    Text("Зависит от").foregroundStyle(.secondary)
                    Picker("", selection: $parent) {
                        Text("ни от кого").tag(UUID?.none)
                        ForEach(model.possibleParents(target)) { Text($0.fullLabel).tag(UUID?.some($0.id)) }
                    }
                    .labelsHidden()
                }
                if !model.groupMates(target.id, group).isEmpty {
                    GridRow {
                        Text("")
                        Toggle("Вся группа зависит от этого узла", isOn: $wholeGroup)
                    }
                }
            }
            Toggle("Своё правило уведомлений", isOn: $ownRule).toggleStyle(.checkbox)
            if ownRule { AlertRuleEditor(rule: $rule).padding(.leading, Platform.isPhone ? 0 : 20) }
            else { Text("Сейчас как у \(MonitorTarget.cleanGroup(group).map { model.rules[$0] != nil ? "группы" : "всех" } ?? "всех"): \(model.rule(group: MonitorTarget.cleanGroup(group)).summary).").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if let error { Text(error).foregroundStyle(.red) }
            Text("Если узел виден через другой, например камеры через роутер филиала, укажите его в «Зависит от»: когда роутер упадёт, придёт одно уведомление, а не по одному на каждую камеру.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Комментарий виден в списке, в уведомлениях и в отчётах. При смене адреса, порта или типа статистика узла начинается заново.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Сохранить") {
                    error = model.update(target.id, kind: kind, address: address, port: port, comment: comment, group: group,
                                         parent: parent, wholeGroup: wholeGroup == wasWhole ? nil : wholeGroup, rule: ownRule ? rule : nil)
                    if error == nil { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .sheetSize(width: 500)
        .onAppear {
            kind = target.kind
            address = target.address
            port = target.port > 0 ? target.port : 443
            comment = target.comment ?? ""
            group = target.group ?? ""
            parent = model.parent(of: target)?.id
            wasWhole = model.groupDepends(target.id, group)
            wholeGroup = wasWhole
            ownRule = target.rule != nil
            rule = model.rule(target)
        }
    }
}

/// Уведомления, работа в фоне и автозапуск.
struct MonitorSettingsSheet: View {
    @ObservedObject var model: MonitorModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var telegram = Telegram.shared
    @ObservedObject private var digest = Digest.shared
    @AppStorage(Background.key) private var background = false
    @AppStorage(QuietHours.onKey) private var quiet = false
    @AppStorage(QuietHours.fromKey) private var quietFrom = QuietHours.defaultFrom
    @AppStorage(QuietHours.toKey) private var quietTo = QuietHours.defaultTo
    #if os(macOS)
    @State private var atLogin = Background.atLogin
    #endif
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Настройки мониторинга").font(.title2.bold())
            row("Уведомления", "Сообщать, когда узел упал и когда поднялся.", $model.notify)
            row("Тихие часы", "Проверки идут, но без тревог и записей в журнале: удобно для ночных перезагрузок. Если узел не поднялся к концу тихих часов, падение запишется с настоящим временем начала. Сообщения в Telegram подождут до конца тихих часов.", $quiet)
            if quiet {
                HStack {
                    Text("Каждый день с")
                    DatePicker("", selection: time($quietFrom), displayedComponents: .hourAndMinute).labelsHidden()
                    Text("до")
                    DatePicker("", selection: time($quietTo), displayedComponents: .hourAndMinute).labelsHidden()
                }
                .padding(.leading, 20)
            }
            #if os(macOS)
            row("Работать в фоне", "Окно можно закрыть: проверки продолжатся, а в строке меню останется значок с числом недоступных узлов. Полностью закрыть программу: ⌘Q или «Завершить» в меню значка.", $background)
            row("Запускать при входе в систему", "Без окна, сразу в строку меню.", Binding(get: { atLogin }, set: { on in
                message = Background.setAtLogin(on)
                atLogin = Background.atLogin
            }))
            .disabled(!background)
            #endif
            Divider()
            row("Сообщать в Telegram", "Падения и восстановления пришлёт ваш бот. В Telegram уходят адреса, комментарии и группы узлов.", $telegram.on)
            if telegram.on { telegramFields }
            if let message { Text(message).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .sheetSize(width: 480)
        #if os(macOS)
        .onChange(of: background) {
            StatusBar.shared.refresh()
            // Без работы в фоне автозапуск только открывал бы окно при каждом входе.
            if !background, atLogin { _ = Background.setAtLogin(false); atLogin = Background.atLogin }
        }
        #endif
    }

    /// Минуты от начала суток как время для DatePicker.
    private func time(_ m: Binding<Int>) -> Binding<Date> {
        Binding(get: { Calendar.current.date(bySettingHour: m.wrappedValue / 60, minute: m.wrappedValue % 60, second: 0, of: Date()) ?? Date() }, set: {
            let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
            m.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        })
    }

    private var telegramFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Создайте бота у @BotFather и вставьте его токен. Затем напишите боту любое сообщение и нажмите «Найти чат».").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Text("Токен")
                    SecureField("123456789:ABC…", text: $telegram.token).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Чат")
                    HStack {
                        TextField("номер или @канал", text: $telegram.chat).textFieldStyle(.roundedBorder)
                        Button("Найти чат") { Task { await telegram.findChats() } }
                    }
                }
                if telegram.found.count > 1 {
                    GridRow {
                        Text("Найдены")
                        Picker("", selection: $telegram.chat) {
                            if !telegram.found.contains(where: { $0.id == telegram.chat }) { Text("Выберите чат").tag(telegram.chat) }
                            ForEach(telegram.found) { Text($0.title).tag($0.id) }
                        }
                        .labelsHidden()
                    }
                }
            }
            HStack {
                Button("Отправить проверку") { Task { await telegram.test() } }
                if telegram.busy { ProgressView().controlSize(.small) }
            }
            Bar {
                Picker("Сводка", selection: $digest.mode) { ForEach(Digest.modes, id: \.0) { Text($0.1).tag($0.0) } }.fixedSize()
                if digest.mode > 0 {
                    Text("в")
                    DatePicker("", selection: time($digest.minute), displayedComponents: .hourAndMinute).labelsHidden()
                    Button("Прислать сейчас") { telegram.note(digest.text()) }
                }
            }
            if digest.mode > 0 { Text("Одно сообщение: доступность, падения, новые устройства, сертификаты и домены, которые скоро закончатся.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if let s = telegram.status {
                Text(s).font(.callout).foregroundStyle(telegram.failed ? .orange : .green).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 20)
        .disabled(telegram.busy)
    }

    private func row(_ title: String, _ hint: String, _ value: Binding<Bool>) -> some View {
        Toggle(isOn: value) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
    }
}

/// Поля одного правила.
struct AlertRuleEditor: View {
    @Binding var rule: AlertRule

    private var fails: [Int] { Set(AlertRule.failChoices + [rule.fails]).sorted() }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Считать падением", selection: $rule.fails) {
                ForEach(fails, id: \.self) { Text($0 == 1 ? "первую неудачу" : "\($0) неудач\($0 < 5 ? "и" : "") подряд").tag($0) }
            }.fixedSize()
            Bar(spacing: 8) {
                Toggle("Предупреждать, если отклик дольше", isOn: Binding(get: { rule.slow > 0 }, set: { rule.slow = $0 ? 200 : 0 })).toggleStyle(.checkbox)
                if rule.slow > 0 {
                    TextField("мс", value: Binding(get: { rule.slow }, set: { rule.slow = min(AlertRule.maxSlow, max(1, $0)) }), format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder).frame(width: 70)
                    Text("мс")
                }
            }
            Bar(spacing: 8) {
                Toggle("Только в эти часы", isOn: Binding(get: { rule.from != nil }, set: { rule.from = $0 ? 8 * 60 : nil; rule.to = $0 ? 20 * 60 : nil })).toggleStyle(.checkbox)
                if rule.from != nil {
                    DatePicker("", selection: Self.time(Binding(get: { rule.from ?? 480 }, set: { rule.from = $0 })), displayedComponents: .hourAndMinute).labelsHidden()
                    Text("до")
                    DatePicker("", selection: Self.time(Binding(get: { rule.to ?? 1200 }, set: { rule.to = $0 })), displayedComponents: .hourAndMinute).labelsHidden()
                }
            }
            Toggle("Только по будням", isOn: $rule.weekdays).toggleStyle(.checkbox)
            Toggle("Сообщать и в тихие часы", isOn: $rule.always).toggleStyle(.checkbox)
            Picker("Куда", selection: $rule.channel) { ForEach(AlertRule.Channel.allCases) { Text($0.title).tag($0) } }.fixedSize()
        }
    }

    static func time(_ m: Binding<Int>) -> Binding<Date> {
        Binding(get: { Calendar.current.date(bySettingHour: m.wrappedValue / 60, minute: m.wrappedValue % 60, second: 0, of: Date()) ?? Date() }, set: {
            let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
            m.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        })
    }
}

/// Правила уведомлений: общее и для каждой группы.
struct AlertRulesSheet: View {
    @ObservedObject var model: MonitorModel
    @Environment(\.dismiss) private var dismiss
    @State private var group = ""

    private var own: Bool { group.isEmpty || model.rules[group] != nil }
    private var special: [MonitorTarget] { model.targets.filter { $0.rule != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Правила уведомлений").font(.title2.bold())
            Picker("Для кого", selection: $group) {
                Text("Все узлы").tag("")
                ForEach(model.groups, id: \.self) { Text("Группа «\($0)»").tag($0) }
            }.fixedSize()
            if !group.isEmpty {
                Toggle("Своё правило для группы", isOn: Binding(get: { own }, set: { model.setRule(group, $0 ? model.rule(group: nil) : nil) })).toggleStyle(.checkbox)
            }
            if own {
                AlertRuleEditor(rule: Binding(get: { model.rule(group: group) }, set: { model.setRule(group, $0) })).id(group)
            } else { Text("Как у всех: \(model.rule(group: nil).summary).").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if !special.isEmpty {
                Divider()
                Text("Со своим правилом: " + special.map(\.shortName).joined(separator: ", ")).font(.callout).foregroundStyle(.secondary).lineLimit(4).fixedSize(horizontal: false, vertical: true)
            }
            Text("Важнее всего правило узла (кнопка «Изменить»), затем группы, затем общее. Если узел упал не в свои часы и не поднялся, сообщение придёт, когда они начнутся, а в журнале будет настоящее время падения. О медленном отклике сообщаем после \(AlertRule.slowStreak) таких ответов подряд.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !model.notify { Text("Уведомления программы сейчас выключены: включите их в «Настройках» мониторинга.").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack { Spacer(); Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .sheetSize(width: 480)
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
            Text("Падение записывается после нескольких неудачных проверок подряд (сколько — в «Правилах»); начало — время первой из них. «Не более» — узел поднялся, пока мониторинг не работал. Хранятся последние \(MonitorModel.maxOutages) записей.")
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
        .sheetSize(minWidth: 820, minHeight: 440)
        .confirmationDialog("Очистить журнал падений?", isPresented: $confirmClear) {
            Button("Очистить", role: .destructive) { model.clearLog() }
        } message: {
            Text("Завершённые падения будут удалены. Узлы, которые недоступны сейчас, останутся в журнале.")
        }
    }
}
