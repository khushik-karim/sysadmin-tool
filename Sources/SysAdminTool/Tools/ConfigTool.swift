import SwiftUI
import UniformTypeIdentifiers

struct ConfigView: View {
    @ObservedObject private var w = ConfigWatch.shared
    @State private var selection: UUID?
    @State private var version: ConfigWatch.Version?
    /// 0 — изменения, 1 — целиком, 2 — сравнение с другим устройством.
    @State private var mode = 0
    @State private var other: UUID?
    @State private var note = ""
    @State private var query = ""
    @AppStorage("configs.word") private var word = false
    @State private var hits: [Hit] = []
    /// Открыта найденная строка: результаты ждут под кнопкой «К результатам».
    @State private var opened = false
    @State private var target: Int?
    @State private var editing: ConfigWatch.Device?
    @State private var removing: ConfigWatch.Device?
    @State private var lines: [ConfigText.Line] = []

    struct Hit: Identifiable { var device: ConfigWatch.Device, entry: ConfigSearch.Entry; let id = UUID() }
    private struct Search: Equatable { var q: String, word: Bool, versions: [UUID: [ConfigWatch.Version]] }
    static let maxHits = 500
    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    private var current: ConfigWatch.Device? { w.devices.first { $0.id == selection } }

    var body: some View {
        ToolPage(tool: .configs, subtitle: "Настройки роутеров и коммутаторов по SSH: хранит версии и показывает, что изменилось", report: { report }) {
            HStack {
                Button { editing = .init() } label: { Label("Добавить", systemImage: "plus") }
                Button { Task { await w.checkAll() } } label: { Label("Снять все сейчас", systemImage: "arrow.down.doc") }
                    .buttonStyle(.borderedProminent).disabled(w.devices.isEmpty || !w.busy.isEmpty)
                Picker("Снимать", selection: Binding(get: { w.every }, set: { v in w.change(v); if v > 0 { Task { _ = await Notifier.requestPermission() } } })) {
                    ForEach(ConfigWatch.schedules, id: \.self) { Text(ConfigWatch.title($0)).tag($0) }
                }
                .fixedSize()
                Spacer(minLength: 0)
                if !w.devices.isEmpty {
                    TextField("Найти во всех настройках", text: $query).textFieldStyle(.roundedBorder).frame(minWidth: 130, maxWidth: 230)
                    Toggle("Слово целиком", isOn: $word).help("Только целые слова и адреса: 192.168.1.1 не найдёт 192.168.1.10")
                }
            }
            if w.devices.isEmpty {
                ContentUnavailableView("Устройств пока нет", systemImage: "doc.on.doc", description: Text("Добавьте роутер или коммутатор с включённым SSH. Лучше завести на нём отдельного пользователя только с правом чтения."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                table.frame(minHeight: 120, idealHeight: 170, maxHeight: 230)
                Group { if searching, !opened { results } else { history } }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text("Копии и пароли хранятся только на этом Mac, в файлах вашей учётной записи, и в «Резервную копию» не входят. В настройках бывают пароли: не пересылайте их без проверки.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .sheet(item: $editing) { ConfigEditSheet(device: $0) { id in selection = id } }
        .confirmationDialog("Удалить «\(removing?.title ?? "")» и все копии его настроек?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Удалить", role: .destructive) { if let d = removing { w.remove(d) }; removing = nil }
        } message: { Text("Сохранённых версий: \(removing.map { w.versions[$0.id]?.count ?? 0 } ?? 0). Вернуть их будет нельзя.") }
        .onAppear { if current == nil { selection = w.devices.first?.id }; pick() }
        .onChange(of: selection) { version = nil; if !partners.contains(where: { $0.id == other }) { other = nil }; pick() }
        .onChange(of: other) { show() }
        .onChange(of: query) { opened = false; target = nil }
        .task(id: Search(q: query, word: word, versions: w.versions)) { await search() }
        .onChange(of: w.versions) { old, new in
            // Смотрели последнюю версию — показываем и новую; выбранную старую не сбиваем.
            if let id = selection, version == old[id]?.first { version = new[id]?.first }
            pick()
        }
        .onChange(of: version) { show() }
        .onChange(of: mode) { target = nil; show() }
    }

    private func pick() {
        let l = selection.flatMap { w.versions[$0] } ?? []
        if version.map({ !l.contains($0) }) ?? true { version = l.first }
        show()
    }

    /// С кем можно сравнить: тот же тип и есть копия.
    private var partners: [ConfigWatch.Device] {
        guard let c = current else { return [] }
        return w.devices.filter { $0.id != c.id && $0.kind == c.kind && !(w.versions[$0.id] ?? []).isEmpty }
    }

    private func search() async {
        guard searching else { hits = []; return }
        try? await Task.sleep(for: .milliseconds(250))
        if Task.isCancelled { return }
        let q = query, word = word, list = w.devices.compactMap { d in w.versions[d.id]?.first.map { (d, w.text($0)) } }
        let r = await Task.detached { list.map { d, t in (d, ConfigSearch.find(q, word: word, in: ConfigSearch.entries(ConfigSearch.kind(d.kind.rawValue, t), t))) } }.value
        if !Task.isCancelled { hits = r.flatMap { d, l in l.map { Hit(device: d, entry: $0) } } }
    }

    private func open(_ h: Hit) {
        opened = true; selection = h.device.id; version = w.versions[h.device.id]?.first; mode = 1
        // Режим мог смениться и сбросить отметку: ставим её после.
        Task { target = h.entry.n }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(hits.isEmpty ? "Ничего не найдено" : "Найдено строк: \(hits.count), устройств: \(Set(hits.map(\.device.id)).count)" + (hits.count > Self.maxHits ? ", показаны первые \(Self.maxHits)" : "")).foregroundStyle(.secondary)
            List(hits.prefix(Self.maxHits)) { h in
                Button { open(h) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(h.device.title).fontWeight(.medium).lineLimit(1).frame(width: 150, alignment: .leading)
                        Text("\(h.entry.n)").font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 1) {
                            if !h.entry.section.isEmpty { Text(h.entry.section).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            Text(h.entry.text).font(.system(.callout, design: .monospaced)).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help("Открыть настройки на этой строке")
            }.clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private func show() {
        note = ""
        guard let v = version, let id = selection else { lines = []; return }
        if mode == 2 {
            guard let c = current, let o = partners.first(where: { $0.id == other }), let ov = w.versions[o.id]?.first else { lines = []; return }
            let a = w.text(v), b = w.text(ov), k = ConfigSearch.kind(c.kind.rawValue, a)
            let r = ConfigSearch.compare(ConfigSearch.entries(k, a), ConfigSearch.entries(k, b))
            lines = r.lines
            note = lines.isEmpty ? "Настройки одинаковые" : "Одинаково: \(r.same) · − только здесь: \(r.onlyA) · + только у «\(o.title)»: \(r.onlyB)"
            return
        }
        let new = w.text(v)
        if mode == 1 { lines = new.split(separator: "\n", omittingEmptySubsequences: false).map { .init(kind: .same, text: String($0)) } }
        else if let p = w.previous(v, of: id) { lines = ConfigText.hunks(ConfigText.diff(ConfigText.lines(w.text(p)), ConfigText.lines(new))) }
        else { lines = [] }
    }

    private var table: some View {
        Table(w.devices, selection: $selection) {
            TableColumn("Устройство") { d in
                VStack(alignment: .leading, spacing: 0) {
                    Text(d.title).lineLimit(1)
                    if !d.name.isEmpty { Text(d.host).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
            }
            .width(min: 110, ideal: 140)
            TableColumn("Тип") { Text($0.kind.title).lineLimit(1) }.width(min: 70, ideal: 80)
            TableColumn("Изменено") { d in Text(w.versions[d.id]?.first.map { Self.time($0.date) } ?? "—").monospacedDigit() }.width(min: 105, ideal: 115)
            TableColumn("Версий") { d in Text("\(w.versions[d.id]?.count ?? 0)").monospacedDigit() }.width(50)
            TableColumn("Состояние") { d in state(d) }.width(min: 130, ideal: 175)
            TableColumn("") { d in
                HStack(spacing: 8) {
                    Button { Task { await w.check(d) } } label: { Image(systemName: "arrow.down.doc") }.help("Снять настройки сейчас").disabled(w.busy.contains(d.id))
                    Button { editing = d } label: { Image(systemName: "pencil") }.help("Изменить")
                    Button { removing = d } label: { Image(systemName: "trash") }.help("Удалить")
                }
                .buttonStyle(.borderless)
            }
            .width(76)
        }
    }

    @ViewBuilder private func state(_ d: ConfigWatch.Device) -> some View {
        if w.busy.contains(d.id) { Text("снимаю…").foregroundStyle(.secondary) }
        else if let e = d.error {
            HStack {
                Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).lineLimit(1).help(e)
                if e == ConfigWatch.changedKey {
                    Button("Доверять новому") { w.forgetHost(d.id); Task { await w.check(d) } }.controlSize(.small)
                        .help("Нажимайте, только если устройство заменили или сбросили. Иначе за его адресом может быть чужое.")
                }
            }
        }
        else if let c = d.checked { Label("проверено " + Self.time(c), systemImage: "checkmark.circle.fill").foregroundStyle(.green).lineLimit(1) }
        else { Text("ещё не снималось").foregroundStyle(.secondary) }
    }

    private var history: some View {
        HStack(alignment: .top, spacing: 12) {
            List(selection.flatMap { w.versions[$0] } ?? [], selection: Binding(get: { version }, set: { if let v = $0 { version = v } })) { v in
                Text(Self.time(v.date)).monospacedDigit().tag(v)
            }
            .frame(width: 160).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if searching { Button { opened = false } label: { Label("К результатам", systemImage: "chevron.left") } }
                    Picker("", selection: $mode) { Text("Изменения").tag(0); Text("Целиком").tag(1); Text("С другим").tag(2) }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    if mode == 2, !partners.isEmpty {
                        Picker("", selection: $other) { Text("Выберите устройство").tag(UUID?.none); ForEach(partners) { Text($0.title).tag(UUID?.some($0.id)) } }.labelsHidden().frame(maxWidth: 190)
                    }
                    if mode != 2 { Text(summary).foregroundStyle(.secondary).lineLimit(1).help(summary) }
                    Spacer()
                    Button("Скопировать") { if let v = version { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(w.text(v), forType: .string) } }.disabled(version == nil)
                    Button("Сохранить…") { export() }.disabled(version == nil)
                }
                if mode == 2 { Text(summary).foregroundStyle(.secondary) }
                ScrollViewReader { proxy in ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                            Text((l.kind == .add ? "+ " : l.kind == .del ? "− " : l.kind == .gap ? "" : "  ") + l.text)
                                .font(.system(.callout, design: .monospaced)).foregroundStyle(l.kind == .add ? .green : l.kind == .del ? .red : l.kind == .gap ? .secondary : .primary)
                                .fixedSize().textSelection(.enabled)
                                .background(target == i + 1 ? Color.accentColor.opacity(0.35) : .clear)
                        }
                    }
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(.topLeading)
                .onChange(of: target, initial: true) { if let t = target { Task { try? await Task.sleep(for: .milliseconds(80)); proxy.scrollTo(t - 1, anchor: UnitPoint(x: 0, y: 0.4)) } } }
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.4)))
            }
        }
    }

    private var summary: String {
        guard let v = version, let id = selection else { return "Копий пока нет" }
        if mode == 2 { return partners.isEmpty ? "Нужно второе устройство того же типа со снятой копией" : other == nil ? "" : note }
        if mode == 1 { return "Строк: \(lines.count)" }
        guard w.previous(v, of: id) != nil else { return "Первая копия, сравнивать не с чем" }
        let c = ConfigText.counts(lines)
        return "Добавлено: \(c.add), убрано: \(c.del)"
    }

    static func time(_ d: Date) -> String { let f = DateFormatter(); f.dateFormat = "dd.MM.yyyy HH:mm"; return f.string(from: d) }

    private func export() {
        guard let v = version, let d = current else { return }
        let p = NSSavePanel(); p.allowedContentTypes = [.plainText]
        p.nameFieldStringValue = "\(d.title.replacingOccurrences(of: "/", with: "-")) \(v.file.lastPathComponent)"
        if p.runModal() == .OK, let u = p.url { try? Data(w.text(v).utf8).write(to: u) }
    }

    private var report: Report {
        guard !w.devices.isEmpty else { return Report() }
        var r = Report("Устройств: \(w.devices.count)")
        r.table(["Устройство", "Адрес", "Тип", "Последнее изменение", ">Версий", "Состояние"], w.devices.map { d in
            [RCell(d.title), RCell(d.host, mono: true), RCell(d.kind.title), RCell(w.versions[d.id]?.first.map { Self.time($0.date) } ?? "—"), RCell("\(w.versions[d.id]?.count ?? 0)"),
             d.error.map { RCell($0, .warn) } ?? RCell(d.checked.map { "проверено " + Self.time($0) } ?? "не снималось", d.checked == nil ? .muted : .good)]
        })
        return r
    }
}

struct ConfigEditSheet: View {
    @State var device: ConfigWatch.Device
    var done: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var byKey = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(device.host.isEmpty ? "Новое устройство" : device.title).font(.title2.bold())
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 9) {
                GridRow { Text("Название"); TextField("необязательно", text: $device.name) }
                GridRow { Text("Адрес"); HStack { TextField("192.168.1.1", text: $device.host); Text("порт"); TextField("", value: $device.port, format: .number.grouping(.never)).frame(width: 64) } }
                GridRow { Text("Тип"); Picker("", selection: $device.kind) { ForEach(ConfigWatch.Kind.allCases) { Text($0.title).tag($0) } }.labelsHidden() }
                GridRow { Text("Команда"); if device.kind == .custom { TextField("cat /etc/config.conf", text: $device.command) } else { Text(device.kind.command).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary) } }
                GridRow { Text("Пользователь"); TextField("", text: $device.user) }
                GridRow { Text("Вход"); Picker("", selection: $byKey) { Text("по паролю").tag(false); Text("по ключу SSH").tag(true) }.labelsHidden().pickerStyle(.segmented) }
                if byKey {
                    GridRow { Text("Файл ключа"); HStack { TextField("~/.ssh/id_ed25519", text: $device.keyFile); Button("Выбрать…") { choose() } } }
                }
                GridRow { Text(byKey ? "Пароль ключа" : "Пароль"); SecureField(byKey ? "если есть" : "", text: $password) }
            }
            .textFieldStyle(.roundedBorder)
            Text("Программа только читает настройки. Заведите на устройстве отдельного пользователя с правом чтения: тогда сохранённый пароль не даст ничего изменить.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Сохранить и снять") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 500)
        .onAppear { password = ConfigWatch.shared.password(device.id); byKey = !device.keyFile.isEmpty }
    }

    private func save() {
        var d = device
        d.keyFile = byKey ? (d.keyFile as NSString).expandingTildeInPath : ""
        if byKey, d.keyFile.isEmpty { error = "Выберите файл ключа"; return }
        error = ConfigWatch.shared.save(d, password: password)
        guard error == nil else { return }
        done(d.id); dismiss()
        Task { if let x = ConfigWatch.shared.devices.first(where: { $0.id == d.id }) { await ConfigWatch.shared.check(x) } }
    }

    private func choose() {
        let p = NSOpenPanel(); p.showsHiddenFiles = true
        p.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        if p.runModal() == .OK, let u = p.url { device.keyFile = u.path }
    }
}
