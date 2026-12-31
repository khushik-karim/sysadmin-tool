import SwiftUI

struct IPPlanView: View {
    @ObservedObject var plan = IPPlan.shared
    @ObservedObject var lan: LANModel
    @AppStorage("ipplan.list") private var asList = false
    @State private var editing: IPPlan.Row?
    @State private var from = ""
    @State private var to = ""
    @State private var poolError: String?

    private var net: IPv4Result? { IPPlan.parse(plan.subnet) }
    private var live: Set<String> { Set(lan.hosts.filter(\.alive).map(\.ip)) }
    private func rows(_ r: IPv4Result) -> [IPPlan.Row] { plan.rows(r, live: live, label: lan.label) }

    var body: some View {
        let r = net, all = r.map(rows) ?? []
        ToolPage(tool: .ipplan, subtitle: "Какие адреса подсети заняты, свободны и за кем закреплены", report: {
            guard let r = net, !plan.entries.isEmpty else { return Report() }
            return plan.report(r, rows(r))
        }) {
            Bar(spacing: 10) {
                Text("Подсеть:")
                TextField("192.168.1.0/24", text: $plan.subnet)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 170)
                RunButton(isRunning: lan.sweeping, startTitle: "Сканировать", start: scan, stop: lan.stop)
                Text("DHCP:").help("Адреса, которые роутер раздаёт сам. Закреплять их вручную не стоит: роутер может выдать их кому-то ещё.")
                poolField("первый", $from)
                poolField("последний", $to)
                Spacer(minLength: 0)
            }
            if r == nil, !plan.subnet.isEmpty { Text("Подсеть от /22 до /30, например 192.168.1.0/24").foregroundStyle(.red) }
            if let poolError { Text(poolError).foregroundStyle(.red) }
            if lan.sweeping { ProgressView(value: Double(lan.progress), total: Double(max(lan.total, 1))) }
            if lan.needsPermission {
                HStack {
                    Label("\(Platform.system) скрывает устройства локальной сети: разрешите программе доступ к ней.", systemImage: "lock.shield").foregroundStyle(.orange)
                    Button("Настройки…") { LANModel.openLocalNetworkSettings() }
                }
            }
            if r != nil {
                Bar(spacing: 10) {
                    StatCard(title: "Заняты", value: "\(all.filter(\.state.busy).count)")
                    StatCard(title: "Свободны", value: "\(all.filter { $0.state == .free }.count)", color: .green)
                    StatCard(title: "В резерве", value: "\(all.filter(\.reserved).count)", color: .purple)
                    StatCard(title: "Давно молчат", value: "\(all.filter { $0.state == .stale }.count)", color: all.contains { $0.state == .stale } ? .orange : .primary)
                }
                Bar(spacing: 12) {
                    Picker("Показать", selection: $plan.filter) { ForEach(IPPlan.Filter.allCases) { Text($0.rawValue).tag($0) } }.fixedSize()
                    Picker("Вид", selection: $asList) { Text("Сетка").tag(false); Text("Список").tag(true) }.fixedSize()
                    if !plan.entries.isEmpty, let f = IPPlan.firstFree(all) {
                        Button { editing = f } label: { Label("Первый свободный: \(f.ip)", systemImage: "plus.circle") }
                            .help("Закрепить этот адрес. Диапазон DHCP пропущен.")
                    }
                    Spacer(minLength: 0)
                }
                let shown = all.filter { IPPlan.passes(plan.filter, $0.state, $0.entry) }
                if shown.isEmpty { Text("Таких адресов нет").foregroundStyle(.secondary) }
                else if asList { list(shown.filter { $0.state != .service }) } else { grid(shown) }
                Text("Программа запоминает, кто отвечал, при каждом сканировании здесь и в сканере LAN. «Давно молчит» — не отвечал больше \(Int(IPPlan.staleDays)) дней. «Свободен» — ещё ни разу не отвечал: выключенное устройство, которое программа не видела, сюда тоже попадёт. Некоторые устройства не отвечают на проверку, их адреса лучше закрепить.")
                    .font(.caption).foregroundStyle(.secondary).layoutPriority(1)
            }
        }
        .task {
            if plan.subnet.isEmpty { await lan.detectSubnet(); plan.subnet = lan.subnet }
            loadPool()
        }
        .onChange(of: plan.subnet) { loadPool() }
        .sheet(item: $editing) { IPPlanSheet(plan: plan, row: $0) }
    }

    private func scan() {
        guard let r = net else { return }
        lan.subnet = IPPlan.key(r)
        lan.sweep()
    }

    private func loadPool() {
        poolError = nil
        let p = net.flatMap { plan.pool($0) }
        from = p.map { IPv4Calc.str($0.lowerBound) } ?? ""
        to = p.map { IPv4Calc.str($0.upperBound) } ?? ""
    }

    private func poolField(_ prompt: String, _ text: Binding<String>) -> some View {
        TextField(prompt, text: text)
            .textFieldStyle(.roundedBorder)
            .font(.system(.body, design: .monospaced))
            .frame(width: Platform.system == "macOS" ? 130 : 172)
            .onChange(of: text.wrappedValue) { savePool() }
    }

    /// Пока адреса дописывают, об ошибке молчим.
    private func savePool() {
        poolError = nil
        guard let r = net else { return }
        let done = [from, to].allSatisfy { IPv4Calc.parse($0.trimmingCharacters(in: .whitespaces)) != nil }
        if done || (from.isEmpty && to.isEmpty) { poolError = plan.setPool(r, from, to) }
    }

    // MARK: Сетка

    static func color(_ s: IPPlan.State) -> Color {
        switch s {
        case .online: .green
        case .offline: .blue
        case .stale: .orange
        case .reserved: .purple
        case .free, .service: .gray
        }
    }

    @ViewBuilder private func grid(_ shown: [IPPlan.Row]) -> some View {
        let blocks = Dictionary(grouping: shown) { $0.address >> 8 }.sorted { $0.key < $1.key }
        let content = VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks, id: \.key) { b in
                if blocks.count > 1 { Text("\(IPv4Calc.str(b.key << 8))/24").font(.callout.monospaced()).foregroundStyle(.secondary) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 44, maximum: 64), spacing: 5)], spacing: 5) { ForEach(b.value) { cell($0) } }
            }
        }
        legend
        #if os(macOS)
        ScrollView { content.padding(2) }
        #else
        content
        #endif
    }

    private var legend: some View {
        Bar(spacing: 14) {
            ForEach(IPPlan.State.allCases.filter { $0 != .service }, id: \.self) { s in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 3).fill(Self.color(s).opacity(s == .free ? 0.12 : 0.35)).frame(width: 14, height: 14)
                    Text(s.rawValue)
                }
            }
            HStack(spacing: 5) { Image(systemName: "lock.fill").font(.system(size: 9)); Text("закреплён") }
            HStack(spacing: 5) { RoundedRectangle(cornerRadius: 3).stroke(style: .init(lineWidth: 1, dash: [3])).frame(width: 14, height: 14); Text("DHCP") }
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private func cell(_ x: IPPlan.Row) -> some View {
        Button { editing = x } label: {
            Text("\(x.address & 255)")
                .font(.system(size: 13, weight: x.state.busy ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(x.state == .free || x.state == .service ? .secondary : .primary)
                .frame(maxWidth: .infinity).frame(height: Platform.isPhone ? 38 : 30)
                .background(RoundedRectangle(cornerRadius: 6).fill(Self.color(x.state).opacity(x.state == .service ? 0.03 : x.state == .free ? 0.12 : 0.35)))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(x.conflict ? Color.red : x.dhcp ? Color.secondary : .clear, style: .init(lineWidth: x.conflict ? 2 : 1, dash: x.conflict ? [] : [3])) }
                .overlay(alignment: .topTrailing) { if x.reserved { Image(systemName: "lock.fill").font(.system(size: 8)).padding(3) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(x.state == .service)
        .help(Self.hint(x))
        .accessibilityLabel(Self.hint(x))
        .contextMenu { if x.state != .service { menu(x) } }
    }

    static func hint(_ x: IPPlan.Row) -> String {
        [x.ip + ": " + x.state.rawValue, x.name, x.reserved && x.state != .reserved ? "адрес закреплён" : "", x.conflict ? "отвечает другое устройство" : "",
         x.dhcp ? "из диапазона DHCP" : "", x.entry?.last.map { "последний ответ \($0.formatted(MonitorOutage.dateStyle))" } ?? "", x.entry?.note ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    @ViewBuilder private func menu(_ x: IPPlan.Row) -> some View {
        Button(x.reserved ? "Изменить…" : "Закрепить или подписать…") { editing = x }
        if x.state.busy {
            Divider()
            DeviceMenu(ip: x.ip, mac: x.entry?.mac ?? "", name: x.name)
        } else { Button("Скопировать IP") { Clipboard.copy(x.ip) } }
    }

    // MARK: Список

    private func list(_ shown: [IPPlan.Row]) -> some View {
        Table(shown) {
            TableColumn("IP адрес") { x in
                HStack(spacing: 6) {
                    Circle().fill(Self.color(x.state).opacity(x.state == .free ? 0.4 : 1)).frame(width: 8, height: 8)
                    Text(x.ip).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    if x.reserved { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary) }
                }
            }
            .width(min: 140, ideal: 155)
            TableColumn("Состояние") { x in
                Text(x.conflict ? "чужое устройство" : x.state.rawValue).foregroundStyle(x.conflict ? .red : x.state == .free ? .secondary : .primary).lineLimit(1)
            }
            .width(min: 120, ideal: 130)
            TableColumn("Имя") { x in Text(x.name).lineLimit(1).help(x.name) }
            TableColumn("MAC адрес") { x in Text(x.entry?.mac ?? x.entry?.owner ?? "").font(.system(.body, design: .monospaced)) }
                .width(min: 140, ideal: 150)
            TableColumn("Последний ответ") { x in Text(x.entry?.last.map { $0.formatted(MonitorOutage.dateStyle) } ?? "").monospacedDigit() }
                .width(min: 110, ideal: 120)
            TableColumn("Заметка") { x in Text(x.entry?.note ?? "").lineLimit(1).help(x.entry?.note ?? "") }
        }
        .contextMenu(forSelectionType: IPPlan.Row.ID.self) { ids in
            if let x = shown.first(where: { ids.contains($0.id) }) { menu(x) }
        } primaryAction: { ids in editing = shown.first { ids.contains($0.id) } }
    }
}

/// Один адрес: закрепить, подписать, забыть.
struct IPPlanSheet: View {
    @ObservedObject var plan: IPPlan
    let row: IPPlan.Row
    @Environment(\.dismiss) private var dismiss
    @State private var reserved = false
    @State private var name = ""
    @State private var note = ""
    @State private var owner = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(row.ip).font(.title2.bold().monospaced()).textSelection(.enabled)
                Text(row.state.rawValue).foregroundStyle(row.state == .free ? .secondary : IPPlanView.color(row.state))
                Spacer()
                CopyButton(text: row.ip)
            }
            if let e = row.entry, e.last != nil {
                KVRow(key: "Последний ответ", value: e.last!.formatted(MonitorOutage.dateStyle), mono: false)
                if let h = e.host { KVRow(key: "Имя в сети", value: h, mono: false) }
                if let m = e.mac { KVRow(key: "MAC", value: m + (OUI.vendor(m).map { " · \($0)" } ?? "")) }
            }
            if row.conflict { Label("Адрес закреплён за \(row.entry?.owner ?? ""), а отвечает другое устройство.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            Toggle("Закрепить адрес", isOn: $reserved).toggleStyle(.checkbox)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow { Text("Имя").foregroundStyle(.secondary); TextField("например, Принтер бухгалтерии", text: $name).textFieldStyle(.roundedBorder) }
                if reserved {
                    GridRow { Text("За MAC").foregroundStyle(.secondary); TextField("необязательно: aa:bb:cc:dd:ee:ff", text: $owner).textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced)) }
                }
                GridRow(alignment: .top) { Text("Заметка").foregroundStyle(.secondary); TextField("где стоит, кто отвечает…", text: $note, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(2...5) }
            }
            if reserved, row.dhcp { Text("Адрес внутри диапазона DHCP: роутер может выдать его другому устройству. Закрепите его и в настройках роутера.").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            Text("Это пометка в плане, настройки роутера она не меняет.\(Platform.isPhone ? "" : " Если указать MAC, программа покажет, когда адрес занял кто-то другой.")").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                if row.entry != nil { Button("Забыть адрес", role: .destructive) { plan.forget(row.ip); dismiss() } }
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Сохранить") {
                    error = plan.save(row.ip, reserved: reserved, name: name, note: note, owner: owner)
                    if error == nil { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .sheetSize(width: 480)
        .onAppear {
            let e = row.entry
            // Свободный адрес открывают, чтобы закрепить.
            reserved = e?.reserved ?? true
            name = e?.name ?? ""; note = e?.note ?? ""
            owner = e?.owner ?? (e?.reserved == true ? "" : e?.mac ?? "")
        }
    }
}
