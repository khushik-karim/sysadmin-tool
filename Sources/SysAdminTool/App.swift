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
    case overview, wifi, heatmap, interference, lan, netmap, ipplan, discovery
    case internet, ping, traceroute, mtr, speedtest, lanspeed, monitor, snmp, dhcp, portscan, security
    case dns, whois, propagation, zone, http, certs, mail, dnsbl
    case ipcalc, wol, converters, knowledge, configs, backup

    var id: String { rawValue }

    #if os(iOS)
    /// iPhone не показывает программам соседние сети Wi-Fi и силу сигнала и не умеет запускать ssh, поэтому этих инструментов нет.
    static let allCases: [Tool] = [.overview, .lan, .netmap, .ipplan, .discovery, .internet, .ping, .traceroute, .mtr, .speedtest, .lanspeed, .monitor, .snmp, .portscan, .security,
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
        case .ipplan: "План IP-адресов"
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
        case .ipplan: "square.grid.4x3.fill"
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
        case .overview, .wifi, .heatmap, .interference, .lan, .netmap, .ipplan, .discovery: "Сеть"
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

/// Модели живут на уровне окна, чтобы процессы (ping и т.п.) не прерывались при переключении инструментов.
/// Каждая создаётся при первом открытии своего инструмента, следит за ней только его страница.
@MainActor
private final class ToolModels: ObservableObject {
    #if os(macOS)
    lazy var wifi = WiFiModel()
    lazy var heatmap = HeatmapModel()
    lazy var interference = InterferenceModel()
    #endif
    lazy var overview = OverviewModel()
    lazy var lan = LANModel.shared
    lazy var ping = PingModel()
    lazy var trace = TracerouteModel()
    lazy var mtr = MTRModel()
    lazy var snmp = SnmpModel()
    lazy var ports = PortScanModel()
    lazy var security = SecurityModel()
    lazy var dns = DNSModel()
    lazy var whois = WhoisModel()
    lazy var http = HTTPModel()
    lazy var mail = MailModel()
    lazy var ipcalc = IPCalcModel()
    lazy var wol = WOLModel()
    lazy var backup = BackupModel()
    lazy var converters = ConvertersModel()
    lazy var discovery = DiscoveryModel()
    lazy var speedtest = SpeedTestModel()
    lazy var lanspeed = LanSpeedModel()
    lazy var dhcp = DhcpModel()
    lazy var internet = InetModel()
    lazy var certs = CertsModel.shared
    lazy var monitor = MonitorModel.shared
    lazy var dnsbl = DNSBLModel()
    lazy var propagation = PropagationModel()
    lazy var netmap = NetMapModel()
    lazy var zone = ZoneModel()
}

struct ContentView: View {
    @Environment(\.openWindow) private var openWindow
    @AppStorage("lastTool") private var lastTool = Tool.overview.rawValue
    @State private var selection: Tool?
    @ObservedObject private var tools = ToolVisibility.shared

    /// Окно не следит за самими моделями: иначе каждый ответ ping перерисовывал бы и меню, и страницу.
    @StateObject private var m = ToolModels()
    @ObservedObject private var updates = Updates.shared

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(Tool.sections, id: \.self) { section in
                    // Скрытый инструмент, открытый из меню устройства, виден в списке, пока выбран.
                    let list = Tool.allCases.filter { $0.section == section && (tools.isVisible($0) || $0 == selection) }
                    if !list.isEmpty {
                        Section(section) {
                            ForEach(list) { tool in
                                Label { Text(tool.title).lineLimit(Platform.isPad ? 1 : nil).minimumScaleFactor(Platform.isPad ? 0.8 : 1) } icon: { Image(systemName: tool.icon) }.tag(tool)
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
            .navigationSplitViewColumnWidth(min: Platform.isPad ? 250 : 200, ideal: Platform.isPad ? 290 : 220, max: Platform.isPad ? 320 : 280)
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
            m.ping.stop()
            m.ping.host = r.host
            selection = .ping
            m.ping.start()
        case .mtr:
            if m.mtr.running { m.mtr.stop() }
            m.mtr.host = r.host
            selection = .mtr
            m.mtr.start()
        case .snmp:
            m.snmp.stop()
            m.snmp.host = r.host
            selection = .snmp
            m.snmp.start()
        case .portscan:
            if m.ports.running { m.ports.stop() }
            m.ports.host = r.host
            if r.port > 0 {
                m.ports.mode = .list
                m.ports.list = String(r.port)
            }
            selection = .portscan
            m.ports.start()
        case .wake:
            m.wol.mac = r.mac
            if !r.name.isEmpty { m.wol.name = r.name }
            selection = .wol
            m.wol.wake(mac: r.mac, broadcast: m.wol.broadcast, port: m.wol.port, label: r.name.isEmpty ? r.mac : r.name)
        case .monitor:
            m.monitor.newKind = .ping
            m.monitor.newAddress = r.host
            m.monitor.newComment = ""
            m.monitor.newGroup = ""
            m.monitor.add()
            selection = .monitor
        case .certs:
            m.certs.newHost = r.port > 0 && r.port != 443 ? "\(r.host):\(r.port)" : r.host
            m.certs.add()
            selection = .certs
        }
    }

    @ViewBuilder
    private func detail(for tool: Tool) -> some View {
        switch tool {
        case .overview: OverviewView(model: m.overview)
        #if os(macOS)
        case .wifi: WiFiView(model: m.wifi)
        case .heatmap: HeatmapView(model: m.heatmap)
        case .interference: InterferenceView(model: m.interference)
        case .configs: ConfigView()
        #else
        case .wifi, .heatmap, .interference, .configs: EmptyView()
        #endif
        case .lan: LANView(model: m.lan)
        case .ping: PingView(model: m.ping)
        case .traceroute: TracerouteView(model: m.trace)
        case .mtr: MTRView(model: m.mtr)
        case .snmp: SnmpView(model: m.snmp)
        case .portscan: PortScanView(model: m.ports)
        case .security: SecurityView(model: m.security)
        case .dns: DNSView(model: m.dns)
        case .whois: WhoisView(model: m.whois)
        case .http: HTTPView(model: m.http)
        case .mail: MailView(model: m.mail)
        case .ipcalc: IPCalcView(model: m.ipcalc)
        case .knowledge: KnowledgeView()
        case .wol: WOLView(model: m.wol)
        case .backup: BackupView(model: m.backup, lan: m.lan, wol: m.wol)
        case .converters: ConvertersView(model: m.converters)
        case .discovery: DiscoveryView(model: m.discovery)
        case .speedtest: SpeedTestView(model: m.speedtest)
        case .lanspeed: LanSpeedView(model: m.lanspeed)
        case .dhcp: DhcpView(model: m.dhcp)
        case .internet: InetView(model: m.internet)
        case .certs: CertsView(model: m.certs)
        case .monitor: MonitorView(model: m.monitor)
        case .dnsbl: DNSBLView(model: m.dnsbl)
        case .propagation: PropagationView(model: m.propagation)
        case .netmap: NetMapView(model: m.netmap, lan: m.lan)
        case .ipplan: IPPlanView(lan: m.lan)
        case .zone: ZoneView(model: m.zone)
        }
    }
}
