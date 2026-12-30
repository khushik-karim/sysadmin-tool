import SwiftUI
#if os(macOS)
import AppKit

@main
struct SysAdminToolApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("SysAdmin Tool", id: Background.windowID) {
            ContentView()
                .frame(minWidth: 1050, minHeight: 680)
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .appSettings) {
                Button("Настройки…") {
                    if Background.mainWindows.isEmpty { StatusBar.shared.openApp() }
                    ToolVisibility.shared.showSettings = true
                }
                .keyboardShortcut(",")
            }
            ReportCommands()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        Notifier.setUp()
        // Фоновые задачи не привязаны к окну: с работой в фоне они идут и без него.
        MonitorModel.shared.resumeIfNeeded()
        Telegram.shared.resume()
        Task { await CertsModel.shared.autoCheckLoop() }
        Task { await LanAgents.shared.loop() }
        Task { await SnmpWatch.shared.loop() }
        Task { await LanWatch.shared.loop() }
        Task { await Updates.shared.loop() }
        Task { await Digest.shared.loop() }
        Task { await ConfigWatch.shared.loop() }
        StatusBar.shared.refresh()
        if Background.enabled, Background.startedHidden {
            DispatchQueue.main.async {
                Background.mainWindows.forEach { $0.close() }
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    /// Повторное открытие из Finder или Launchpad, когда окна закрыты: сам SwiftUI без значка в Dock окно не показывает.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if hasVisibleWindows { return true }
        StatusBar.shared.openApp()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) { MonitorHistory.shared.flushAll() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !Background.enabled }
}

#endif

// MARK: - Навигация

enum Tool: String, CaseIterable, Identifiable, Hashable {
    case overview, wifi, heatmap, interference, lan, netmap, discovery
    case internet, ping, traceroute, mtr, speedtest, lanspeed, monitor, snmp, dhcp, portscan, security
    case dns, whois, propagation, zone, http, certs, mail, dnsbl
    case ipcalc, wol, converters, knowledge, configs, backup

    var id: String { rawValue }

    #if os(iOS)
    /// iPhone не показывает программам соседние сети Wi-Fi и силу сигнала и не умеет запускать ssh, поэтому этих инструментов нет.
    static let allCases: [Tool] = [.overview, .lan, .netmap, .discovery, .internet, .ping, .traceroute, .mtr, .speedtest, .lanspeed, .monitor, .snmp, .portscan, .security,
                                   .dns, .whois, .propagation, .zone, .http, .certs, .mail, .dnsbl, .ipcalc, .wol, .converters, .knowledge, .backup]
    #endif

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
        case .lanspeed: "Скорость LAN"
        case .monitor: "Мониторинг"
        case .snmp: "SNMP"
        case .dhcp: "Проверка DHCP"
        case .internet: "Не работает интернет"
        case .portscan: "Сканер портов"
        case .security: "Проверка безопасности"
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
        case .backup: "Резервная копия"
        case .configs: "Копии конфигураций"
        case .converters: "Конвертеры"
        case .knowledge: "База знаний"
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
        case .lanspeed: "arrow.left.arrow.right"
        case .monitor: "heart.text.square"
        case .snmp: "gauge.with.dots.needle.67percent"
        case .dhcp: "server.rack"
        case .internet: "stethoscope"
        case .portscan: "door.left.hand.open"
        case .security: "lock.shield"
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
        case .backup: "externaldrive.badge.timemachine"
        case .configs: "doc.on.doc"
        case .converters: "arrow.left.arrow.right.square"
        case .knowledge: "book"
        }
    }

    var section: String {
        switch self {
        case .overview, .wifi, .heatmap, .interference, .lan, .netmap, .discovery: "Сеть"
        case .internet, .ping, .traceroute, .mtr, .portscan, .security, .monitor, .snmp, .speedtest, .lanspeed, .dhcp: "Диагностика"
        case .dns, .whois, .http, .mail, .propagation, .zone, .dnsbl, .certs: "DNS и веб"
        case .ipcalc, .wol, .converters, .knowledge, .configs, .backup: "Утилиты"
        }
    }

    static let sections = ["Сеть", "Диагностика", "DNS и веб", "Утилиты"]
}

/// На iPhone у инструмента могут быть свои вложенные страницы (база знаний).
private struct DetailStack<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        #if os(iOS)
        NavigationStack { content }
        #else
        content
        #endif
    }
}

struct ContentView: View {
    @Environment(\.openWindow) private var openWindow
    @AppStorage("lastTool") private var lastTool = Tool.overview.rawValue
    @State private var selection: Tool?
    @ObservedObject private var tools = ToolVisibility.shared

    // Модели живут на уровне окна, чтобы процессы (ping и т.п.)
    // не прерывались при переключении инструментов.
    @StateObject private var overview = OverviewModel()
    #if os(macOS)
    @StateObject private var wifi = WiFiModel()
    @StateObject private var heatmap = HeatmapModel()
    @StateObject private var interference = InterferenceModel()
    #endif
    @ObservedObject private var updates = Updates.shared
    @StateObject private var lan = LANModel.shared
    @StateObject private var ping = PingModel()
    @StateObject private var trace = TracerouteModel()
    @StateObject private var mtr = MTRModel()
    @StateObject private var snmp = SnmpModel()
    @StateObject private var ports = PortScanModel()
    @StateObject private var security = SecurityModel()
    @StateObject private var dns = DNSModel()
    @StateObject private var whois = WhoisModel()
    @StateObject private var http = HTTPModel()
    @StateObject private var mail = MailModel()
    @StateObject private var ipcalc = IPCalcModel()
    @StateObject private var wol = WOLModel()
    @StateObject private var backup = BackupModel()
    @StateObject private var converters = ConvertersModel()
    @StateObject private var discovery = DiscoveryModel()
    @StateObject private var speedtest = SpeedTestModel()
    @StateObject private var lanspeed = LanSpeedModel()
    @StateObject private var dhcp = DhcpModel()
    @StateObject private var internet = InetModel()
    @StateObject private var certs = CertsModel.shared
    @StateObject private var monitor = MonitorModel.shared
    @StateObject private var dnsbl = DNSBLModel()
    @StateObject private var propagation = PropagationModel()
    @StateObject private var netmap = NetMapModel()
    @StateObject private var zone = ZoneModel()

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(Tool.sections, id: \.self) { section in
                    // Скрытый инструмент, открытый из меню устройства, виден в списке, пока выбран.
                    let list = Tool.allCases.filter { $0.section == section && (tools.isVisible($0) || $0 == selection) }
                    if !list.isEmpty {
                        Section(section) {
                            ForEach(list) { tool in
                                Label(tool.title, systemImage: tool.icon).tag(tool)
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    Divider()
                    if let v = updates.available {
                        Button { updates.open() } label: {
                            Label { Text("Доступна версия \(v)") } icon: { Image(systemName: "arrow.down.circle.fill").foregroundStyle(.green) }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 18)
                        .padding(.top, 10)
                        .help("Открыть страницу выпуска на GitHub")
                    }
                    Button { tools.showSettings = true } label: {
                        Label { Text("Настройки") } icon: { Image(systemName: "gearshape").foregroundStyle(Color.accentColor) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .help("Какие инструменты показывать в меню")
                }
                .background(.bar)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            DetailStack {
            detail(for: selection ?? .overview)
                .navigationTitle((selection ?? .overview).title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
            }
        }
        .onAppear {
            selection = Tool(rawValue: lastTool).flatMap { tools.isVisible($0) ? $0 : nil } ?? tools.first
            #if os(macOS)
            NSApp.setActivationPolicy(.regular)
            StatusBar.shared.openWindow = { openWindow(id: Background.windowID) }
            #endif
        }
        .sheet(isPresented: $tools.showSettings, onDismiss: {
            if selection.map({ !tools.isVisible($0) }) ?? true { selection = tools.first }
        }) { ToolSettingsSheet() }
        #if os(macOS)
        // Без окна остаётся только значок в строке меню.
        .onDisappear { if Background.enabled { NSApp.setActivationPolicy(.accessory) } }
        #endif
        .onChange(of: selection) { if let s = selection { lastTool = s.rawValue } }
        .onReceive(ToolRouter.shared.$request.compactMap { $0 }) { handle($0) }
        .onReceive(ToolRouter.shared.$show.compactMap { $0 }) { t in
            // Отдельным шагом: при открытии окна onAppear выбирает последний инструмент.
            DispatchQueue.main.async { selection = t; ToolRouter.shared.show = nil }
        }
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
        case .snmp:
            snmp.stop()
            snmp.host = r.host
            selection = .snmp
            snmp.start()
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
        #if os(macOS)
        case .wifi: WiFiView(model: wifi)
        case .heatmap: HeatmapView(model: heatmap)
        case .interference: InterferenceView(model: interference)
        case .configs: ConfigView()
        #else
        case .wifi, .heatmap, .interference, .configs: EmptyView()
        #endif
        case .lan: LANView(model: lan)
        case .ping: PingView(model: ping)
        case .traceroute: TracerouteView(model: trace)
        case .mtr: MTRView(model: mtr)
        case .snmp: SnmpView(model: snmp)
        case .portscan: PortScanView(model: ports)
        case .security: SecurityView(model: security)
        case .dns: DNSView(model: dns)
        case .whois: WhoisView(model: whois)
        case .http: HTTPView(model: http)
        case .mail: MailView(model: mail)
        case .ipcalc: IPCalcView(model: ipcalc)
        case .knowledge: KnowledgeView()
        case .wol: WOLView(model: wol)
        case .backup: BackupView(model: backup, lan: lan, wol: wol)
        case .converters: ConvertersView(model: converters)
        case .discovery: DiscoveryView(model: discovery)
        case .speedtest: SpeedTestView(model: speedtest)
        case .lanspeed: LanSpeedView(model: lanspeed)
        case .dhcp: DhcpView(model: dhcp)
        case .internet: InetView(model: internet)
        case .certs: CertsView(model: certs)
        case .monitor: MonitorView(model: monitor)
        case .dnsbl: DNSBLView(model: dnsbl)
        case .propagation: PropagationView(model: propagation)
        case .netmap: NetMapView(model: netmap, lan: lan)
        case .zone: ZoneView(model: zone)
        }
    }
}
