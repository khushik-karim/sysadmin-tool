import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class BackupModel: ObservableObject {
    enum Section: String, CaseIterable, Identifiable {
        case nodes = "Узлы мониторинга", devices = "Устройства сети", certs = "Сроки сертификатов"
        case plan = "План IP-адресов", agents = "Агенты «Скорости LAN»"
        case wake = "Wake-on-LAN", settings = "Настройки мониторинга"
        var id: String { rawValue }
    }

    struct Message { var text: String, ok: Bool }

    @Published var file: Backup?
    @Published var fileName = ""
    @Published var picked: Set<Section> = []
    @Published var results: [(section: Section, text: String)] = []
    @Published var saved: Message?
    @Published var loadError: String?
    /// Сохранять коды доступа агентов. Не запоминается: каждый раз это решают заново.
    @Published var withCodes = false

    // MARK: Сохранение

    func collect(lan: LANModel, wol: WOLModel) -> Backup {
        let m = MonitorModel.shared, d = UserDefaults.standard
        var b = Backup()
        b.nodes = m.sections.flatMap(\.items).map {
            .init(kind: $0.kind, address: $0.address, port: $0.port, comment: $0.comment, group: $0.group,
                  parent: m.parent(of: $0)?.label, paused: $0.pausedUntil == .distantFuture, rule: $0.rule)
        }
        b.devices = lan.history.values.map {
            .init(mac: Backup.mac($0.mac) ?? $0.mac, ip: $0.ip, name: $0.name, label: $0.label, note: $0.note, kind: $0.kind, first: $0.firstSeen, last: $0.lastSeen)
        }
        b.rules = m.rules
        b.plan = Array(IPPlan.shared.entries.values)
        b.pools = IPPlan.shared.pools
        b.agents = LanAgents.shared.agents.map { .init(host: $0.host, name: $0.name, auto: $0.auto, code: withCodes && !$0.code.isEmpty ? $0.code : nil) }
        b.certs = CertsModel.shared.targets
        b.wake = wol.devices.map { .init(name: $0.name, mac: $0.mac, target: $0.broadcast, port: Int($0.port)) }
        b.settings = .init(interval: Int(m.interval), notify: m.notify, quiet: d.bool(forKey: QuietHours.onKey),
                           quietFrom: d.object(forKey: QuietHours.fromKey) as? Int ?? QuietHours.defaultFrom,
                           quietTo: d.object(forKey: QuietHours.toKey) as? Int ?? QuietHours.defaultTo, certsNotify: CertsModel.shared.notify)
        return b
    }

    static func summary(_ b: Backup, _ s: Section) -> String {
        switch s {
        case .nodes:
            let r = b.rules.count + b.nodes.filter { $0.rule != nil }.count
            return "\(b.nodes.count)" + (r > 0 ? ", правил уведомлений \(r)" : "")
        case .plan:
            let r = b.plan.filter(\.reserved).count
            return "\(b.plan.count)" + (r > 0 ? ", закреплено \(r)" : "")
        case .agents: return b.agents.isEmpty ? "0" : "\(b.agents.count)" + (b.agents.contains { $0.code != nil } ? ", с кодами" : ", без кодов")
        case .devices:
            let named = b.devices.filter { $0.label != nil || $0.note != nil || $0.kind != nil }.count
            return "\(b.devices.count)" + (named > 0 ? ", подписано \(named)" : "")
        case .certs: return "\(b.certs.count)"
        case .wake: return "\(b.wake.count)"
        case .settings: return b.settings.isEmpty ? "нет" : "интервал, уведомления, тихие часы"
        }
    }

    static func has(_ b: Backup, _ s: Section) -> Bool {
        switch s {
        case .nodes: !b.nodes.isEmpty || !b.nodeErrors.isEmpty || !b.rules.isEmpty
        case .plan: !b.plan.isEmpty || !b.pools.isEmpty
        case .agents: !b.agents.isEmpty
        case .devices: !b.devices.isEmpty
        case .certs: !b.certs.isEmpty
        case .wake: !b.wake.isEmpty
        case .settings: !b.settings.isEmpty
        }
    }

    func save(lan: LANModel, wol: WOLModel) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        Platform.saveFile("SysAdmin Tool \(f.string(from: Date())).json", .json, write: {
            try collect(lan: lan, wol: wol).write(source: "\(Platform.system) \(ReportExporter.version)").write(to: $0, options: .atomic)
        }) {
            switch $0 {
            case .success(let name): self.saved = .init(text: "Сохранено: \(name)", ok: true)
            case .failure(let e): self.saved = .init(text: "Не удалось сохранить файл: \(e.localizedDescription)", ok: false)
            }
        }
    }

    // MARK: Восстановление

    func open() {
        Platform.openFile([.json], message: "Файл резервной копии SysAdmin Tool") { self.load($0) }
    }

    func load(_ url: URL) {
        cancel()
        results = []
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= Backup.maxBytes else { throw Backup.tooBig }
            let b = try Backup.read(try Data(contentsOf: url))
            fileName = url.lastPathComponent
            file = b
            picked = Set(Section.allCases.filter { Self.has(b, $0) })
        } catch { loadError = error.localizedDescription }
    }

    func cancel() {
        file = nil
        picked = []
        loadError = nil
    }

    func restore(lan: LANModel, wol: WOLModel) {
        guard let b = file else { return }
        var out: [(Section, String)] = []
        for s in Section.allCases where picked.contains(s) {
            switch s {
            case .nodes:
                out.append((s, b.nodes.isEmpty && b.nodeErrors.isEmpty ? "Правила применены" : MonitorModel.shared.merge(.init(rows: b.nodes, errors: b.nodeErrors), restoring: true)))
                MonitorModel.shared.mergeRules(b.rules)
            case .plan: out.append((s, IPPlan.shared.merge(b.plan, b.pools)))
            case .agents: out.append((s, LanAgents.shared.merge(b.agents)))
            case .devices: out.append((s, lan.merge(b.devices)))
            case .certs: out.append((s, CertsModel.shared.merge(b.certs)))
            case .wake: out.append((s, wol.merge(b.wake)))
            case .settings:
                apply(b.settings)
                out.append((s, "Применены"))
            }
        }
        cancel()
        results = out.map { (section: $0.0, text: $0.1) }
    }

    private func apply(_ s: Backup.Settings) {
        let m = MonitorModel.shared, d = UserDefaults.standard
        if let v = s.interval { m.interval = Double(v) }
        if let v = s.notify, v != m.notify { m.notify = v }
        if let v = s.quiet { d.set(v, forKey: QuietHours.onKey) }
        if let v = s.quietFrom { d.set(v, forKey: QuietHours.fromKey) }
        if let v = s.quietTo { d.set(v, forKey: QuietHours.toKey) }
        if let v = s.certsNotify, v != CertsModel.shared.notify { CertsModel.shared.notify = v }
    }
}

struct BackupView: View {
    @ObservedObject var model: BackupModel
    @ObservedObject var lan: LANModel
    @ObservedObject var wol: WOLModel
    @ObservedObject private var monitor = MonitorModel.shared
    @ObservedObject private var certs = CertsModel.shared
    @ObservedObject private var agents = LanAgents.shared
    @ObservedObject private var plan = IPPlan.shared

    var body: some View {
        ToolPage(tool: .backup, subtitle: "Перенос узлов, имён и списков на другой компьютер или телефон одним файлом") {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    saveCard
                    restoreCard
                    Text("Файл подходит для macOS, Windows, Android, iPhone и iPad. Токен Telegram в него не попадает: на новом устройстве введите его заново. Коды агентов попадают, только если отметить это при сохранении. Журнал падений и история проверок тоже остаются здесь. В файле есть адреса, имена и MAC-адреса вашей сети, храните его как рабочий документ.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 640, alignment: .leading)
            }
        }
    }

    private var saveCard: some View {
        let now = model.collect(lan: lan, wol: wol)
        return Card(title: "Сохранить") {
            ForEach(BackupModel.Section.allCases) { row($0.rawValue, BackupModel.summary(now, $0)) }
            if !agents.agents.isEmpty {
                Toggle("Сохранить и коды доступа агентов", isOn: $model.withCodes).toggleStyle(.checkbox)
                if model.withCodes { Text("Коды лягут в файл открытым текстом: кто его прочитает, сможет запускать замеры на ваших компьютерах.").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            }
            Button { model.save(lan: lan, wol: wol) } label: { Label("Сохранить в файл…", systemImage: "square.and.arrow.down") }
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
            if let s = model.saved {
                Label(s.text, systemImage: s.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(s.ok ? .green : .red)
            }
        }
    }

    private var restoreCard: some View {
        Card(title: "Восстановить") {
            if let b = model.file {
                Text(model.fileName).fontWeight(.semibold)
                let info = [b.created.map { "Создан \($0.formatted(date: .long, time: .shortened))" }, b.source.isEmpty ? nil : b.source].compactMap { $0 }
                if !info.isEmpty { Text(info.joined(separator: ", ")).font(.callout).foregroundStyle(.secondary) }
                if b.isEmpty, b.nodeErrors.isEmpty { Text("В файле нет ни одной записи.") }
                ForEach(BackupModel.Section.allCases.filter { BackupModel.has(b, $0) }) { s in
                    Toggle(isOn: Binding { model.picked.contains(s) } set: { if $0 { model.picked.insert(s) } else { model.picked.remove(s) } }) {
                        row(s.rawValue, BackupModel.summary(b, s))
                    }
                }
                if b.skipped > 0 { Text("Записей с ошибками: \(b.skipped), они будут пропущены.").foregroundStyle(.orange) }
                Text("Ничего не удаляется: новое добавится, а у того, что уже есть, обновятся имена, комментарии и группы из файла.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Восстановить") { model.restore(lan: lan, wol: wol) }
                        .buttonStyle(.borderedProminent).disabled(model.picked.isEmpty)
                    Button("Отмена") { model.cancel() }
                }
                .padding(.top, 4)
            } else {
                Button { model.open() } label: { Label("Выбрать файл…", systemImage: "folder") }
                if let e = model.loadError { Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                ForEach(model.results, id: \.section) { r in
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(r.section.rawValue).frame(width: 190, alignment: .leading)
                        Text(r.text).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).frame(width: Platform.isPhone ? 160 : 210, alignment: .leading)
            Text(value).foregroundStyle(.secondary)
        }
    }
}
