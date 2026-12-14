import SwiftUI
import AppKit

struct LANHost: Identifiable, Hashable {
    var id: String { ip }
    let ip: String
    var mac: String
    var iface: String
    var hostname: String = ""
    var alive = false

    var sortKey: UInt32 { IPv4Calc.parse(ip) ?? 0 }
    var vendor: String { OUI.describe(mac) }
}

@MainActor
final class LANModel: ObservableObject {
    @Published var hosts: [LANHost] = []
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
        needsPermission = entries.isEmpty && gateway != nil

        // Proxy ARP: некоторые роутеры отвечают своим MAC за любой адрес подсети.
        // Если один MAC отвечает за много адресов — это не устройства, скрываем их.
        var perMAC: [String: Int] = [:]
        for e in entries { perMAC[e.mac, default: 0] += 1 }
        var proxyHidden = 0
        entries = entries.filter { e in
            guard (perMAC[e.mac] ?? 0) > 3, e.ip != gateway else { return true }
            proxyHidden += 1
            return false
        }
        self.proxyHidden = proxyHidden

        let ownIPs = Set(NetInfo.interfaces().flatMap { $0.ipv4.map(\.address) })
        let known = Dictionary(uniqueKeysWithValues: hosts.map { ($0.ip, $0) })
        var found: [String: LANHost] = [:]
        for e in entries {
            var h = LANHost(ip: e.ip, mac: e.mac, iface: e.iface)
            if let old = known[e.ip], old.mac == e.mac {
                h.hostname = old.hostname
                h.alive = old.alive
            }
            if e.ip == gateway, h.hostname.isEmpty { h.hostname = "шлюз" }
            if ownIPs.contains(e.ip) { h.hostname = "этот Mac"; h.alive = true }
            found[e.ip] = h
        }
        // Сам Mac в ARP-таблице обычно не виден — добавляем отдельно.
        for iface in NetInfo.interfaces() where !iface.isLoopback {
            for a in iface.ipv4 where found[a.address] == nil && entries.contains(where: { $0.iface == iface.name }) {
                found[a.address] = LANHost(ip: a.address, mac: iface.mac ?? "—", iface: iface.name,
                                           hostname: "этот Mac", alive: true)
            }
        }
        hosts = Array(found.values).sorted(using: sortOrder)
        status = "Устройств в ARP-таблице: \(hosts.count)" + proxyNote
        await resolveNames()
    }

    /// Любое подключение к узлу LAN вызывает системный запрос доступа к локальной сети.
    private func requestLocalNetworkAccess() async {
        guard let gw = await NetInfo.defaultRoute().gateway, Validator.isIPv4(gw) else { return }
        _ = await PortProbe.check(host: gw, port: 80, timeout: 0.5)
    }

    static func openLocalNetworkSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
            NSWorkspace.shared.open(url)
        }
    }

    private func resolveNames() async {
        let ips = hosts.filter { $0.hostname.isEmpty }.map(\.ip)
        await withTaskGroup(of: (String, String).self) { group in
            for ip in ips {
                group.addTask { (ip, LANModel.reverseName(ip)) }
            }
            for await (ip, name) in group where !name.isEmpty {
                if let i = hosts.firstIndex(where: { $0.ip == ip }) { hosts[i].hostname = name }
            }
        }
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
            for i in self.hosts.indices where inRange.contains(self.hosts[i].ip) || self.hosts[i].hostname == "этот Mac" {
                self.hosts[i].alive = true
                alive += 1
            }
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

    var body: some View {
        ToolPage(tool: .lan, subtitle: "Поиск устройств в локальной сети (ARP-sweep + ARP-таблица)") {
            HStack(spacing: 10) {
                Text("Подсеть:")
                TextField("192.168.1.0/24", text: $model.subnet)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 180)
                RunButton(isRunning: model.sweeping, startTitle: "Сканировать сеть", start: model.sweep, stop: model.stop)
                Button {
                    Task { await model.readARP() }
                } label: {
                    Label("Только ARP", systemImage: "list.bullet.rectangle")
                }
                .disabled(model.sweeping)
                Spacer()
            }
            if let s = model.status { Text(s).foregroundStyle(.secondary) }
            if model.needsPermission {
                HStack {
                    Image(systemName: "lock.shield").foregroundStyle(.orange)
                    Text("macOS скрывает устройства локальной сети: разрешите приложению доступ к локальной сети.")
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
                TableColumn("Имя", value: \.hostname) { h in Text(h.hostname).textSelection(.enabled) }
                TableColumn("Интерфейс", value: \.iface).width(80)
            }
            .onChange(of: model.sortOrder) { model.hosts.sort(using: model.sortOrder) }
        }
        .task {
            await model.detectSubnet()
            if model.hosts.isEmpty { await model.readARP() }
        }
    }
}
