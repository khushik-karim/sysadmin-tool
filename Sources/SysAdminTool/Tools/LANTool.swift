import SwiftUI

struct LANHost: Identifiable, Hashable {
    var id: String { ip }
    let ip: String
    var mac: String
    var iface: String
    var hostname: String = ""
    var alive = false
    var isNew = false

    var sortKey: UInt32 { IPv4Calc.parse(ip) ?? 0 }
    var vendor: String { OUI.describe(mac) }
}

/// Устройство, которое уже встречалось в сети (история хранится по MAC-адресу).
struct KnownDevice: Codable, Identifiable, Hashable {
    var id: String { mac }
    let mac: String
    var ip: String
    var name: String
    let firstSeen: Date
    var lastSeen: Date
    /// Имя, заметка и тип, заданные пользователем.
    var label: String? = nil
    var note: String? = nil
    var kind: DeviceKind? = nil
    var vendor: String { OUI.describe(mac) }
    /// Имя для показа: своё, иначе из DNS.
    var display: String { label?.isEmpty == false ? label! : name }
}

@MainActor
final class LANModel: ObservableObject {
    /// Одна на программу: историю пополняет и поиск новых устройств в фоне.
    static let shared = LANModel()

    @Published var hosts: [LANHost] = []
    @Published var history: [String: KnownDevice] = Store.load("lan.history", as: [String: KnownDevice].self) ?? [:]
    @Published var showHistory = false
    /// Устройство, у которого сейчас редактируются имя и заметка.
    @Published var editing: KnownDevice?
    @Published var subnet = ""
    @Published var sweeping = false
    @Published var progress = 0
    @Published var total = 0
    @Published var status: String?
    @Published var needsPermission = false
    @Published var proxyHidden = 0

    var proxyNote: String {
        proxyHidden > 0 ? " · скрыто \(proxyHidden) записей proxy ARP роутера" : ""
    }
    @Published var sortOrder = [KeyPathComparator(\LANHost.sortKey)]

    private var task: Task<Void, Never>?

    func detectSubnet() async {
        guard subnet.isEmpty else { return }
        let route = await NetInfo.defaultRoute()
        let ifaces = NetInfo.interfaces()
        let iface = ifaces.first { $0.name == route.interface } ?? ifaces.first { !$0.isLoopback && !$0.ipv4.isEmpty }
        if let a = iface?.ipv4.first, let ip = IPv4Calc.parse(a.address), let p = IPv4Calc.prefix(fromMask: a.netmask) {
            let r = IPv4Result(address: ip, prefix: max(p, 22))
            subnet = "\(IPv4Calc.str(r.network))/\(r.prefix)"
        }
    }

    func readARP() async {
        await requestLocalNetworkAccess()
        var entries = await Task.detached { ARPTable.read() }.value
        if entries.isEmpty {
            // Запасной путь — системная утилита arp.
            let r = await Shell.run("/usr/sbin/arp", ["-an"])
            for line in r.output.split(separator: "\n") {
                guard let m = String(line).firstMatch(of: #/\(([\d.]+)\) at ([0-9a-fA-F:]+) on (\S+)/#) else { continue }
                let mac = Self.normalizeMAC(String(m.2))
                if mac == "ff:ff:ff:ff:ff:ff" || String(m.1).hasPrefix("224.") { continue }
                entries.append(ARPTable.Entry(ip: String(m.1), mac: mac, iface: String(m.3)))
            }
        }
        // Пустая таблица при наличии шлюза = macOS скрывает LAN (нет разрешения «Локальная сеть»).
        let gateway = await NetInfo.defaultRoute().gateway
        needsPermission = entries.isEmpty && gateway != nil && (!Platform.isPhone || sweeping)

        // Proxy ARP: некоторые роутеры отвечают своим MAC за любой адрес подсети.
        // Если один MAC отвечает за много адресов — это не устройства, скрываем их.
        let real = Self.withoutProxy(entries, gateway: gateway)
        entries = real.list
        proxyHidden = real.hidden

        await NetInfo.loadMacs()
        let ownIPs = Set(NetInfo.interfaces().flatMap { $0.ipv4.map(\.address) })
        let known = Dictionary(uniqueKeysWithValues: hosts.map { ($0.ip, $0) })
        var found: [String: LANHost] = [:]
        for e in entries {
            var h = LANHost(ip: e.ip, mac: e.mac, iface: e.iface)
            if let old = known[e.ip], old.mac == e.mac {
                h.hostname = old.hostname
                h.alive = old.alive
                h.isNew = old.isNew
            }
            if e.ip == gateway, h.hostname.isEmpty { h.hostname = "шлюз" }
            if ownIPs.contains(e.ip) { h.hostname = Platform.thisDevice; h.alive = true }
            found[e.ip] = h
        }
        // Сам Mac в ARP-таблице обычно не виден — добавляем отдельно.
        for iface in NetInfo.interfaces() where !iface.isLoopback {
            for a in iface.ipv4 where found[a.address] == nil && entries.contains(where: { $0.iface == iface.name }) {
                found[a.address] = LANHost(ip: a.address, mac: iface.mac ?? "—", iface: iface.name,
                                           hostname: Platform.thisDevice, alive: true)
            }
        }
        hosts = Array(found.values).sorted(using: sortOrder)
        status = (Platform.isPhone ? "Ответили: " : "Устройств в ARP-таблице: ") + "\(hosts.count)" + proxyNote
        await resolveNames()
        remember()
    }

    static func withoutProxy(_ entries: [ARPTable.Entry], gateway: String?) -> (list: [ARPTable.Entry], hidden: Int) {
        var perMAC: [String: Int] = [:]
        for e in entries { perMAC[e.mac, default: 0] += 1 }
        let list = entries.filter { $0.mac.isEmpty || (perMAC[$0.mac] ?? 0) <= 3 || $0.ip == gateway }
        return (list, entries.count - list.count)
    }

    /// Устройства, найденные в фоне: обновляет историю и возвращает незнакомые. mark — отметить их «Новое».
    func absorb(_ list: [ARPTable.Entry], mark: Bool) async -> [KnownDevice] {
        let unknown = list.filter { Self.validMAC($0.mac) && history[$0.mac] == nil }
        let names = await withTaskGroup(of: (String, String).self) { g in
            for e in unknown { g.addTask { (e.mac, await Self.name(e.ip)) } }
            var r: [String: String] = [:]
            for await (mac, name) in g { r[mac] = name }
            return r
        }
        IPPlan.shared.observe(list.map { .init(ip: $0.ip, mac: $0.mac, host: names[$0.mac] ?? "") })
        let now = Date()
        var fresh: [KnownDevice] = []
        for e in list where Self.validMAC(e.mac) {
            if var k = history[e.mac] { k.ip = e.ip; k.lastSeen = now; history[e.mac] = k; continue }
            let d = KnownDevice(mac: e.mac, ip: e.ip, name: names[e.mac] ?? "", firstSeen: now, lastSeen: now)
            history[e.mac] = d; fresh.append(d)
            if mark { seenThisSession.insert(e.mac) }
        }
        for i in hosts.indices { hosts[i].isNew = seenThisSession.contains(hosts[i].mac) }
        Store.save("lan.history", history)
        return fresh
    }

    var newCount: Int { hosts.filter(\.isNew).count }

    fileprivate static func validMAC(_ m: String) -> Bool {
        WakeOnLAN.macBytes(m) != nil && m != "00:00:00:00:00:00" && m != "ff:ff:ff:ff:ff:ff"
    }

    /// Новые устройства в этом запуске приложения (метка «Новое» держится до перезапуска).
    fileprivate(set) var seenThisSession: Set<String> = []

    /// Обновить историю: новые MAC помечаются «Новое». Первое сканирование только наполняет историю.
    private func remember() {
        let firstRun = history.isEmpty
        let now = Date()
        for i in hosts.indices {
            let h = hosts[i]
            guard Self.validMAC(h.mac) else { continue }
            if var k = history[h.mac] {
                k.ip = h.ip
                k.lastSeen = now
                if !h.hostname.isEmpty, h.hostname != "шлюз" { k.name = h.hostname }
                history[h.mac] = k
                hosts[i].isNew = seenThisSession.contains(h.mac)
            } else {
                history[h.mac] = KnownDevice(mac: h.mac, ip: h.ip, name: h.hostname == "шлюз" ? "" : h.hostname,
                                             firstSeen: now, lastSeen: now)
                if !firstRun {
                    hosts[i].isNew = true
                    seenThisSession.insert(h.mac)
                }
            }
        }
        Store.save("lan.history", history)
    }

    /// Своё имя устройства (если задано).
    func label(_ mac: String) -> String? {
        guard let l = history[mac]?.label, !l.isEmpty else { return nil }
        return l
    }

    func note(_ mac: String) -> String? {
        guard let n = history[mac]?.note, !n.isEmpty else { return nil }
        return n
    }

    /// Запись истории для редактора имени и заметки; устройство без MAC в историю не попадает.
    func prepareEdit(mac: String, ip: String, hostname: String) -> KnownDevice? {
        guard Self.validMAC(mac) else { return nil }
        if history[mac] == nil {
            let now = Date()
            history[mac] = KnownDevice(mac: mac, ip: ip, name: hostname == "шлюз" ? "" : hostname, firstSeen: now, lastSeen: now)
        }
        return history[mac]
    }

    func edit(mac: String, ip: String, hostname: String) {
        editing = prepareEdit(mac: mac, ip: ip, hostname: hostname)
    }

    func saveInfo(mac: String, label: String, note: String, kind: DeviceKind?) {
        guard var k = history[mac] else { return }
        let l = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
        k.label = l.isEmpty ? nil : String(l.prefix(80))
        k.note = n.isEmpty ? nil : String(n.prefix(500))
        k.kind = kind
        history[mac] = k
        Store.save("lan.history", history)
    }

    /// Устройства из резервной копии: имя, заметка и тип берутся из файла, если они там есть.
    func merge(_ list: [Backup.Device]) -> String {
        var added = 0, updated = 0, same = 0, noMac = 0
        for d in list {
            guard Self.validMAC(d.mac) else { noMac += 1; continue }
            if var k = history[d.mac] {
                k.label = d.label ?? k.label
                k.note = d.note ?? k.note
                k.kind = d.kind ?? k.kind
                if k == history[d.mac] { same += 1 } else { history[d.mac] = k; updated += 1 }
            } else {
                history[d.mac] = KnownDevice(mac: d.mac, ip: d.ip, name: d.name, firstSeen: d.first, lastSeen: d.last, label: d.label, note: d.note, kind: d.kind)
                added += 1
            }
        }
        Store.save("lan.history", history)
        return Backup.summary(added, updated, same, noMac: noMac)
    }

    static func canEdit(_ mac: String) -> Bool { validMAC(mac) }

    func forget(_ mac: String) {
        history[mac] = nil
        Store.save("lan.history", history)
    }

    func clearHistory() {
        history = [:]
        seenThisSession = []
        for i in hosts.indices { hosts[i].isNew = false }
        Store.save("lan.history", history)
    }

    var report: Report {
        guard !hosts.isEmpty else { return Report() }
        var r = Report("Подсеть \(subnet)")
        let newCount = hosts.filter(\.isNew).count
        r.metrics([
            RMetric("Устройств", "\(hosts.count)"),
            RMetric("Новых", "\(newCount)", newCount > 0 ? .warn : .muted),
            RMetric("Известно за всё время", "\(history.count)"),
        ])
        if let s = status { r.text(s) }
        let vendors = Dictionary(grouping: hosts) { $0.vendor.isEmpty ? "Неизвестно" : $0.vendor }
            .map { ($0.key, $0.value.count) }.sorted { $0.1 > $1.1 }.prefix(10)
        if vendors.count > 1 {
            r.chart(RChart(title: "Производители", unit: "шт.", series: [RSeries(name: "", values: vendors.map { Double($0.1) })],
                           xLabels: vendors.map { String($0.0.prefix(14)) }, bars: true))
        }
        let sorted = hosts.sorted { $0.sortKey < $1.sortKey }
        let withNotes = sorted.contains { note($0.mac) != nil }
        r.table(["IP", "MAC", "Производитель", "Имя"] + (withNotes ? ["Заметка"] : []) + ["Отметка"], sorted.map { h in
            [RCell(h.ip, mono: true), RCell(h.mac, mono: true), RCell(h.vendor), RCell(label(h.mac) ?? h.hostname)]
                + (withNotes ? [RCell(note(h.mac) ?? "")] : [])
                + [RCell(h.isNew ? "новое" : "", h.isNew ? .warn : .plain)]
        })
        return r
    }

    /// Любое подключение к узлу LAN вызывает системный запрос доступа к локальной сети.
    private func requestLocalNetworkAccess() async {
        guard let gw = await NetInfo.defaultRoute().gateway, Validator.isIPv4(gw) else { return }
        _ = await PortProbe.check(host: gw, port: 80, timeout: 0.5)
    }

    static func openLocalNetworkSettings() {
        #if os(macOS)
        let page = "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork"
        #else
        let page = UIApplication.openSettingsURLString
        #endif
        if let url = URL(string: page) {
            Platform.open(url)
        }
    }

    private func resolveNames() async {
        let ips = hosts.filter { $0.hostname.isEmpty }.map(\.ip)
        await withTaskGroup(of: (String, String).self) { group in
            for ip in ips {
                group.addTask { (ip, await LANModel.name(ip)) }
            }
            for await (ip, name) in group where !name.isEmpty {
                if let i = hosts.firstIndex(where: { $0.ip == ip }) { hosts[i].hostname = name }
            }
        }
    }

    /// Ответа DNS ждут отдельные потоки: на телефоне общих всего несколько, и без имён в сети программа бы замирала.
    nonisolated static func name(_ ip: String) async -> String {
        await withCheckedContinuation { c in DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: reverseName(ip)) } }
    }

    nonisolated static func reverseName(_ ip: String) -> String {
        var sa = sockaddr_in()
        sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sa.sin_family = sa_family_t(AF_INET)
        inet_pton(AF_INET, ip, &sa.sin_addr)
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let rc = withUnsafePointer(to: &sa) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NAMEREQD)
            }
        }
        return rc == 0 ? host.asString : ""
    }

    static func normalizeMAC(_ m: String) -> String {
        m.split(separator: ":").map { $0.count == 1 ? "0" + $0 : String($0) }.joined(separator: ":")
    }

    /// ARP-sweep подсети, затем чтение ARP-таблицы.
    func sweep() {
        guard let parsed = parseSubnet() else {
            status = "Некорректная подсеть (пример: 192.168.1.0/24, не крупнее /22)"
            return
        }
        let r = parsed
        var targets: [String] = []
        var a = r.firstHost
        while a <= r.lastHost {
            targets.append(IPv4Calc.str(a))
            if a == UInt32.max { break }
            a += 1
        }
        sweeping = true
        progress = 0
        total = targets.count
        status = "Опрос \(targets.count) адресов…"

        task = Task {
            // ARP-sweep: UDP-пакет на каждый адрес заставляет ядро разослать ARP-запросы.
            for pass in 0..<2 {
                var i = 0
                while i < targets.count {
                    if Task.isCancelled { break }
                    let slice = Array(targets[i..<min(i + 64, targets.count)])
                    await Task.detached { ARPTable.poke(slice) }.value
                    if pass == 0 { self.progress = min(targets.count, i + slice.count) }
                    i += slice.count
                    try? await Task.sleep(for: .milliseconds(25))
                }
                try? await Task.sleep(for: .seconds(1.5))
            }
            let inRange = Set(targets)
            await self.readARP()
            var alive = 0
            for i in self.hosts.indices where inRange.contains(self.hosts[i].ip) || self.hosts[i].hostname == Platform.thisDevice {
                self.hosts[i].alive = true
                alive += 1
            }
            IPPlan.shared.observe(self.hosts.filter(\.alive).map { .init(ip: $0.ip, mac: $0.mac, host: $0.hostname) })
            self.status = "Найдено устройств в \(self.subnet): \(alive)" + self.proxyNote
            self.sweeping = false
        }
    }

    func stop() { task?.cancel() }

    private func parseSubnet() -> IPv4Result? {
        let parts = subnet.trimmingCharacters(in: .whitespaces).split(separator: "/")
        guard parts.count == 2, let ip = IPv4Calc.parse(String(parts[0])), let p = Int(parts[1]),
              (22...30).contains(p) else { return nil }
        return IPv4Result(address: ip, prefix: p)
    }

}

struct LANView: View {
    @ObservedObject var model: LANModel
    @ObservedObject private var watch = LanWatch.shared

    var body: some View {
        ToolPage(tool: .lan, subtitle: Platform.isPhone ? "Поиск устройств в локальной сети. \(Platform.deviceWord) не показывает программам MAC-адреса, поэтому производителя и новые устройства узнать нельзя" : "Поиск устройств в локальной сети (ARP-sweep + ARP-таблица)", report: { model.report }) {
            Bar(spacing: 10) {
                Text("Подсеть:")
                TextField("192.168.1.0/24", text: $model.subnet)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 180)
                RunButton(isRunning: model.sweeping, startTitle: "Сканировать сеть", start: model.sweep, stop: model.stop)
                #if os(macOS)
                Button {
                    Task { await model.readARP() }
                } label: {
                    Label("Только ARP", systemImage: "list.bullet.rectangle")
                }
                .disabled(model.sweeping)
                Spacer()
                Button {
                    model.showHistory = true
                } label: {
                    Label("История (\(model.history.count))", systemImage: "clock.arrow.circlepath")
                }
                #endif
            }
            Bar {
                if let s = model.status { Text(s).foregroundStyle(.secondary) }
                if model.newCount > 0 {
                    Text("новых: \(model.newCount)")
                        .font(.caption.bold())
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.orange.opacity(0.2)))
                        .foregroundStyle(.orange)
                }
                Spacer()
                Text(Platform.isPhone ? Platform.menuHint : "Двойной щелчок — имя и заметка, правый клик — действия").font(.caption).foregroundStyle(.secondary)
            }
            #if os(macOS)
            Bar(spacing: 10) {
                Picker("Сообщать о новых устройствах", selection: Binding(get: { watch.every }, set: { v in
                    watch.change(v)
                    if v > 0 { Task { _ = await Notifier.requestPermission() } }
                })) { ForEach(LanWatch.schedules, id: \.self) { Text(LanWatch.title($0)).tag($0) } }
                .fixedSize()
                .help("Программа сама проверяет сеть и сообщает о незнакомых устройствах. Работает, пока программа открыта или включена работа в фоне.")
                if watch.busy { ProgressView().controlSize(.small) }
                Text(watch.status).font(.callout).foregroundStyle(watch.elsewhere ? .orange : .secondary).lineLimit(1).help(watch.status)
                if watch.elsewhere { Button("Следить за этой сетью") { watch.follow() } }
                Spacer(minLength: 0)
            }
            #endif
            if model.needsPermission {
                HStack {
                    Image(systemName: "lock.shield").foregroundStyle(.orange)
                    Text("\(Platform.system) скрывает устройства локальной сети: разрешите приложению доступ к локальной сети.")
                    Spacer()
                    Button("Настройки…") { LANModel.openLocalNetworkSettings() }
                    Button("Повторить") { Task { await model.readARP() } }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
            }
            if model.sweeping {
                ProgressView(value: Double(model.progress), total: Double(max(model.total, 1)))
            }
            Table(model.hosts, sortOrder: $model.sortOrder) {
                TableColumn("IP адрес", value: \.sortKey) { h in
                    HStack(spacing: 6) {
                        Circle().fill(h.alive ? Color.green : Color.gray.opacity(0.4)).frame(width: 8, height: 8)
                        Text(h.ip).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    }
                }
                .width(min: 130, ideal: 150)
                TableColumn("MAC адрес", value: \.mac) { h in
                    Text(h.mac).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }
                .width(min: 140, ideal: 160)
                TableColumn("Производитель", value: \.vendor) { h in
                    Text(h.vendor)
                        .foregroundStyle(OUI.vendor(h.mac) == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .help(h.vendor)
                }
                .width(min: 120, ideal: 170)
                TableColumn("Имя", value: \.hostname) { h in
                    HStack(spacing: 6) {
                        if let l = model.label(h.mac) {
                            Text(l).fontWeight(.medium)
                            if !h.hostname.isEmpty, h.hostname != l { Text(h.hostname).foregroundStyle(.secondary) }
                        } else {
                            Text(h.hostname).textSelection(.enabled)
                        }
                        if let n = model.note(h.mac) {
                            Image(systemName: "note.text").foregroundStyle(.secondary).help(n)
                        }
                        if h.isNew {
                            Text("Новое")
                                .font(.caption2.bold())
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Capsule().fill(Color.orange.opacity(0.2)))
                                .foregroundStyle(.orange)
                        }
                    }
                }
                TableColumn("Интерфейс", value: \.iface).width(80)
            }
            .contextMenu(forSelectionType: LANHost.ID.self) { ids in
                if let ip = ids.first, let h = model.hosts.first(where: { $0.ip == ip }) {
                    if LANModel.canEdit(h.mac) {
                        Button("Имя, заметка и тип…") { model.edit(mac: h.mac, ip: h.ip, hostname: h.hostname) }
                        Divider()
                    }
                    DeviceMenu(ip: h.ip, mac: h.mac, name: model.label(h.mac) ?? h.hostname)
                }
            } primaryAction: { ids in
                if let ip = ids.first, let h = model.hosts.first(where: { $0.ip == ip }) {
                    model.edit(mac: h.mac, ip: h.ip, hostname: h.hostname)
                }
            }
            .onChange(of: model.sortOrder) { model.hosts.sort(using: model.sortOrder) }
            .sheet(isPresented: $model.showHistory) { LANHistorySheet(model: model) }
            .sheet(item: $model.editing) { d in DeviceInfoSheet(model: model, device: d) }
        }
        .task {
            await model.detectSubnet()
            if model.hosts.isEmpty, !Platform.isPhone { await model.readARP() }
        }
    }
}

struct LANHistorySheet: View {
    @ObservedObject var model: LANModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false
    @State private var editing: KnownDevice?

    private static let dateStyle = Date.FormatStyle().day(.twoDigits).month(.twoDigits).year(.twoDigits).hour().minute()

    private var rows: [KnownDevice] { model.history.values.sorted { $0.lastSeen > $1.lastSeen } }
    private var online: Set<String> { Set(model.hosts.map(\.mac)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("История устройств").font(.title2.bold())
                Spacer()
                Text("Всего: \(rows.count)").foregroundStyle(.secondary)
            }
            Text("Устройства запоминаются по MAC-адресу при каждом сканировании; которых раньше не было, помечаются «Новое». Телефоны с «частным адресом Wi-Fi» могут появляться под новым MAC.")
                .font(.caption).foregroundStyle(.secondary)
            Table(rows) {
                TableColumn("") { d in
                    Circle().fill(online.contains(d.mac) ? Color.green : Color.gray.opacity(0.4)).frame(width: 8, height: 8)
                }
                .width(12)
                TableColumn("Имя") { d in
                    HStack(spacing: 4) {
                        Text(d.display.isEmpty ? "—" : d.display).fontWeight(d.label == nil ? .regular : .medium)
                        if let n = d.note, !n.isEmpty { Image(systemName: "note.text").foregroundStyle(.secondary).help(n) }
                    }
                }
                TableColumn("Последний IP") { d in Text(d.ip).font(.system(.body, design: .monospaced)) }
                    .width(min: 110, ideal: 120)
                TableColumn("MAC") { d in Text(d.mac).font(.system(.body, design: .monospaced)).textSelection(.enabled) }
                    .width(min: 140, ideal: 150)
                TableColumn("Производитель") { d in Text(d.vendor).lineLimit(1).help(d.vendor) }
                TableColumn("Впервые") { d in Text(d.firstSeen.formatted(Self.dateStyle)).monospacedDigit() }
                    .width(min: 90, ideal: 100)
                TableColumn("Последний раз") { d in Text(d.lastSeen.formatted(Self.dateStyle)).monospacedDigit() }
                    .width(min: 90, ideal: 100)
                TableColumn("") { d in
                    Button { model.forget(d.mac) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help("Забыть устройство")
                }
                .width(24)
            }
            .contextMenu(forSelectionType: KnownDevice.ID.self) { ids in
                if let mac = ids.first, let d = model.history[mac] {
                    Button("Имя, заметка и тип…") { editing = model.history[d.mac] }
                    Divider()
                    DeviceMenu(ip: d.ip, mac: d.mac, name: d.display)
                    Divider()
                    Button("Забыть устройство") { model.forget(d.mac) }
                }
            } primaryAction: { ids in
                if let mac = ids.first { editing = model.history[mac] }
            }
            HStack {
                Button("Очистить историю", role: .destructive) { confirmClear = true }
                    .disabled(rows.isEmpty)
                Spacer()
                Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .sheetSize(minWidth: 860, minHeight: 480)
        .sheet(item: $editing) { d in DeviceInfoSheet(model: model, device: d) }
        .confirmationDialog("Очистить историю устройств?", isPresented: $confirmClear) {
            Button("Очистить", role: .destructive) { model.clearHistory() }
        } message: {
            Text("Все известные устройства будут забыты вместе с именами и заметками; следующее сканирование начнёт историю заново.")
        }
    }
}

/// Своё имя, заметка и тип устройства. Хранятся в истории по MAC-адресу.
struct DeviceInfoSheet: View {
    @ObservedObject var model: LANModel
    let device: KnownDevice
    @Environment(\.dismiss) private var dismiss
    @State private var label = ""
    @State private var note = ""
    @State private var kind: DeviceKind?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Устройство").font(.title2.bold())
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("MAC").foregroundStyle(.secondary)
                    Text(device.mac).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }
                GridRow {
                    Text("Последний IP").foregroundStyle(.secondary)
                    Text(device.ip).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }
                GridRow {
                    Text("Производитель").foregroundStyle(.secondary)
                    Text(device.vendor.isEmpty ? "—" : device.vendor)
                }
                if !device.name.isEmpty {
                    GridRow {
                        Text("Имя в сети").foregroundStyle(.secondary)
                        Text(device.name)
                    }
                }
                GridRow {
                    Text("Своё имя").foregroundStyle(.secondary)
                    TextField("например, Принтер бухгалтерии", text: $label)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Тип").foregroundStyle(.secondary)
                    Picker("", selection: $kind) {
                        Text("Определять автоматически").tag(DeviceKind?.none)
                        Divider()
                        ForEach(DeviceKind.allCases) { k in
                            Label(k.single, systemImage: k.icon).tag(DeviceKind?.some(k))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 280, alignment: .leading)
                }
                GridRow(alignment: .top) {
                    Text("Заметка").foregroundStyle(.secondary)
                    TextField("где стоит, кто отвечает, инвентарный номер…", text: $note, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(3...6)
                }
            }
            Text("Имя, тип и заметка видны в сканере LAN, на карте сети и в отчётах. Хранятся только на этом устройстве.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Сохранить") {
                    model.saveInfo(mac: device.mac, label: label, note: note, kind: kind)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .sheetSize(width: 520)
        .onAppear {
            label = device.label ?? ""
            note = device.note ?? ""
            kind = device.kind
        }
    }
}
