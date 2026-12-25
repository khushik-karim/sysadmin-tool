import SwiftUI
import AppKit

@main
struct SysAdminToolApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("SysAdmin Tool") {
            ContentView()
                .frame(minWidth: 1050, minHeight: 680)
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
            ReportCommands()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        Notifier.setUp()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

// MARK: - Навигация

enum Tool: String, CaseIterable, Identifiable, Hashable {
    case overview, wifi, heatmap, interference, lan, netmap, discovery
    case ping, traceroute, mtr, speedtest, monitor, portscan
    case dns, whois, propagation, zone, http, certs, mail, dnsbl
    case ipcalc, wol, converters

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Обзор сети"
        case .wifi: "Wi-Fi анализатор"
        case .heatmap: "Тепловая карта Wi-Fi"
        case .interference: "Помехи Wi-Fi"
        case .lan: "Сканер LAN / ARP"
        case .netmap: "Карта сети"
        case .discovery: "Сервисы в сети"
        case .ping: "Ping"
        case .traceroute: "Traceroute"
        case .mtr: "MTR"
        case .speedtest: "Тест скорости"
        case .monitor: "Мониторинг"
        case .portscan: "Сканер портов"
        case .dns: "DNS Lookup"
        case .whois: "Whois"
        case .propagation: "Распространение DNS"
        case .zone: "Проверка DNS-зоны"
        case .http: "HTTP / SSL"
        case .certs: "Сроки сертификатов"
        case .mail: "Проверка почты"
        case .dnsbl: "Спам-списки"
        case .ipcalc: "IP калькулятор"
        case .wol: "Wake-on-LAN"
        case .converters: "Конвертеры"
        }
    }

    var icon: String {
        switch self {
        case .overview: "network"
        case .wifi: "wifi"
        case .heatmap: "square.grid.3x3.fill"
        case .interference: "waveform.badge.exclamationmark"
        case .lan: "desktopcomputer"
        case .netmap: "point.3.connected.trianglepath.dotted"
        case .discovery: "bonjour"
        case .ping: "waveform.path.ecg"
        case .traceroute: "point.topleft.down.to.point.bottomright.curvepath"
        case .mtr: "chart.bar.xaxis"
        case .speedtest: "speedometer"
        case .monitor: "heart.text.square"
        case .portscan: "door.left.hand.open"
        case .dns: "globe"
        case .whois: "person.text.rectangle"
        case .propagation: "globe.europe.africa"
        case .zone: "server.rack"
        case .http: "lock.shield"
        case .certs: "calendar.badge.clock"
        case .mail: "envelope.badge.shield.half.filled"
        case .dnsbl: "hand.raised.slash"
        case .ipcalc: "function"
        case .wol: "power"
        case .converters: "arrow.left.arrow.right.square"
        }
    }

    var section: String {
        switch self {
        case .overview, .wifi, .heatmap, .interference, .lan, .netmap, .discovery: "Сеть"
        case .ping, .traceroute, .mtr, .portscan, .monitor, .speedtest: "Диагностика"
        case .dns, .whois, .http, .mail, .propagation, .zone, .dnsbl, .certs: "DNS и веб"
        case .ipcalc, .wol, .converters: "Утилиты"
        }
    }

    static let sections = ["Сеть", "Диагностика", "DNS и веб", "Утилиты"]
}

struct ContentView: View {
    @AppStorage("lastTool") private var lastTool = Tool.overview.rawValue
    @State private var selection: Tool?

    // Модели живут на уровне окна, чтобы процессы (ping и т.п.)
    // не прерывались при переключении инструментов.
    @StateObject private var overview = OverviewModel()
    @StateObject private var wifi = WiFiModel()
    @StateObject private var heatmap = HeatmapModel()
    @StateObject private var interference = InterferenceModel()
    @StateObject private var lan = LANModel()
    @StateObject private var ping = PingModel()
    @StateObject private var trace = TracerouteModel()
    @StateObject private var mtr = MTRModel()
    @StateObject private var ports = PortScanModel()
    @StateObject private var dns = DNSModel()
    @StateObject private var whois = WhoisModel()
    @StateObject private var http = HTTPModel()
    @StateObject private var mail = MailModel()
    @StateObject private var ipcalc = IPCalcModel()
    @StateObject private var wol = WOLModel()
    @StateObject private var converters = ConvertersModel()
    @StateObject private var discovery = DiscoveryModel()
    @StateObject private var speedtest = SpeedTestModel()
    @StateObject private var certs = CertsModel()
    @StateObject private var monitor = MonitorModel()
    @StateObject private var dnsbl = DNSBLModel()
    @StateObject private var propagation = PropagationModel()
    @StateObject private var netmap = NetMapModel()
    @StateObject private var zone = ZoneModel()

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(Tool.sections, id: \.self) { section in
                    Section(section) {
                        ForEach(Tool.allCases.filter { $0.section == section }) { tool in
                            Label(tool.title, systemImage: tool.icon).tag(tool)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            detail(for: selection ?? .overview)
                .navigationTitle((selection ?? .overview).title)
        }
        .onAppear { selection = Tool(rawValue: lastTool) ?? .overview }
        // Фоновые задачи, которые идут, пока открыто приложение.
        .task { monitor.resumeIfNeeded() }
        .task { await certs.autoCheckLoop() }
        .onChange(of: selection) { if let s = selection { lastTool = s.rawValue } }
        .onReceive(ToolRouter.shared.$request.compactMap { $0 }) { handle($0) }
    }

    /// Действие из меню устройства: подставить адрес в нужный инструмент и открыть его.
    private func handle(_ r: ToolRouter.Request) {
        ToolRouter.shared.request = nil
        switch r.action {
        case .ping:
            ping.stop()
            ping.host = r.host
            selection = .ping
            ping.start()
        case .mtr:
            if mtr.running { mtr.stop() }
            mtr.host = r.host
            selection = .mtr
            mtr.start()
        case .portscan:
            if ports.running { ports.stop() }
            ports.host = r.host
            if r.port > 0 {
                ports.mode = .list
                ports.list = String(r.port)
            }
            selection = .portscan
            ports.start()
        case .wake:
            wol.mac = r.mac
            if !r.name.isEmpty { wol.name = r.name }
            selection = .wol
            wol.wake(mac: r.mac, broadcast: wol.broadcast, port: wol.port, label: r.name.isEmpty ? r.mac : r.name)
        case .monitor:
            monitor.newKind = .ping
            monitor.newAddress = r.host
            monitor.newComment = ""
            monitor.newGroup = ""
            monitor.add()
            selection = .monitor
        case .certs:
            certs.newHost = r.port > 0 && r.port != 443 ? "\(r.host):\(r.port)" : r.host
            certs.add()
            selection = .certs
        }
    }

    @ViewBuilder
    private func detail(for tool: Tool) -> some View {
        switch tool {
        case .overview: OverviewView(model: overview)
        case .wifi: WiFiView(model: wifi)
        case .heatmap: HeatmapView(model: heatmap)
        case .interference: InterferenceView(model: interference)
        case .lan: LANView(model: lan)
        case .ping: PingView(model: ping)
        case .traceroute: TracerouteView(model: trace)
        case .mtr: MTRView(model: mtr)
        case .portscan: PortScanView(model: ports)
        case .dns: DNSView(model: dns)
        case .whois: WhoisView(model: whois)
        case .http: HTTPView(model: http)
        case .mail: MailView(model: mail)
        case .ipcalc: IPCalcView(model: ipcalc)
        case .wol: WOLView(model: wol)
        case .converters: ConvertersView(model: converters)
        case .discovery: DiscoveryView(model: discovery)
        case .speedtest: SpeedTestView(model: speedtest)
        case .certs: CertsView(model: certs)
        case .monitor: MonitorView(model: monitor)
        case .dnsbl: DNSBLView(model: dnsbl)
        case .propagation: PropagationView(model: propagation)
        case .netmap: NetMapView(model: netmap, lan: lan)
        case .zone: ZoneView(model: zone)
        }
    }
}
