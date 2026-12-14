import SwiftUI
import Network

enum PortState: String {
    case open = "Открыт"
    case closed = "Закрыт"
    case filtered = "Фильтруется"
}

struct PortResult: Identifiable {
    var id: UInt16 { port }
    let port: UInt16
    let state: PortState
    let latencyMs: Int?
    var service: String { PortProbe.services[port] ?? "" }
}

private final class OnceFlag: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()
    func set() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

enum PortProbe {
    static let queue = DispatchQueue(label: "portprobe", attributes: .concurrent)

    static func check(host: String, port: UInt16, timeout: Double) async -> (PortState, Int?) {
        guard let p = NWEndpoint.Port(rawValue: port) else { return (.closed, nil) }
        let start = Date()
        return await withCheckedContinuation { cont in
            let tcp = NWProtocolTCP.Options()
            tcp.connectionTimeout = Int(ceil(timeout))
            tcp.noDelay = true
            let params = NWParameters(tls: nil, tcp: tcp)
            let conn = NWConnection(host: NWEndpoint.Host(host), port: p, using: params)
            let once = OnceFlag()
            let finish: (PortState) -> Void = { st in
                guard once.set() else { return }
                conn.stateUpdateHandler = nil
                conn.cancel()
                let ms = st == .open ? Int(Date().timeIntervalSince(start) * 1000) : nil
                cont.resume(returning: (st, ms))
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(.open)
                case .waiting, .failed: finish(.closed)
                default: break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(.filtered) }
        }
    }

    static let services: [UInt16: String] = [
        20: "FTP-data", 21: "FTP", 22: "SSH", 23: "Telnet", 25: "SMTP", 53: "DNS", 67: "DHCP",
        80: "HTTP", 88: "Kerberos", 110: "POP3", 111: "RPC", 123: "NTP", 135: "MS-RPC", 137: "NetBIOS",
        139: "NetBIOS-SSN", 143: "IMAP", 161: "SNMP", 179: "BGP", 389: "LDAP", 443: "HTTPS", 445: "SMB",
        465: "SMTPS", 514: "Syslog", 515: "LPD", 548: "AFP", 554: "RTSP", 587: "Submission", 631: "IPP/CUPS",
        636: "LDAPS", 873: "rsync", 993: "IMAPS", 995: "POP3S", 1080: "SOCKS", 1194: "OpenVPN",
        1433: "MS SQL", 1521: "Oracle", 1723: "PPTP", 1883: "MQTT", 2049: "NFS", 2375: "Docker",
        2376: "Docker TLS", 3000: "Dev HTTP", 3128: "Squid", 3306: "MySQL", 3389: "RDP", 5000: "UPnP/Dev",
        5060: "SIP", 5222: "XMPP", 5353: "mDNS", 5432: "PostgreSQL", 5601: "Kibana", 5672: "AMQP",
        5900: "VNC", 5985: "WinRM", 5986: "WinRM HTTPS", 6379: "Redis", 6443: "Kubernetes API",
        7001: "WebLogic", 8000: "HTTP-alt", 8006: "Proxmox", 8080: "HTTP-proxy", 8081: "HTTP-alt",
        8443: "HTTPS-alt", 8888: "HTTP-alt", 9000: "SonarQube/PHP-FPM", 9090: "Prometheus",
        9100: "JetDirect/node_exporter", 9200: "Elasticsearch", 9418: "Git", 10000: "Webmin",
        11211: "Memcached", 27017: "MongoDB", 51820: "WireGuard",
    ]

    static let common: [UInt16] = services.keys.sorted()
}

@MainActor
final class PortScanModel: ObservableObject {
    enum Mode: String, CaseIterable { case common = "Популярные", range = "Диапазон", list = "Список" }

    @Published var host = "127.0.0.1"
    @Published var mode: Mode = .common
    @Published var from = 1
    @Published var to = 1024
    @Published var list = "22, 80, 443, 3389, 8080"
    @Published var timeout = 1.0
    @Published var concurrency = 100
    @Published var onlyOpen = true
    @Published var results: [PortResult] = []
    @Published var scanned = 0
    @Published var total = 0
    @Published var running = false
    @Published var elapsed: Double?
    @Published var error: String?

    private var task: Task<Void, Never>?

    var visible: [PortResult] {
        (onlyOpen ? results.filter { $0.state == .open } : results).sorted { $0.port < $1.port }
    }

    var openCount: Int { results.filter { $0.state == .open }.count }

    private func ports() -> [UInt16] {
        switch mode {
        case .common:
            return PortProbe.common
        case .range:
            let a = max(1, min(from, to)), b = min(65535, max(from, to))
            return (a...b).map { UInt16($0) }
        case .list:
            var out: [UInt16] = []
            for part in list.split(whereSeparator: { $0 == "," || $0 == " " }) {
                let r = part.split(separator: "-")
                if r.count == 2, let a = UInt16(r[0]), let b = UInt16(r[1]), a <= b {
                    out += Array(a...b)
                } else if let p = UInt16(part) {
                    out.append(p)
                }
            }
            return Array(Set(out)).sorted()
        }
    }

    func start() {
        guard let h = Validator.host(host) else { error = "Некорректный адрес"; return }
        let ports = ports()
        guard !ports.isEmpty else { error = "Нет портов для сканирования"; return }
        error = nil
        results = []
        scanned = 0
        total = ports.count
        running = true
        elapsed = nil
        let timeout = self.timeout
        let limit = min(concurrency, ports.count)
        let startDate = Date()

        task = Task {
            await withTaskGroup(of: PortResult.self) { group in
                var idx = 0
                for _ in 0..<limit {
                    let p = ports[idx]; idx += 1
                    group.addTask {
                        let r = await PortProbe.check(host: h, port: p, timeout: timeout)
                        return PortResult(port: p, state: r.0, latencyMs: r.1)
                    }
                }
                for await r in group {
                    self.results.append(r)
                    self.scanned += 1
                    if Task.isCancelled { group.cancelAll(); break }
                    if idx < ports.count {
                        let p = ports[idx]; idx += 1
                        group.addTask {
                            let r = await PortProbe.check(host: h, port: p, timeout: timeout)
                            return PortResult(port: p, state: r.0, latencyMs: r.1)
                        }
                    }
                }
            }
            self.elapsed = Date().timeIntervalSince(startDate)
            self.running = false
        }
    }

    func stop() {
        task?.cancel()
    }
}

struct PortScanView: View {
    @ObservedObject var model: PortScanModel

    var body: some View {
        ToolPage(tool: .portscan, subtitle: "TCP connect-сканирование. Сканируйте только свои узлы или с разрешения владельца.", report: { model.report }) {
            HStack(spacing: 10) {
                TextField("Хост или IP", text: $model.host)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 200)
                Picker("", selection: $model.mode) {
                    ForEach(PortScanModel.Mode.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
                switch model.mode {
                case .common:
                    Text("\(PortProbe.common.count) портов").foregroundStyle(.secondary)
                case .range:
                    TextField("с", value: $model.from, format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder).frame(width: 70)
                    Text("–")
                    TextField("по", value: $model.to, format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder).frame(width: 70)
                case .list:
                    TextField("22, 80, 8000-8100", text: $model.list)
                        .textFieldStyle(.roundedBorder).frame(minWidth: 160)
                }
            }
            HStack(spacing: 14) {
                Picker("Таймаут", selection: $model.timeout) {
                    Text("0.3 с").tag(0.3); Text("0.5 с").tag(0.5); Text("1 с").tag(1.0); Text("2 с").tag(2.0)
                }
                .frame(width: 150)
                Picker("Потоков", selection: $model.concurrency) {
                    Text("20").tag(20); Text("50").tag(50); Text("100").tag(100); Text("250").tag(250)
                }
                .frame(width: 140)
                Toggle("Только открытые", isOn: $model.onlyOpen)
                Spacer()
                RunButton(isRunning: model.running, startTitle: "Сканировать", start: model.start, stop: model.stop)
            }

            if let e = model.error { Text(e).foregroundStyle(.red) }

            HStack(spacing: 10) {
                StatCard(title: "Проверено", value: "\(model.scanned) / \(model.total)")
                StatCard(title: "Открыто", value: "\(model.openCount)", color: .green)
                StatCard(title: "Время", value: model.elapsed.map { "\($0.fmt()) с" } ?? (model.running ? "…" : "—"))
            }
            .frame(maxWidth: 600)

            if model.running {
                ProgressView(value: Double(model.scanned), total: Double(max(model.total, 1)))
            }

            Table(model.visible) {
                TableColumn("Порт") { r in Text(verbatim: String(r.port)).font(.system(.body, design: .monospaced)) }
                    .width(70)
                TableColumn("Состояние") { r in
                    Label(r.state.rawValue, systemImage: r.state == .open ? "checkmark.circle.fill" : (r.state == .closed ? "xmark.circle" : "questionmark.circle"))
                        .foregroundStyle(r.state == .open ? .green : (r.state == .closed ? .secondary : .orange))
                }
                .width(130)
                TableColumn("Сервис") { r in Text(r.service) }
                TableColumn("Задержка") { r in Text(r.latencyMs.map { "\($0) мс" } ?? "") }
                    .width(80)
            }
        }
    }
}
