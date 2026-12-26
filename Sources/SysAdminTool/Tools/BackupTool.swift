import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
final class BackupModel: ObservableObject {
    enum Section: String, CaseIterable, Identifiable {
        case nodes = "Узлы мониторинга", devices = "Устройства сети", certs = "Сроки сертификатов"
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

    // MARK: Сохранение

    func collect(lan: LANModel, wol: WOLModel) -> Backup {
        let m = MonitorModel.shared, d = UserDefaults.standard
        var b = Backup()
        b.nodes = m.sections.flatMap(\.items).map {
            .init(kind: $0.kind, address: $0.address, port: $0.port, comment: $0.comment, group: $0.group,
                  parent: m.parent(of: $0)?.label, paused: $0.pausedUntil == .distantFuture)
        }
        b.devices = lan.history.values.map {
            .init(mac: Backup.mac($0.mac) ?? $0.mac, ip: $0.ip, name: $0.name, label: $0.label, note: $0.note, kind: $0.kind, first: $0.firstSeen, last: $0.lastSeen)
        }
        b.certs = CertsModel.shared.targets
        b.wake = wol.devices.map { .init(name: $0.name, mac: $0.mac, target: $0.broadcast, port: Int($0.port)) }
        b.settings = .init(interval: Int(m.interval), notify: m.notify, quiet: d.bool(forKey: QuietHours.onKey),
                           quietFrom: d.object(forKey: QuietHours.fromKey) as? Int ?? QuietHours.defaultFrom,
                           quietTo: d.object(forKey: QuietHours.toKey) as? Int ?? QuietHours.defaultTo, certsNotify: CertsModel.shared.notify)
        return b
    }

    static func summary(_ b: Backup, _ s: Section) -> String {
        switch s {
        case .nodes: return "\(b.nodes.count)"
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
        case .nodes: !b.nodes.isEmpty || !b.nodeErrors.isEmpty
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
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "SysAdmin Tool \(f.string(from: Date())).json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try collect(lan: lan, wol: wol).write(source: "macOS \(ReportExporter.version)").write(to: url, options: .atomic)
            saved = .init(text: "Сохранено: \(url.lastPathComponent)", ok: true)
        } catch { saved = .init(text: "Не удалось сохранить файл: \(error.localizedDescription)", ok: false) }
    }

    // MARK: Восстановление

    func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsOtherFileTypes = true
        panel.message = "Файл резервной копии SysAdmin Tool"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        load(url)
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
            case .nodes: out.append((s, MonitorModel.shared.merge(.init(rows: b.nodes, errors: b.nodeErrors), restoring: true)))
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

    var body: some View {
        ToolPage(tool: .backup, subtitle: "Перенос узлов, имён и списков на другой компьютер или телефон одним файлом") {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    saveCard
                    restoreCard
                    Text("Файл подходит для macOS, Windows и Android. Токен Telegram в него не попадает: на новом устройстве введите его заново. Журнал падений и история проверок тоже остаются здесь. В файле есть адреса, имена и MAC-адреса вашей сети, храните его как рабочий документ.")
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
                        Text(r.section.rawValue).frame(width: 170, alignment: .leading)
                        Text(r.text).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).frame(width: 190, alignment: .leading)
            Text(value).foregroundStyle(.secondary)
        }
    }
}
