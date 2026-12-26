import SwiftUI

@MainActor
final class DhcpModel: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var status = ""
    @Published private(set) var failed = false
    @Published private(set) var servers: [DhcpServer] = []
    @Published private(set) var ifaces: [DhcpIface] = []
    @Published private(set) var done: Date?
    private var blocked = false

    private final class Flag: @unchecked Sendable {
        private let l = NSLock(); private var v = false
        var on: Bool { get { l.lock(); defer { l.unlock() }; return v } set { l.lock(); v = newValue; l.unlock() } }
    }
    private var flag = Flag()

    func start() {
        guard !running else { return }
        let f = Flag(); flag = f
        running = true; failed = false; servers = []; ifaces = []; done = nil; status = "Опрашиваю сеть, около 8 секунд…"
        Task {
            await NetInfo.loadMacs()
            let route = await NetInfo.defaultRoute()
            let ifs = Dhcp.interfaces(gateway: route.gateway, main: route.interface)
            ifaces = ifs
            do {
                var list: [DhcpServer] = try await withCheckedThrowingContinuation { k in
                    DispatchQueue.global(qos: .userInitiated).async {
                        k.resume(with: Swift.Result { try Dhcp.probe(ifs, stop: { f.on }, found: { l in Task { @MainActor in if self.running, self.flag === f { self.servers = l } } }) })
                    }
                }
                if !f.on {
                    let arp = await Task.detached { ARPTable.read() }.value
                    for i in list.indices { list[i].mac = arp.first { $0.ip == list[i].from }?.mac }
                }
                blocked = list.isEmpty && !f.on ? await Self.firewallOn() : false
                servers = list; status = f.on ? "Остановлено" : ""; if !f.on { done = Date() }
            } catch { failed = true; status = error.localizedDescription }
            running = false
        }
    }

    func stop() { flag.on = true }

    /// Брандмауэр macOS молча отбрасывает ответы, пока программе не разрешены входящие соединения.
    private static func firewallOn() async -> Bool {
        let r = await Shell.run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"], timeout: 5)
        return r.output.contains("State = 1") || r.output.contains("State = 2")
    }

    var notes: [(RTone, String)] {
        guard done != nil else { return [] }
        return Dhcp.notes(servers, ifaces) + (blocked ? [(.warn, "На этом Mac включён брандмауэр: он мог не пропустить ответы. Разрешите программе входящие соединения в разделе «Системные настройки → Сеть → Брандмауэр → Параметры» и повторите проверку.")] : [])
    }
    var count: Int { Set(servers.map { $0.iface + $0.ip }).count }

    var report: Report {
        guard done != nil else { return Report() }
        var r = Report("Интерфейсы: " + ifaces.map { "\($0.name) (\($0.ip))" }.joined(separator: ", "))
        r.metrics([RMetric("Серверов DHCP", "\(count)", count == 1 ? .good : .warn), RMetric("Ваш адрес", ifaces.first?.ip ?? "—"), RMetric("Шлюз", ifaces.first { !$0.gateway.isEmpty }?.gateway ?? "—")])
        r.notes(notes)
        for s in servers {
            r.heading("Сервер \(s.ip)" + (ifaces.count > 1 ? " (\(s.iface))" : ""))
            r.pairs(s.rows.map { ($0.0, RCell($0.1)) })
        }
        return r
    }
}

struct DhcpView: View {
    @ObservedObject var model: DhcpModel

    var body: some View {
        ToolPage(tool: .dhcp, subtitle: "Какие серверы раздают адреса в вашей сети и нет ли среди них лишнего", report: { model.report }) {
            HStack {
                RunButton(isRunning: model.running, startTitle: "Проверить", start: model.start, stop: model.stop)
                if model.running { ProgressView().controlSize(.small) }
                Text(model.status).foregroundStyle(model.failed ? Color.red : .secondary).textSelection(.enabled)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if model.done != nil || !model.servers.isEmpty {
                        HStack(spacing: 10) {
                            StatCard(title: "Серверов DHCP", value: "\(model.count)", color: model.count == 1 ? .green : .orange, icon: "server.rack")
                            StatCard(title: "Ваш адрес", value: model.ifaces.first?.ip ?? "—", icon: "desktopcomputer")
                            StatCard(title: "Шлюз", value: model.ifaces.first { !$0.gateway.isEmpty }?.gateway ?? "—", icon: "wifi.router")
                        }
                    }
                    ForEach(Array(model.notes.enumerated()), id: \.offset) { _, n in
                        Label(n.1, systemImage: n.0 == .good ? "checkmark.circle.fill" : n.0 == .plain ? "info.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(n.0 == .good ? Color.green : n.0 == .plain ? .secondary : n.0 == .bad ? .red : .orange).textSelection(.enabled)
                    }
                    ForEach(model.servers) { s in
                        Card(title: "Сервер \(s.ip)" + (model.ifaces.count > 1 ? " · \(s.iface)" : "")) {
                            ForEach(s.rows, id: \.0) { KVRow(key: $0.0, value: $0.1) }
                        }
                    }
                    Text("Программа отправляет обычный запрос адреса и собирает ответы всех серверов. Сам адрес она не занимает и настройки сети не меняет. Проверяется только та сеть, к которой подключён компьютер.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
