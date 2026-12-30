import SwiftUI

/// Устройство на карте сети.
struct MapDevice: Identifiable {
    var id: String { mac.isEmpty || mac == "—" ? ip : mac }
    let ip: String
    let mac: String
    let name: String
    let vendor: String
    let kind: DeviceKind
    let reason: String
    let online: Bool
    let isNew: Bool
    let note: String?
}

@MainActor
final class NetMapModel: ObservableObject {
    @Published var ports: [String: Set<Int>] = [:]
    @Published var gateway: String?
    @Published var running = false
    @Published var status: String?
    @Published var showOffline = false
    private var task: Task<Void, Never>?

    func detectGateway() async {
        if gateway == nil { gateway = await NetInfo.defaultRoute().gateway }
    }

    /// Сканирование сети (через сканер LAN) и проверка портов, по которым уточняется тип.
    func start(lan: LANModel) {
        task?.cancel()
        running = true
        status = "Сканирую сеть…"
        task = Task {
            await detectGateway()
            await lan.detectSubnet()
            if !lan.sweeping { lan.sweep() }
            while lan.sweeping {
                if Task.isCancelled { break }
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard !Task.isCancelled else { return }
            await probe(lan.hosts.filter { $0.hostname != Platform.thisDevice }.map(\.ip))
            guard !Task.isCancelled else { return }
            status = "Устройств в сети: \(lan.hosts.count)"
            running = false
        }
    }

    func stop(lan: LANModel) {
        task?.cancel()
        lan.stop()
        running = false
        status = "Остановлено"
    }

    private func probe(_ ips: [String]) async {
        let jobs = ips.flatMap { ip in DeviceClassifier.probePorts.map { (ip, $0) } }
        status = "Проверяю порты у \(ips.count) устройств…"
        var found: [String: Set<Int>] = [:]
        await withTaskGroup(of: (String, UInt16, Bool).self) { group in
            var next = 0
            func add() {
                guard next < jobs.count else { return }
                let (ip, port) = jobs[next]
                next += 1
                group.addTask {
                    let (st, _) = await PortProbe.check(host: ip, port: port, timeout: 0.7)
                    return (ip, port, st == .open)
                }
            }
            for _ in 0..<min(48, jobs.count) { add() }
            for await (ip, port, open) in group {
                if Task.isCancelled { group.cancelAll(); break }
                if open { found[ip, default: []].insert(Int(port)) }
                add()
            }
        }
        for ip in ips { ports[ip] = found[ip] ?? [] }
    }

    func devices(lan: LANModel) -> [MapDevice] {
        var out: [MapDevice] = []
        var seen = Set<String>()
        for h in lan.hosts {
            seen.insert(h.mac)
            let known = lan.history[h.mac]
            let isSelf = h.hostname == Platform.thisDevice
            var (kind, reason) = DeviceClassifier.classify(.init(
                mac: h.mac, vendor: OUI.vendor(h.mac) ?? "", hostname: h.hostname,
                isGateway: h.ip == gateway, isSelf: isSelf, ports: ports[h.ip] ?? []))
            if let k = known?.kind, h.ip != gateway { kind = k; reason = "задан вручную" }
            let name = lan.label(h.mac) ?? (h.hostname == "шлюз" ? "" : h.hostname)
            out.append(MapDevice(ip: h.ip, mac: h.mac, name: name, vendor: h.vendor, kind: kind, reason: reason,
                                 online: true, isNew: h.isNew, note: lan.note(h.mac)))
        }
        if showOffline {
            for d in lan.history.values where !seen.contains(d.mac) {
                var (kind, reason) = DeviceClassifier.classify(.init(mac: d.mac, vendor: OUI.vendor(d.mac) ?? "", hostname: d.name))
                if let k = d.kind { kind = k; reason = "задан вручную" }
                if kind == .router { kind = .network }
                out.append(MapDevice(ip: d.ip, mac: d.mac, name: d.display, vendor: d.vendor, kind: kind, reason: reason,
                                     online: false, isNew: false, note: d.note))
            }
        }
        return out.sorted { (IPv4Calc.parse($0.ip) ?? 0) < (IPv4Calc.parse($1.ip) ?? 0) }
    }

    static let groupOrder: [DeviceKind] = [.network, .computer, .server, .phone, .printer, .camera, .media, .iot, .other]

    func report(lan: LANModel) -> Report {
        let all = devices(lan: lan)
        guard !all.isEmpty else { return Report() }
        var r = Report("Подсеть \(lan.subnet)")
        let online = all.filter(\.online)
        let known = online.filter { $0.kind != .other }.count
        r.metrics([
            RMetric("Устройств в сети", "\(online.count)"),
            RMetric("Тип определён", "\(known) из \(online.count)", known == online.count ? .good : .plain),
            RMetric("Новых", "\(online.filter(\.isNew).count)", online.contains(where: \.isNew) ? .warn : .muted),
            RMetric("Шлюз", gateway ?? "—"),
        ])
        let counts = ([DeviceKind.router] + Self.groupOrder).compactMap { k -> (DeviceKind, Int)? in
            let n = online.filter { $0.kind == k }.count
            return n > 0 ? (k, n) : nil
        }
        if counts.count > 1 {
            r.chart(RChart(title: "Устройства по типам", unit: "шт.", series: [RSeries(name: "", values: counts.map { Double($0.1) })],
                           xLabels: counts.map { String($0.0.title.prefix(14)) }, bars: true))
        }
        for k in [DeviceKind.router] + Self.groupOrder {
            let items = all.filter { $0.kind == k }
            guard !items.isEmpty else { continue }
            r.heading(k.title, "\(items.count) шт.")
            r.table(["Имя", "IP", "MAC", "Производитель", "Почему этот тип", "Состояние"], items.map { d in
                [RCell(d.name.isEmpty ? "—" : d.name), RCell(d.ip, mono: true), RCell(d.mac, mono: true), RCell(d.vendor),
                 RCell(d.reason, .muted), d.online ? RCell(d.isNew ? "в сети, новое" : "в сети", d.isNew ? .warn : .good) : RCell("не в сети", .muted)]
            })
        }
        return r
    }
}

// MARK: - Интерфейс

struct NetMapView: View {
    @ObservedObject var model: NetMapModel
    @ObservedObject var lan: LANModel
    @State private var width: CGFloat = Platform.isPhone ? 340 : 800

    private let gutter: CGFloat = 40
    private let spacing: CGFloat = 12

    var body: some View {
        let devices = model.devices(lan: lan)
        let router = devices.first { $0.kind == .router }
        let groups = NetMapModel.groupOrder.compactMap { k -> (DeviceKind, [MapDevice])? in
            let items = devices.filter { $0.kind == k }
            return items.isEmpty ? nil : (k, items)
        }
        ToolPage(tool: .netmap, subtitle: "Схема локальной сети: роутер и устройства по типам", report: { model.report(lan: lan) }) {
            Bar(spacing: 10) {
                RunButton(isRunning: model.running || lan.sweeping, startTitle: "Сканировать сеть",
                          start: { model.start(lan: lan) }, stop: { model.stop(lan: lan) })
                Toggle("Показывать не в сети", isOn: $model.showOffline)
                Spacer()
                Text(Platform.isPhone ? "Удерживайте устройство, чтобы открыть действия" : "Двойной щелчок — имя и тип, правый клик — действия").font(.caption).foregroundStyle(.secondary)
            }
            Bar(spacing: 6) {
                if model.running || lan.sweeping { ProgressView().controlSize(.small) }
                if let s = model.status ?? lan.status { Text(s).foregroundStyle(.secondary) }
            }
            StatGrid(4) {
                let online = devices.filter(\.online)
                StatCard(title: "В сети", value: "\(online.count)", icon: "dot.radiowaves.left.and.right")
                StatCard(title: "Тип определён", value: online.isEmpty ? "—" : "\(online.filter { $0.kind != .other }.count) из \(online.count)",
                         icon: "checkmark.seal")
                StatCard(title: "Новых", value: "\(online.filter(\.isNew).count)",
                         color: online.contains(where: \.isNew) ? .orange : .primary, icon: "sparkles")
                StatCard(title: "Не в сети (известные)", value: "\(max(0, lan.history.count - online.filter { lan.history[$0.mac] != nil }.count))",
                         color: .secondary, icon: "moon.zzz")
            }
            if devices.isEmpty {
                Card {
                    Text(lan.sweeping || model.running ? "Ищу устройства…" : "Нажмите «Сканировать сеть»: приложение найдёт устройства и разложит их по типам.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        // Меряем место, а не саму схему: иначе широкая схема не сузится.
                        Color.clear.frame(height: 0).background(GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { width = g.size.width } })
                        node(icon: "globe", title: "Интернет", subtitle: "внешняя сеть", tint: .blue)
                        connector(height: 18)
                        if let router {
                            deviceNode(router, tint: .accentColor)
                        } else {
                            node(icon: DeviceKind.router.icon, title: "Роутер", subtitle: model.gateway ?? "шлюз не найден", tint: .accentColor)
                        }
                        let cols = max(1, Int((width - gutter + spacing) / (230 + spacing)))
                        let rows = stride(from: 0, to: groups.count, by: cols).map { Array(groups[$0..<min($0 + cols, groups.count)]) }
                        ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                            groupRow(row, cols: cols, isLast: i == rows.count - 1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .task {
            await model.detectGateway()
            await lan.detectSubnet()
            if lan.hosts.isEmpty { await lan.readARP() }
        }
        .sheet(item: $lan.editing) { d in DeviceInfoSheet(model: lan, device: d) }
    }

    private func connector(height: CGFloat) -> some View {
        Canvas { ctx, size in
            var p = Path()
            p.move(to: CGPoint(x: gutter / 2, y: 0))
            p.addLine(to: CGPoint(x: gutter / 2, y: size.height))
            ctx.stroke(p, with: .color(.secondary.opacity(0.5)), lineWidth: 1.5)
        }
        .frame(height: height)
    }

    private func node(icon: String, title: String, subtitle: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.title3).foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 8).fill(tint.gradient))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(subtitle).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .padding(10)
        .frame(maxWidth: 340, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor).opacity(0.6)))
    }

    private func deviceNode(_ d: MapDevice, tint: Color) -> some View {
        let sub = [d.ip, d.vendor].filter { !$0.isEmpty }.joined(separator: " · ")
        return node(icon: d.kind.icon, title: d.name.isEmpty ? d.kind.single : d.name, subtitle: sub, tint: tint)
            .contextMenu { menu(d) }
            .onTapGesture(count: 2) { edit(d) }
            .help(d.note ?? "")
    }

    private func edit(_ d: MapDevice) {
        if LANModel.canEdit(d.mac) { lan.edit(mac: d.mac, ip: d.ip, hostname: d.name) }
    }

    @ViewBuilder
    private func menu(_ d: MapDevice) -> some View {
        if LANModel.canEdit(d.mac) {
            Button("Имя, заметка и тип…") { lan.edit(mac: d.mac, ip: d.ip, hostname: d.name) }
            Divider()
        }
        DeviceMenu(ip: d.ip, mac: d.mac, name: d.name)
    }

    private func groupRow(_ row: [(DeviceKind, [MapDevice])], cols: Int, isLast: Bool) -> some View {
        let busY: CGFloat = 8
        let contentW = max(200, width - gutter)
        let cellW = (contentW - spacing * CGFloat(cols - 1)) / CGFloat(cols)
        return HStack(alignment: .top, spacing: 0) {
            Color.clear.frame(width: gutter)
            VStack(alignment: .leading, spacing: 0) {
                Canvas { ctx, _ in
                    var p = Path()
                    let lastX = CGFloat(row.count - 1) * (cellW + spacing) + cellW / 2
                    p.move(to: CGPoint(x: 0, y: busY))
                    p.addLine(to: CGPoint(x: lastX, y: busY))
                    for i in row.indices {
                        let x = CGFloat(i) * (cellW + spacing) + cellW / 2
                        p.move(to: CGPoint(x: x, y: busY))
                        p.addLine(to: CGPoint(x: x, y: 22))
                    }
                    ctx.stroke(p, with: .color(.secondary.opacity(0.5)), lineWidth: 1.5)
                }
                .frame(height: 22)
                HStack(alignment: .top, spacing: spacing) {
                    ForEach(row, id: \.0) { kind, items in
                        groupCard(kind, items).frame(width: cellW)
                    }
                }
                if !isLast { Color.clear.frame(height: 10) }
            }
        }
        .background(alignment: .topLeading) {
            Canvas { ctx, size in
                var p = Path()
                p.move(to: CGPoint(x: gutter / 2, y: 0))
                p.addLine(to: CGPoint(x: gutter / 2, y: isLast ? busY : size.height))
                p.move(to: CGPoint(x: gutter / 2, y: busY))
                p.addLine(to: CGPoint(x: gutter, y: busY))
                ctx.stroke(p, with: .color(.secondary.opacity(0.5)), lineWidth: 1.5)
            }
        }
    }

    private func groupCard(_ kind: DeviceKind, _ items: [MapDevice]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: kind.icon).foregroundStyle(Color.accentColor)
                Text(kind.title).font(.headline).lineLimit(1)
                Spacer(minLength: 4)
                Text("\(items.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Divider()
            ForEach(items) { d in
                HStack(spacing: 6) {
                    Circle().fill(d.online ? Color.green : Color.gray.opacity(0.4)).frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 4) {
                            Text(d.name.isEmpty ? (OUI.vendor(d.mac) ?? "Без имени") : d.name)
                                .lineLimit(1)
                                .foregroundStyle(d.online ? .primary : .secondary)
                            if d.isNew {
                                Text("Новое").font(.caption2.bold())
                                    .padding(.horizontal, 4).padding(.vertical, 1)
                                    .background(Capsule().fill(Color.orange.opacity(0.2)))
                                    .foregroundStyle(.orange)
                            }
                            if d.note != nil { Image(systemName: "note.text").font(.caption).foregroundStyle(.secondary) }
                        }
                        Text(d.ip).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .help([d.vendor, "Тип: \(d.reason)", d.note ?? ""].filter { !$0.isEmpty }.joined(separator: "\n"))
                .contextMenu { menu(d) }
                .onTapGesture(count: 2) { edit(d) }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor).opacity(0.6)))
    }
}
