import SwiftUI

@MainActor
final class LanSpeedModel: ObservableObject {
    @Published var host = UserDefaults.standard.string(forKey: "lanspeed.host") ?? ""
    @Published var code = UserDefaults.standard.string(forKey: "lanspeed.code") ?? "" { didSet { UserDefaults.standard.set(code, forKey: "lanspeed.code") } }
    @Published var seconds = 10
    @Published private(set) var running = false
    @Published private(set) var searching = false
    @Published private(set) var peers: [LanSpeed.Peer] = []
    @Published private(set) var status = ""
    @Published private(set) var failed = false
    @Published private(set) var result: LanSpeed.Result?
    @Published private(set) var target = ""

    // Приём не запоминается: после перезапуска программы он выключен.
    @Published private(set) var receiving = false
    @Published private(set) var receiveText = ""
    @Published private(set) var receiveError: String?

    private var client: LanSpeedClient?, server: LanSpeedServer?, watch: Task<Void, Never>?

    func search() {
        guard !searching, !running else { return }
        searching = true; failed = false; status = "Ищу устройства с включённым приёмом…"
        Task {
            let p = await Task.detached { LanSpeedClient.discover() }.value
            searching = false; peers = p
            guard !running else { return }
            status = p.isEmpty ? "Никого не нашёл. Включите приём на втором устройстве или введите его адрес вручную" : "Выберите устройство и начните замер"
            if p.count == 1 { choose(p[0]) }
        }
    }

    func choose(_ p: LanSpeed.Peer) {
        host = p.port == LanSpeed.port ? p.ip : p.id
        if let a = LanAgents.shared.find(host: host) { code = a.code }
    }

    nonisolated static func split(_ s: String) -> (String, Int)? {
        let p = s.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard let f = p.first, let h = Validator.host(String(f)), p.count <= 2 else { return nil }
        if p.count == 1 { return (h, LanSpeed.port) }
        guard let n = Int(p[1]), (1...65535).contains(n) else { return nil }
        return (h, n)
    }

    func start() {
        guard !running else { return }
        if LanAgents.shared.busy { failed = true; status = "Идёт замер агентов, подождите"; return }
        guard let (h, port) = Self.split(host) else { failed = true; status = "Найдите устройство или введите его адрес"; return }
        UserDefaults.standard.set(host, forKey: "lanspeed.host")
        target = host.trimmingCharacters(in: .whitespaces)
        let c = LanSpeedClient(code: code), ms = seconds * 1000
        LanAgents.shared.manual = true; client = c; running = true; failed = false; result = LanSpeed.Result(); status = "Подключаюсь к \(target)…"
        Task {
            do {
                let r: LanSpeed.Result = try await withCheckedThrowingContinuation { k in
                    DispatchQueue.global(qos: .userInitiated).async {
                        k.resume(with: Swift.Result { try c.run(host: h, port: port, ms: ms) { r in Task { @MainActor in if self.client === c { self.show(r) } } } })
                    }
                }
                result = r; status = "Готово: \(Self.title(r))"
            } catch is CancellationError { status = "Остановлено"
            } catch { failed = true; status = error.localizedDescription }
            client = nil; running = false; LanAgents.shared.manual = false
        }
    }

    func stop() { client?.cancel() }

    private func show(_ r: LanSpeed.Result) {
        result = r
        status = "\(Self.title(r)) · " + (r.phase == .ping ? "измеряю задержку" : r.phase == .down ? "измеряю приём" : "измеряю передачу")
    }

    static func title(_ r: LanSpeed.Result) -> String { r.system.isEmpty ? r.name : "\(r.name) (\(r.system))" }

    func receive(_ on: Bool) {
        watch?.cancel(); server?.stop(); server = nil; receiving = false; receiveText = ""; receiveError = nil
        guard on else { return }
        let s = LanSpeedServer()
        do { try s.start() } catch { receiveError = error.localizedDescription; return }
        server = s; receiving = true
        watch = Task {
            var own = "", n = 0
            while !Task.isCancelled {
                if n % 10 == 0 { own = await Task.detached { LanSpeed.ownAddresses().prefix(3).joined(separator: ", ") }.value }
                n += 1
                guard !Task.isCancelled else { return }
                let st = s.snapshot()
                if st.peer.isEmpty {
                    if Date().timeIntervalSince(st.lastUsed) > 1800 { receive(false); receiveText = "Приём выключен: полчаса не было замеров"; return }
                    receiveText = own.isEmpty ? "Жду. Адрес в локальной сети не найден" : "Жду. Адрес этого устройства: \(own)" + (st.tests > 0 ? " · замеров: \(st.tests)" : "")
                } else {
                    receiveText = "Идёт замер с «\(st.peer)» (\(st.ip))" + (st.rate.map { ": \(SpeedTestModel.fmtSpeed($0)) Мбит/с" } ?? "")
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    var report: Report {
        guard let x = result, x.down != nil else {
            var r = Report("Скорость до агентов")
            if !LanAgents.shared.agents.isEmpty { Self.agents(&r) }
            return r
        }
        var r = Report("Это устройство ↔ \(Self.title(x)), \(target)")
        r.metrics([
            RMetric("Приём", "\(SpeedTestModel.fmtSpeed(x.down)) Мбит/с", .accent, note: "оттуда сюда"),
            RMetric("Передача", "\(SpeedTestModel.fmtSpeed(x.up)) Мбит/с", .accent, note: "отсюда туда"),
            RMetric("Задержка", msText(x.ping), latencyTone(x.ping), note: "джиттер \(msText(x.jitter))"),
            RMetric("Под нагрузкой", msText(x.loaded), latencyTone(x.loaded)),
            RMetric("Передано", "\((Double(x.bytes) / 1e6).fmt(0)) МБ"),
        ])
        r.notes(LanSpeed.notes(x))
        let n = max(x.downSeries.count, x.upSeries.count)
        if n > 1 {
            r.chart(RChart(title: "Скорость во время замера", unit: "Мбит/с",
                           series: [RSeries(name: "Приём", values: x.downSeries.map { $0 } + Array(repeating: nil, count: n - x.downSeries.count), tone: .accent),
                                    RSeries(name: "Передача", values: x.upSeries.map { $0 } + Array(repeating: nil, count: n - x.upSeries.count), tone: .good)]))
        }
        if !LanAgents.shared.agents.isEmpty { r.heading("Агенты"); Self.agents(&r) }
        return r
    }

    private static func agents(_ r: inout Report) {
        let s = LanAgents.shared, f = SpeedTestModel.fmtSpeed
        r.table(["Компьютер", "Адрес", ">Приём, Мбит/с", ">Передача, Мбит/с", ">Обычно", "Последний замер"], s.agents.map { a in
            let p = s.last(a), b = LanAgents.usual(s.history[a.id] ?? [], from: a.baseFrom), tone: RTone = p?.low == true ? .warn : .plain
            return [RCell(a.title), RCell(a.host, mono: true), RCell(f(p?.down), tone), RCell(f(p?.up), tone), RCell(b.map { "\(f($0.down)) / \(f($0.up))" } ?? "—"),
                    p.map { x in x.error.map { RCell($0, .bad) } ?? RCell(x.date.formatted(date: .numeric, time: .shortened) + (x.low ? ", ниже обычной" : ""), tone) } ?? RCell("нет", .muted)]
        })
    }
}

struct LanSpeedView: View {
    @ObservedObject var model: LanSpeedModel

    var body: some View {
        ToolPage(tool: .lanspeed, subtitle: "Скорость между двумя устройствами в вашей сети, без интернета",
                 report: { model.report }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { content }
            }
        }
    }

    @ViewBuilder private var content: some View {
        let r = model.result, phase = model.running ? r?.phase : nil
        Card {
            Bar {
                Toggle("Принимать замеры на этом устройстве", isOn: Binding(get: { model.receiving }, set: { model.receive($0) })).toggleStyle(.switch)
                Spacer(minLength: 16)
                Text(model.receiveError ?? model.receiveText).foregroundStyle(model.receiveError == nil ? Color.secondary : .red).textSelection(.enabled)
            }
        }
        LanAgentsCard(model: model)
        Bar {
            TextField("Адрес второго устройства", text: $model.host)
                .textFieldStyle(.roundedBorder).font(.body.monospaced()).onSubmit(model.start)
            TextField("Код агента", text: $model.code)
                .textFieldStyle(.roundedBorder).font(.body.monospaced()).frame(width: 120).onSubmit(model.start).disabled(model.running)
                .help("Нужен, только если на втором устройстве стоит агент. Код показан при его установке")
            Button(action: model.search) { Label("Найти", systemImage: "magnifyingglass") }.disabled(model.searching || model.running)
            Picker("По", selection: $model.seconds) { ForEach([5, 10, 20], id: \.self) { Text("\($0) с").tag($0) } }.fixedSize().disabled(model.running)
            RunButton(isRunning: model.running, startTitle: "Начать замер", start: model.start, stop: model.stop)
        }
        if !model.status.isEmpty {
            HStack { if model.running || model.searching { ProgressView().controlSize(.small) }; Text(model.status).foregroundStyle(model.failed ? Color.red : .secondary).textSelection(.enabled) }
        }
        if !model.peers.isEmpty {
            Bar {
                ForEach(model.peers.prefix(5)) { p in
                    Button { model.choose(p) } label: { Text("\(p.name) · \(p.ip)" + (p.system.hasSuffix("агент") ? " · агент" : "")).lineLimit(1) }.disabled(model.running)
                }
            }
        }
        HStack(spacing: 12) {
            big("Приём", "оттуда сюда", "arrow.down.circle.fill", .blue, phase == .down ? r?.live : r?.down, phase == .down)
            big("Передача", "отсюда туда", "arrow.up.circle.fill", .purple, phase == .up ? r?.live : r?.up, phase == .up)
        }
        Bar(spacing: 10) {
            StatCard(title: "Задержка", value: msText(r?.ping), icon: "timer")
            StatCard(title: "Джиттер", value: msText(r?.jitter), icon: "waveform")
            StatCard(title: "Под нагрузкой", value: msText(r?.loaded), icon: "gauge.with.dots.needle.67percent")
            StatCard(title: "Передано", value: r.map { "\((Double($0.bytes) / 1e6).fmt(0)) МБ" } ?? "—", icon: "arrow.up.arrow.down")
        }
        if let r, r.phase == .done {
            ForEach(Array(LanSpeed.notes(r).enumerated()), id: \.offset) { _, n in
                Label(n.1, systemImage: n.0 == .good ? "checkmark.circle.fill" : n.0 == .plain ? "info.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(n.0 == .good ? Color.green : n.0 == .plain ? .secondary : n.0 == .bad ? .red : .orange)
            }
        }
        Card(title: "Скорость во время замера, Мбит/с") {
            SpeedChart(down: r?.downSeries ?? [], up: r?.upSeries ?? []).frame(height: 150)
            HStack(spacing: 16) {
                Label("приём", systemImage: "circle.fill").foregroundStyle(.blue)
                Label("передача", systemImage: "circle.fill").foregroundStyle(.purple)
            }.font(.caption)
        }
        if Platform.isPhone { Text("«Найти» на \(Platform.deviceWord) может никого не увидеть: Apple не даёт программам рассылать запросы всей сети. Тогда введите адрес второго устройства вручную.").font(.callout).foregroundStyle(.secondary) }
        Text("Откройте этот инструмент на обоих устройствах (macOS, Windows, Android, iPhone или iPad) и на одном включите приём, а на другом нажмите «Найти». На компьютер, где программа не нужна, можно поставить агента: он ждёт замеров всегда и пускает по коду. Приём доступен только из локальной сети, полученные данные сразу выбрасываются. Порт \(String(LanSpeed.port)), TCP и UDP: если спросит брандмауэр, разрешите.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func big(_ title: String, _ note: String, _ icon: String, _ color: Color, _ v: Double?, _ active: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Bar(spacing: 8) { Label(title, systemImage: icon).foregroundStyle(color).font(.headline); Text(note).font(.caption).foregroundStyle(.secondary) }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(SpeedTestModel.fmtSpeed(v)).font(.system(size: 40, weight: .semibold, design: .rounded)).monospacedDigit()
                Text("Мбит/с").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(active ? color : Color(nsColor: .separatorColor).opacity(0.6), lineWidth: active ? 2 : 1))
    }
}
