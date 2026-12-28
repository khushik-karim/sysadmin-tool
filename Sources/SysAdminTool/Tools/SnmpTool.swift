import SwiftUI
import Charts

@MainActor
final class SnmpModel: ObservableObject {
    @Published var host = UserDefaults.standard.string(forKey: "snmp.host") ?? ""
    /// Работает как пароль, поэтому на диск не сохраняется.
    @Published var community = "public"
    /// 1, 2 (v2c) или 3.
    @Published var version = UserDefaults.standard.object(forKey: "snmp.version") as? Int ?? (UserDefaults.standard.object(forKey: "snmp.v2") as? Bool == false ? 1 : 2)
    /// Пароли на диск не сохраняются, как и community.
    @Published var v3 = SnmpV3(user: UserDefaults.standard.string(forKey: "snmp.v3.user") ?? "",
                               auth: UserDefaults.standard.string(forKey: "snmp.v3.auth").flatMap(SnmpV3.Auth.init) ?? .sha1,
                               priv: UserDefaults.standard.string(forKey: "snmp.v3.priv").flatMap(SnmpV3.Priv.init) ?? .aes128)
    @Published var interval = UserDefaults.standard.object(forKey: "snmp.interval") as? Int ?? 10
    @Published var onlyUp = true
    @Published var selected: UInt32?

    @Published private(set) var running = false
    @Published private(set) var status = ""
    @Published private(set) var failed = false
    @Published private(set) var info: SnmpInfo?
    @Published private(set) var ports: [SnmpPort] = []
    @Published private(set) var sensors: [SnmpSensor] = []
    @Published private(set) var target = ""
    @Published private(set) var started: Date?

    private var task: Task<Void, Never>?
    private var client: SnmpClient?

    var shown: [SnmpPort] { onlyUp ? ports.filter(\.up) : ports }
    var chosen: SnmpPort? { ports.first { $0.id == selected } }
    var newErrors: UInt64 { ports.reduce(0) { $0 + $1.newErrors } }
    var newDrops: UInt64 { ports.reduce(0) { $0 + $1.newDrops } }
    var hottest: SnmpSensor? { sensors.max { $0.value < $1.value } }

    /// «адрес» или «адрес:порт».
    static func split(_ s: String) -> (String, Int)? {
        let t = s.trimmingCharacters(in: .whitespaces)
        // Одно двоеточие — порт, несколько — адрес IPv6.
        let p = t.split(separator: ":", omittingEmptySubsequences: false)
        guard p.count == 2 else { return Validator.host(t).map { ($0, 161) } }
        guard let h = Validator.host(String(p[0])), let n = Int(p[1]), (1...65535).contains(n) else { return nil }
        return (h, n)
    }

    func stop() {
        guard running else { return }
        client?.cancel()
        task?.cancel()
        running = false
        status += status.isEmpty ? "" : " · остановлено"
    }

    func start() {
        stop()
        guard let (h, port) = Self.split(host) else { failed = true; status = "Введите адрес устройства, например 192.168.1.1"; return }
        v3.user = v3.user.trimmingCharacters(in: .whitespaces)
        if version == 3, let e = v3.problem { failed = true; status = e; return }
        let comm = community.isEmpty ? "public" : community, v2 = version != 1, v3 = version == 3 ? v3 : nil
        UserDefaults.standard.set(host, forKey: "snmp.host")
        UserDefaults.standard.set(version, forKey: "snmp.version")
        if let v3 {
            UserDefaults.standard.set(v3.user, forKey: "snmp.v3.user")
            UserDefaults.standard.set(v3.auth.rawValue, forKey: "snmp.v3.auth"); UserDefaults.standard.set(v3.priv.rawValue, forKey: "snmp.v3.priv")
        }
        info = nil; ports = []; sensors = []; selected = nil; started = nil
        target = host.trimmingCharacters(in: .whitespaces)
        running = true; failed = false
        status = "Подключаюсь к \(target)…"
        task = Task { await run(h, port, comm, v2, v3) }
    }

    private func run(_ h: String, _ port: Int, _ comm: String, _ v2: Bool, _ v3: SnmpV3?) async {
        func work<T>(_ f: @escaping @Sendable () throws -> T) async throws -> T {
            let r = try await Task.detached(priority: .userInitiated) { try f() }.value
            try Task.checkCancellation()
            return r
        }
        do {
            let c = try await work { try SnmpClient(host: h, port: port, community: comm, v2: v2, v3: v3) }
            client = c
            let dev = SnmpDevice(c)
            info = try await work { try dev.info() }
            status = "Читаю список портов…"
            var list = try await work { try dev.ports() }
            var base = Date(), agentAt = Date(), agent = info?.agentUptime, sensorsAt = Date.distantPast, first = true
            while !Task.isCancelled {
                do {
                    let round = Date()
                    let k = try await work { try dev.counters() }
                    let t = dev.readAt
                    if !first { info = try await work { try dev.info() } }
                    let up = info?.agentUptime
                    let read = Date()
                    let reset = !first && SnmpMath.rebooted(agent, up, sec: read.timeIntervalSince(agentAt))
                    if !first, k.keys.contains(where: { i in !list.contains { $0.id == i } }) {
                        let known = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
                        list = try await work { try dev.ports() }.map { known[$0.id] ?? $0 }
                    }
                    // Некоторые агенты обновляют счётчики раз в 15 секунд: одинаковые показания не считаем нулевой скоростью.
                    let same = !first && !reset && t.timeIntervalSince(base) < 60
                        && list.allSatisfy { p in k[p.id].map { $0.c.octIn == p.last.octIn && $0.c.octOut == p.last.octOut } ?? true }
                    for i in list.indices {
                        guard let v = k[list[i].id] else { list[i].oper = 0; list[i].inRate = nil; list[i].outRate = nil; continue }
                        list[i].admin = v.admin; list[i].oper = v.oper
                        if first { list[i].last = v.c }
                        else if !same { SnmpMath.apply(&list[i], v.c, sec: t.timeIntervalSince(base), reset: reset, now: t) }
                    }
                    if !same { base = t }
                    if !first { agent = up; agentAt = read }
                    ports = list
                    if t.timeIntervalSince(sensorsAt) >= 30 { sensors = try await work { try dev.sensors() }; sensorsAt = t }
                    if started == nil { started = t }
                    if selected == nil, !first { selected = list.max { max($0.inRate ?? -1, $0.outRate ?? -1) < max($1.inRate ?? -1, $1.outRate ?? -1) }?.id }
                    failed = false
                    status = "Обновлено в \(Self.clock.string(from: t))" + (first ? " · скорость появится через несколько секунд" : reset ? " · устройство перезагружалось" : "")
                    let wait = first ? 3 : max(1, Double(interval) - Date().timeIntervalSince(round))
                    first = false
                    try await Task.sleep(for: .seconds(wait))
                } catch let e as SnmpError {
                    if case .cancelled = e { return }
                    try Task.checkCancellation()
                    if first { throw e }
                    // Устройство пропало: ждём его, показания остаются на экране.
                    for i in list.indices { list[i].inRate = nil; list[i].outRate = nil; list[i].history.append(SnmpPoint(time: Date(), i: nil, o: nil)) }
                    ports = list; failed = true
                    status = "Нет ответа с \(Self.clock.string(from: Date())), пробую снова"
                    try await Task.sleep(for: .seconds(Double(interval)))
                }
            }
        } catch {
            if Task.isCancelled || error is CancellationError { return }
            failed = true
            status = error.localizedDescription
            running = false
        }
    }

    static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    // MARK: Отчёт

    static func loadTone(_ v: Double?) -> RTone { v.map { $0 < 70 ? .good : $0 < 90 ? .warn : .bad } ?? .muted }
    static func heatTone(_ v: Double?) -> RTone { v.map { $0 < 60 ? .good : $0 < 75 ? .warn : .bad } ?? .muted }
    static func cpuTone(_ v: Double?) -> RTone { loadTone(v) }

    var report: Report {
        guard let info else { return Report() }
        var r = Report("Устройство \(target)" + (info.name.isEmpty ? "" : ", \(info.name)"))
        r.metrics([
            RMetric("Время работы", SnmpMath.uptime(info.uptime)),
            RMetric("Активных портов", "\(ports.filter(\.up).count) из \(ports.count)"),
            RMetric("Температура", hottest.map { "\($0.value.fmt(0)) °C" } ?? "—", Self.heatTone(hottest?.value), note: hottest?.name),
            RMetric("Процессор", info.cpu.map { "\($0.fmt(0)) %" } ?? "—", Self.cpuTone(info.cpu)),
            RMetric("Новых ошибок", "\(newErrors)", newErrors > 0 ? .bad : .good),
        ])
        r.notes(notes)
        if let p = chosen, p.history.count > 1 {
            let u = SnmpMath.unit(p.history.flatMap { [$0.i ?? 0, $0.o ?? 0] }.max() ?? 0)
            r.chart(RChart(title: "Нагрузка порта \(p.name)", unit: u.1,
                           series: [RSeries(name: "Входящий", values: p.history.map { $0.i.map { $0 / u.0 } }),
                                    RSeries(name: "Исходящий", values: p.history.map { $0.o.map { $0 / u.0 } }, tone: .warn)],
                           xLabels: p.history.map { Self.clock.string(from: $0.time) }))
        }
        r.heading("Порты")
        r.table(["Порт", "Описание", "Состояние", ">Скорость", ">Входящий", ">Исходящий", ">Загрузка", ">Ошибки", ">Отброшено"], shown.map { p in
            [RCell(p.name, mono: true), RCell(p.alias), RCell(p.state, p.up ? .good : .muted), RCell(p.speed > 0 ? SnmpMath.rate(p.speed) : "—"),
             RCell(SnmpMath.rate(p.inRate)), RCell(SnmpMath.rate(p.outRate)), RCell(p.load.map { "\($0.fmt(1)) %" } ?? "—", Self.loadTone(p.load)),
             RCell(Self.count(p.errors, p.newErrors), p.newErrors > 0 ? .bad : .plain), RCell(Self.count(p.drops, p.newDrops), p.newDrops > 0 ? .warn : .plain)]
        })
        if !sensors.isEmpty {
            r.heading("Температура")
            r.table(["Датчик", ">Температура"], sensors.map { [RCell($0.name), RCell("\($0.value.fmt(1)) °C", Self.heatTone($0.value))] })
        }
        r.heading("Устройство")
        r.pairs([("Имя", info.name), ("Описание", info.descr), ("Расположение", info.location), ("Контакт", info.contact)]
            .filter { !$0.1.isEmpty }.map { ($0.0, RCell($0.1)) })
        return r
    }

    /// Всего и прибавка за время наблюдения.
    static func count(_ total: UInt64?, _ new: UInt64) -> String { total.map { "\($0)" + (new > 0 ? " (+\(new))" : "") } ?? "—" }

    var notes: [(RTone, String)] {
        var n: [(RTone, String)] = []
        let bad = ports.filter { $0.newErrors > 0 }.sorted { $0.newErrors > $1.newErrors }
        if !bad.isEmpty {
            n.append((.bad, "За время наблюдения прибавились ошибки: " + bad.prefix(8).map { "\($0.name) +\($0.newErrors)" }.joined(separator: ", ")
                + (bad.count > 8 ? " и ещё портов: \(bad.count - 8)" : "") + ". Частые причины: кабель, разъём, несовпадение дуплекса."))
        }
        for p in ports { if let l = p.load, l >= 80 { n.append((.warn, "Порт \(p.name) загружен на \(l.fmt(0)) %.")) } }
        if let h = hottest, h.value >= 60 { n.append((h.value >= 75 ? .bad : .warn, "\(h.name): \(h.value.fmt(0)) °C, проверьте охлаждение.")) }
        if let c = info?.cpu, c >= 80 { n.append((.warn, "Процессор загружен на \(c.fmt(0)) %.")) }
        if n.isEmpty, ports.contains(where: { $0.inRate != nil }) { n.append((.good, "Новых ошибок нет, порты не перегружены.")) }
        return Array(n.prefix(12))
    }
}

struct SnmpView: View {
    @ObservedObject var model: SnmpModel
    @ObservedObject private var watch = SnmpWatch.shared
    @State private var showWatch = false

    static func color(_ t: RTone) -> Color {
        switch t { case .good: .green; case .warn: .orange; case .bad: .red; case .muted: .secondary; default: .primary }
    }

    var body: some View {
        ToolPage(tool: .snmp, subtitle: "Нагрузка портов, ошибки, время работы и температура роутера, коммутатора или сервера", report: { model.report }) {
            HStack(spacing: 10) {
                TextField("Адрес устройства", text: $model.host)
                    .textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced))
                    .frame(minWidth: 110).onSubmit { if !model.running { model.start() } }
                if model.version != 3 {
                    TextField("community", text: $model.community)
                        .textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced)).frame(width: 130)
                        .help("Строка доступа SNMP, задаётся на устройстве. Не сохраняется после закрытия программы.")
                }
                Picker("Версия", selection: $model.version) { Text("v3").tag(3); Text("v2c").tag(2); Text("v1").tag(1) }.frame(width: 120)
                Picker("Интервал", selection: $model.interval) { ForEach([5, 10, 30, 60], id: \.self) { Text("\($0) с").tag($0) } }.frame(width: 140)
                    .onChange(of: model.interval) { UserDefaults.standard.set(model.interval, forKey: "snmp.interval") }
                RunButton(isRunning: model.running, start: model.start, stop: model.stop)
                Button { showWatch = true } label: {
                    Label(watch.devices.isEmpty ? "Слежение" : "Слежение (\(watch.devices.count))", systemImage: watch.alerts > 0 ? "bell.badge.fill" : "bell")
                        .foregroundStyle(watch.alerts > 0 ? Color.orange : .primary)
                }
                .help("Опрашивать устройства в фоне и сообщать о превышении порогов")
            }
            .sheet(isPresented: $showWatch) { SnmpWatchSheet(model: model) }
            if model.version == 3 { SnmpV3Row(access: $model.v3) { if !model.running { model.start() } }.disabled(model.running) }

            if !model.status.isEmpty {
                Text(model.status).font(.callout).foregroundStyle(model.failed ? Color.red : .secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }

            if let info = model.info {
                HStack(spacing: 10) {
                    StatCard(title: "Устройство", value: info.name.isEmpty ? model.target : info.name)
                    StatCard(title: "Время работы", value: SnmpMath.uptime(info.uptime))
                    StatCard(title: "Активные порты", value: "\(model.ports.filter(\.up).count) из \(model.ports.count)")
                    StatCard(title: "Температура", value: model.hottest.map { "\($0.value.fmt(0)) °C" } ?? "—", color: Self.color(SnmpModel.heatTone(model.hottest?.value)))
                        .help(model.sensors.isEmpty ? "Устройство не сообщает температуру" : model.sensors.map { "\($0.name): \($0.value.fmt(1)) °C" }.joined(separator: "\n"))
                    StatCard(title: "Процессор", value: info.cpu.map { "\($0.fmt(0)) %" } ?? "—", color: Self.color(SnmpModel.cpuTone(info.cpu)))
                    StatCard(title: "Новые ошибки", value: "\(model.newErrors)", color: model.newErrors > 0 ? .red : .green)
                        .help("Ошибки на портах с начала наблюдения")
                }
                if let p = model.chosen { chart(p) }
                HStack {
                    Toggle("Только активные порты", isOn: $model.onlyUp).toggleStyle(.checkbox)
                    Spacer()
                    if !info.descr.isEmpty { Text(info.descr).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(info.descr).textSelection(.enabled) }
                }
                table
            } else {
                ContentUnavailableView("Опрос по SNMP", systemImage: Tool.snmp.icon, description:
                    Text("Введите адрес устройства и его community, а для SNMPv3 — пользователя и пароли. SNMP нужно заранее включить в настройках устройства и разрешить чтение. Поддерживаются версии v1, v2c и v3; программа только читает и ничего не меняет."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func chart(_ p: SnmpPort) -> some View {
        let u = SnmpMath.unit(p.history.flatMap { [$0.i ?? 0, $0.o ?? 0] }.max() ?? 0)
        return Card {
            HStack(spacing: 14) {
                Text("Порт \(p.name)").font(.headline)
                if !p.alias.isEmpty { Text(p.alias).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                legend(.accentColor, "Входящий \(SnmpMath.rate(p.inRate))")
                legend(.orange, "Исходящий \(SnmpMath.rate(p.outRate))")
            }
            Chart {
                ForEach(Array(p.history.enumerated()), id: \.offset) { n, s in
                    let part = p.history[..<n].filter { $0.i == nil }.count   // разрыв там, где данных нет
                    if let i = s.i { LineMark(x: .value("Время", s.time), y: .value(u.1, i / u.0), series: .value("", "in\(part)")).foregroundStyle(Color.accentColor) }
                    if let o = s.o { LineMark(x: .value("Время", s.time), y: .value(u.1, o / u.0), series: .value("", "out\(part)")).foregroundStyle(Color.orange) }
                }
            }
            .chartYAxisLabel(u.1).frame(height: 130)
        }
    }

    private func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 5) { Circle().fill(c).frame(width: 8, height: 8); Text(t).font(.callout).monospacedDigit() }
    }

    private var table: some View {
        Table(model.shown, selection: $model.selected) {
            TableColumn("Порт") { p in
                HStack(spacing: 7) {
                    Circle().fill(p.up ? Color.green : p.admin == 2 ? .gray : .red).frame(width: 8, height: 8).help(p.state)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.name).font(.system(.body, design: .monospaced)).lineLimit(1)
                        if !p.alias.isEmpty { Text(p.alias).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                }
            }.width(min: 110, ideal: 150)
            TableColumn("Скорость") { p in Text(p.speed > 0 ? SnmpMath.rate(p.speed) : "—").foregroundStyle(.secondary) }.width(min: 70, ideal: 80)
            TableColumn("Входящий") { p in Text(SnmpMath.rate(p.inRate)).monospacedDigit() }.width(min: 75, ideal: 88)
            TableColumn("Исходящий") { p in Text(SnmpMath.rate(p.outRate)).monospacedDigit() }.width(min: 75, ideal: 88)
            TableColumn("Загрузка") { p in
                HStack(spacing: 6) {
                    ProgressView(value: p.load ?? 0, total: 100).tint(Self.color(SnmpModel.loadTone(p.load))).frame(width: 42)
                    Text(p.load.map { "\($0.fmt(1)) %" } ?? "—").monospacedDigit()
                }
            }.width(min: 95, ideal: 100)
            TableColumn("Ошибки") { p in Text(SnmpModel.count(p.errors, p.newErrors)).monospacedDigit().foregroundStyle(p.newErrors > 0 ? Color.red : .primary) }.width(min: 70, ideal: 85)
            TableColumn("Отброшено") { p in Text(SnmpModel.count(p.drops, p.newDrops)).monospacedDigit().foregroundStyle(p.newDrops > 0 ? Color.orange : .primary) }.width(min: 70, ideal: 90)
        }
    }
}

/// Пользователь, проверка и шифрование SNMPv3 одной строкой.
struct SnmpV3Row: View {
    @Binding var access: SnmpV3
    var submit: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            TextField("пользователь", text: $access.user).font(.system(.body, design: .monospaced)).frame(minWidth: 90)
            Picker("Проверка", selection: $access.auth) { ForEach(SnmpV3.Auth.allCases) { Text($0.title).tag($0) } }.fixedSize()
            SecureField("пароль проверки", text: $access.authPass).frame(minWidth: 90).disabled(access.auth == .none)
            Picker("Шифрование", selection: Binding(get: { access.cipher }, set: { access.priv = $0 })) { ForEach(SnmpV3.Priv.allCases) { Text($0.title).tag($0) } }.fixedSize().disabled(access.auth == .none)
            SecureField("пароль шифрования", text: $access.privPass).frame(minWidth: 90).disabled(access.cipher == .none)
        }
        .textFieldStyle(.roundedBorder).onSubmit(submit)
        .help("Те же значения, что заданы пользователю SNMPv3 на устройстве. Пароли не сохраняются после закрытия программы.")
    }
}
