#if os(macOS)
import SwiftUI
import Charts
import CoreWLAN
import CoreLocation
import AppKit

// MARK: - Данные

struct WiFiNetwork: Identifiable, Hashable {
    let id: String
    let ssid: String
    let bssid: String
    let rssi: Int
    let noise: Int
    let channel: Int
    let band: String       // "2.4 ГГц" / "5 ГГц" / "6 ГГц"
    let width: Int         // МГц
    let security: String
    let isCurrent: Bool

    var snr: Int { rssi - noise }
}

struct WiFiCurrent {
    var interfaceName = "—"
    var mac = "—"
    var powerOn = false
    var ssid: String?
    var bssid: String?
    var rssi = 0
    var noise = 0
    var txRate = 0.0
    var txPower = 0
    var channel = 0
    var band = "—"
    var width = 0
    var phy = "—"
    var security = "—"
    var country = "—"

    var connected: Bool { channel > 0 }
}

struct SignalSample: Identifiable {
    let id = UUID()
    let t: Date
    let rssi: Int
    let noise: Int
}

enum WiFiFormat {
    static func band(_ b: CWChannelBand?) -> String {
        switch b {
        case .band2GHz: "2.4 ГГц"
        case .band5GHz: "5 ГГц"
        case .band6GHz: "6 ГГц"
        default: "?"
        }
    }

    static func width(_ w: CWChannelWidth?) -> Int {
        switch w {
        case .width20MHz: 20
        case .width40MHz: 40
        case .width80MHz: 80
        case .width160MHz: 160
        default: 20
        }
    }

    static func phy(_ m: CWPHYMode) -> String {
        switch m {
        case .mode11a: "802.11a"
        case .mode11b: "802.11b"
        case .mode11g: "802.11g"
        case .mode11n: "802.11n (Wi-Fi 4)"
        case .mode11ac: "802.11ac (Wi-Fi 5)"
        case .mode11ax: "802.11ax (Wi-Fi 6/6E)"
        default: "другой (\(m.rawValue))"
        }
    }

    static func security(_ s: CWSecurity) -> String {
        switch s {
        case .none: "Открытая"
        case .WEP: "WEP"
        case .wpaPersonal, .wpaPersonalMixed: "WPA Personal"
        case .wpa2Personal: "WPA2 Personal"
        case .personal: "WPA/WPA2 Personal"
        case .dynamicWEP: "Dynamic WEP"
        case .wpaEnterprise, .wpaEnterpriseMixed: "WPA Enterprise"
        case .wpa2Enterprise: "WPA2 Enterprise"
        case .enterprise: "WPA/WPA2 Enterprise"
        case .wpa3Personal: "WPA3 Personal"
        case .wpa3Enterprise: "WPA3 Enterprise"
        case .wpa3Transition: "WPA2/WPA3 Personal"
        default: "Другое"
        }
    }

    static func security(of n: CWNetwork) -> String {
        let order: [CWSecurity] = [.wpa3Enterprise, .wpa3Personal, .wpa3Transition, .wpa2Enterprise,
                                   .wpa2Personal, .enterprise, .personal, .wpaEnterprise, .wpaPersonal,
                                   .dynamicWEP, .WEP]
        for s in order where n.supportsSecurity(s) {
            if s == .wpa3Personal && n.supportsSecurity(.wpa2Personal) { return "WPA2/WPA3 Personal" }
            return security(s)
        }
        return n.supportsSecurity(.none) ? "Открытая" : "?"
    }

    static func quality(_ rssi: Int) -> (String, Color) {
        switch rssi {
        case let r where r >= -50: ("Отличный", .green)
        case let r where r >= -60: ("Хороший", .green)
        case let r where r >= -70: ("Средний", .yellow)
        case let r where r >= -80: ("Слабый", .orange)
        default: ("Очень слабый", .red)
        }
    }
}

// MARK: - Разрешение геолокации (нужно macOS для получения SSID/BSSID)

final class LocationAuthorizer: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var status: CLAuthorizationStatus
    private let manager = CLLocationManager()

    override init() {
        status = manager.authorizationStatus
        super.init()
        manager.delegate = self
    }

    var authorized: Bool { status == .authorizedAlways || status == .authorized }

    func request() {
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        DispatchQueue.main.async { self.status = s }
        if s == .authorizedAlways || s == .authorized { manager.stopUpdatingLocation() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        manager.stopUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Модель

@MainActor
final class WiFiModel: ObservableObject {
    @Published var current = WiFiCurrent()
    @Published var networks: [WiFiNetwork] = []
    @Published var samples: [SignalSample] = []
    @Published var scanning = false
    @Published var scanError: String?
    @Published var lastScan: Date?
    @Published var monitoring = false
    @Published var sortOrder = [KeyPathComparator(\WiFiNetwork.rssi, order: .reverse)]

    let location = LocationAuthorizer()
    private var monitorTask: Task<Void, Never>?

    private var iface: CWInterface? { CWWiFiClient.shared().interface() }

    func readCurrent() {
        guard let i = iface else {
            current = WiFiCurrent()
            return
        }
        var c = WiFiCurrent()
        c.interfaceName = i.interfaceName ?? "—"
        c.mac = i.hardwareAddress() ?? "—"
        c.powerOn = i.powerOn()
        c.ssid = i.ssid()
        c.bssid = i.bssid()
        c.rssi = i.rssiValue()
        c.noise = i.noiseMeasurement()
        c.txRate = i.transmitRate()
        c.txPower = i.transmitPower()
        if let ch = i.wlanChannel() {
            c.channel = ch.channelNumber
            c.band = WiFiFormat.band(ch.channelBand)
            c.width = WiFiFormat.width(ch.channelWidth)
        }
        c.phy = WiFiFormat.phy(i.activePHYMode())
        c.security = WiFiFormat.security(i.security())
        c.country = i.countryCode() ?? "—"
        current = c
    }

    func startMonitoring() {
        guard monitorTask == nil else { return }
        monitoring = true
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.readCurrent()
                if self.current.connected {
                    self.samples.append(SignalSample(t: Date(), rssi: self.current.rssi, noise: self.current.noise))
                    if self.samples.count > 180 { self.samples.removeFirst(self.samples.count - 180) }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stopMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
        monitoring = false
    }

    func scan() {
        guard !scanning else { return }
        scanning = true
        scanError = nil
        let currentBSSID = current.bssid
        let currentChannel = current.channel
        let currentSSID = current.ssid
        Task.detached(priority: .userInitiated) {
            var result: [WiFiNetwork] = []
            var err: String?
            if let i = CWWiFiClient.shared().interface() {
                do {
                    let set = try i.scanForNetworks(withSSID: nil)
                    for n in set {
                        let ch = n.wlanChannel
                        let bssid = n.bssid ?? "скрыт"
                        let ssid = n.ssid ?? "<скрытая сеть>"
                        let channel = ch?.channelNumber ?? 0
                        let isCur = (currentBSSID != nil && n.bssid == currentBSSID)
                            || (currentBSSID == nil && n.ssid != nil && n.ssid == currentSSID && channel == currentChannel)
                        result.append(WiFiNetwork(
                            id: "\(bssid)-\(ssid)-\(channel)",
                            ssid: ssid,
                            bssid: bssid,
                            rssi: n.rssiValue,
                            noise: n.noiseMeasurement,
                            channel: channel,
                            band: WiFiFormat.band(ch?.channelBand),
                            width: WiFiFormat.width(ch?.channelWidth),
                            security: WiFiFormat.security(of: n),
                            isCurrent: isCur))
                    }
                } catch {
                    err = error.localizedDescription
                }
            } else {
                err = "Wi-Fi интерфейс не найден"
            }
            let final = result
            let finalErr = err
            await MainActor.run {
                self.networks = final.sorted(using: self.sortOrder)
                self.scanError = finalErr
                self.lastScan = Date()
                self.scanning = false
            }
        }
    }

    func resort() { networks.sort(using: sortOrder) }

    func networks(in band: String) -> [WiFiNetwork] {
        networks.filter { $0.band == band && $0.channel > 0 }
    }

    /// Рекомендация канала: суммарная «загрузка» с учётом перекрытия и силы сигнала.
    func recommendation(for band: String) -> (channel: Int, score: Double)? {
        let candidates: [Int]
        switch band {
        case "2.4 ГГц": candidates = [1, 6, 11]
        case "5 ГГц": candidates = [36, 40, 44, 48, 149, 153, 157, 161, 165]
        default: return nil
        }
        let nets = networks(in: band).filter { !$0.isCurrent }
        func span(_ n: WiFiNetwork) -> Double { Double(n.width) / 10.0 + (band == "2.4 ГГц" ? 0.5 : 0) }
        let scored = candidates.map { cand -> (Int, Double) in
            let s = nets.reduce(0.0) { acc, n in
                let d = abs(Double(n.channel - cand))
                let reach = span(n) + 2
                guard d < reach else { return acc }
                return acc + Double(max(0, n.rssi + 100)) * (1 - d / reach)
            }
            return (cand, s)
        }
        return scored.min { $0.1 < $1.1 }.map { (channel: $0.0, score: $0.1) }
    }
}

// MARK: - UI

struct WiFiView: View {
    @ObservedObject var model: WiFiModel
    @ObservedObject private var location: LocationAuthorizer
    @State private var tab = 0

    init(model: WiFiModel) {
        self.model = model
        self.location = model.location
    }

    var body: some View {
        ToolPage(tool: .wifi, subtitle: "Текущее подключение, окружающие сети и загрузка каналов", report: { model.report }) {
            if !location.authorized {
                HStack {
                    Image(systemName: "location.slash").foregroundStyle(.orange)
                    Text("macOS скрывает имена сетей (SSID/BSSID) без доступа к геолокации.")
                    Spacer()
                    Button("Запросить доступ") { location.request() }
                    Button("Настройки…") { LocationAuthorizer.openSettings() }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
            }

            Picker("", selection: $tab) {
                Text("Подключение").tag(0)
                Text("Сети (\(model.networks.count))").tag(1)
                Text("Каналы").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 420)

            switch tab {
            case 0: connectionTab
            case 1: networksTab
            default: channelsTab
            }
        }
        .onAppear {
            model.startMonitoring()
            if model.networks.isEmpty { model.scan() }
        }
        .onDisappear { model.stopMonitoring() }
    }

    // MARK: Подключение

    private var connectionTab: some View {
        let c = model.current
        let q = WiFiFormat.quality(c.rssi)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !c.powerOn {
                    Label("Wi-Fi выключен", systemImage: "wifi.slash").font(.title3)
                } else if !c.connected {
                    Label("Нет подключения к сети", systemImage: "wifi.exclamationmark").font(.title3)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                    StatCard(title: "Сеть (SSID)", value: c.ssid ?? (c.connected ? "скрыто" : "—"), icon: "wifi")
                    StatCard(title: "Сигнал (RSSI)", value: c.connected ? "\(c.rssi) dBm" : "—", color: q.1, icon: "antenna.radiowaves.left.and.right")
                    StatCard(title: "Шум", value: c.connected ? "\(c.noise) dBm" : "—", icon: "waveform")
                    StatCard(title: "SNR", value: c.connected ? "\(c.rssi - c.noise) dB" : "—", color: snrColor(c.rssi - c.noise), icon: "chart.bar")
                    StatCard(title: "Качество", value: c.connected ? q.0 : "—", color: q.1, icon: "checkmark.seal")
                    StatCard(title: "Канал", value: c.connected ? "\(c.channel) · \(c.band) · \(c.width) МГц" : "—", icon: "dot.radiowaves.left.and.right")
                    StatCard(title: "Скорость", value: c.connected ? "\(Int(c.txRate)) Мбит/с" : "—", icon: "speedometer")
                    StatCard(title: "Безопасность", value: c.connected ? c.security : "—", icon: "lock")
                }

                Card(title: "Уровень сигнала (последние 3 мин)") {
                    if model.samples.isEmpty {
                        Text("Нет данных").foregroundStyle(.secondary).frame(height: 180)
                    } else {
                        Chart {
                            ForEach(model.samples) { s in
                                LineMark(x: .value("Время", s.t), y: .value("dBm", s.rssi), series: .value("Тип", "RSSI"))
                                    .foregroundStyle(by: .value("Тип", "Сигнал"))
                                    .interpolationMethod(.monotone)
                                LineMark(x: .value("Время", s.t), y: .value("dBm", s.noise), series: .value("Тип", "Noise"))
                                    .foregroundStyle(by: .value("Тип", "Шум"))
                            }
                            RuleMark(y: .value("Порог", -70))
                                .foregroundStyle(.orange.opacity(0.5))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        }
                        .chartForegroundStyleScale(["Сигнал": Color.accentColor, "Шум": Color.gray])
                        .chartYScale(domain: -100 ... -20)
                        .frame(height: 200)
                    }
                }

                Card(title: "Детали") {
                    KVRow(key: "BSSID", value: c.bssid ?? "—")
                    KVRow(key: "Производитель точки", value: c.bssid.map(OUI.describe) ?? "", mono: false)
                    KVRow(key: "Стандарт", value: c.phy)
                    KVRow(key: "Мощность передачи", value: "\(c.txPower) мВт")
                    KVRow(key: "Код страны", value: c.country)
                    KVRow(key: "Интерфейс", value: c.interfaceName)
                    KVRow(key: "MAC адаптера", value: c.mac)
                }
            }
        }
    }

    private func snrColor(_ snr: Int) -> Color {
        snr >= 40 ? .green : snr >= 25 ? .green : snr >= 15 ? .orange : .red
    }

    // MARK: Сети

    private var networksTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            scanBar
            Table(model.networks, sortOrder: $model.sortOrder) {
                TableColumn("SSID", value: \.ssid) { n in
                    HStack(spacing: 4) {
                        if n.isCurrent { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                        Text(n.ssid).fontWeight(n.isCurrent ? .semibold : .regular)
                    }
                }
                .width(min: 140, ideal: 200)
                TableColumn("BSSID", value: \.bssid) { n in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(n.bssid).font(.system(.body, design: .monospaced))
                        let vendor = OUI.describe(n.bssid)
                        if !vendor.isEmpty {
                            Text(vendor).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .width(min: 120, ideal: 150)
                TableColumn("Сигнал", value: \.rssi) { n in
                    SignalBar(rssi: n.rssi)
                }
                .width(min: 110, ideal: 130)
                TableColumn("SNR", value: \.snr) { n in Text("\(n.snr) dB") }
                    .width(60)
                TableColumn("Канал", value: \.channel) { n in Text("\(n.channel)") }
                    .width(55)
                TableColumn("Диапазон", value: \.band)
                    .width(70)
                TableColumn("Ширина", value: \.width) { n in Text("\(n.width) МГц") }
                    .width(70)
                TableColumn("Безопасность", value: \.security) { n in
                    Text(n.security)
                        .foregroundStyle(n.security == "Открытая" || n.security == "WEP" ? .red : .primary)
                }
                .width(min: 120, ideal: 150)
            }
            .onChange(of: model.sortOrder) { model.resort() }
        }
    }

    private var scanBar: some View {
        HStack {
            Button {
                model.scan()
            } label: {
                Label("Сканировать", systemImage: "arrow.clockwise")
            }
            .disabled(model.scanning)
            if model.scanning {
                ProgressView().controlSize(.small)
                Text("Сканирование…").foregroundStyle(.secondary)
            } else if let d = model.lastScan {
                Text("Обновлено \(d.formatted(date: .omitted, time: .standard))").foregroundStyle(.secondary)
            }
            if let e = model.scanError {
                Text(e).foregroundStyle(.red)
            }
            Spacer()
            let b24 = model.networks(in: "2.4 ГГц").count
            let b5 = model.networks(in: "5 ГГц").count
            let b6 = model.networks(in: "6 ГГц").count
            Text("2.4 ГГц: \(b24)  ·  5 ГГц: \(b5)  ·  6 ГГц: \(b6)").foregroundStyle(.secondary)
        }
    }

    // MARK: Каналы

    private var channelsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                scanBar
                ChannelChartCard(model: model, band: "2.4 ГГц", domain: -1 ... 15, ticks: Array(1...14))
                ChannelChartCard(model: model, band: "5 ГГц", domain: 28 ... 180,
                                 ticks: [36, 44, 52, 60, 100, 108, 116, 124, 132, 140, 149, 157, 165, 173])
                if !model.networks(in: "6 ГГц").isEmpty {
                    ChannelChartCard(model: model, band: "6 ГГц", domain: -5 ... 240,
                                     ticks: Array(stride(from: 1, through: 233, by: 16)))
                }
            }
        }
    }
}

private struct SignalBar: View {
    let rssi: Int
    var body: some View {
        let q = WiFiFormat.quality(rssi)
        let frac = min(1, max(0, Double(rssi + 100) / 70))
        HStack(spacing: 6) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.2))
                    Capsule().fill(q.1).frame(width: g.size.width * frac)
                }
            }
            .frame(width: 50, height: 6)
            Text("\(rssi)").font(.system(.body, design: .monospaced))
        }
    }
}

private struct CurvePoint: Identifiable {
    let id = UUID()
    let key: String
    let ssid: String
    let x: Double
    let y: Double
}

private struct ChannelChartCard: View {
    @ObservedObject var model: WiFiModel
    let band: String
    let domain: ClosedRange<Double>
    let ticks: [Int]

    var body: some View {
        let nets = model.networks(in: band)
        let points = nets.flatMap { n -> [CurvePoint] in
            let c = Double(n.channel)
            let span = Double(n.width) / 10.0  // 5 МГц на номер канала → ±ширина/2
            let key = n.id
            return [
                CurvePoint(key: key, ssid: n.ssid, x: c - span, y: -100),
                CurvePoint(key: key, ssid: n.ssid, x: c - span * 0.55, y: Double(n.rssi)),
                CurvePoint(key: key, ssid: n.ssid, x: c + span * 0.55, y: Double(n.rssi)),
                CurvePoint(key: key, ssid: n.ssid, x: c + span, y: -100),
            ]
        }
        Card {
            HStack {
                Text("Каналы \(band)").font(.headline)
                Text("\(nets.count) сетей").foregroundStyle(.secondary)
                Spacer()
                if let rec = model.recommendation(for: band) {
                    Label("Рекомендуемый канал: \(rec.channel)", systemImage: "lightbulb")
                        .foregroundStyle(.green)
                }
            }
            if nets.isEmpty {
                Text("Сети не найдены").foregroundStyle(.secondary).frame(height: 60)
            } else {
                Chart {
                    ForEach(points) { p in
                        AreaMark(x: .value("Канал", p.x), yStart: .value("dBm", -100), yEnd: .value("dBm", p.y),
                                 series: .value("Сеть", p.key))
                            .foregroundStyle(by: .value("Сеть", p.key))
                            .opacity(0.18)
                        LineMark(x: .value("Канал", p.x), y: .value("dBm", p.y), series: .value("Сеть", p.key))
                            .foregroundStyle(by: .value("Сеть", p.key))
                            .lineStyle(StrokeStyle(lineWidth: 1.5))
                    }
                    ForEach(nets) { n in
                        PointMark(x: .value("Канал", Double(n.channel)), y: .value("dBm", Double(n.rssi)))
                            .opacity(0)
                            .annotation(position: .top, spacing: 2) {
                                Text(n.ssid)
                                    .font(.system(size: 9, weight: n.isCurrent ? .bold : .regular))
                                    .lineLimit(1)
                            }
                    }
                }
                .chartXScale(domain: domain)
                .chartYScale(domain: -100 ... -20)
                .chartXAxis {
                    AxisMarks(values: ticks) { v in
                        AxisGridLine()
                        AxisValueLabel()
                    }
                }
                .chartYAxisLabel("dBm")
                .chartLegend(.hidden)
                .frame(height: 240)
            }
        }
    }
}
#endif
