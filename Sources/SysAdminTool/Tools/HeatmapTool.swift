#if os(macOS)
import SwiftUI
import AppKit
import CoreWLAN
import UniformTypeIdentifiers

// Тепловая карта Wi-Fi: план помещения (картинка или сетка), точки замера
// и интерполяция между ними. Координаты точек — доли ширины и высоты плана (0…1).

// MARK: - Данные

struct HeatPoint: Codable, Identifiable, Hashable {
    var id = UUID()
    var x: Double
    var y: Double
    var rssi: Int
    var noise: Int?
    var pingMs: Double?
    var loss: Double?
    var ssid: String?
    var bssid: String?
    var channel: Int
    var date = Date()

    var snr: Int? { noise.flatMap { $0 < 0 ? rssi - $0 : nil } }
}

enum HeatMetric: String, CaseIterable, Identifiable {
    case rssi, snr, ping
    var id: String { rawValue }

    var title: String {
        switch self {
        case .rssi: "Сигнал"
        case .snr: "SNR"
        case .ping: "Задержка"
        }
    }

    func value(_ p: HeatPoint) -> Double? {
        switch self {
        case .rssi: Double(p.rssi)
        case .snr: p.snr.map(Double.init)
        case .ping: p.pingMs
        }
    }

    /// 0 — плохо (красный), 1 — хорошо (зелёный).
    func quality(_ v: Double) -> Double {
        let t: Double
        switch self {
        case .rssi: t = (v + 90) / 60            // −90 … −30 dBm
        case .snr: t = (v - 5) / 40              // 5 … 45 dB
        case .ping: t = 1 - (v - 2) / 98         // 2 … 100 мс
        }
        return min(1, max(0, t))
    }

    func label(_ v: Double) -> String {
        switch self {
        case .rssi: "\(Int(v.rounded()))"
        case .snr: "\(Int(v.rounded()))"
        case .ping: v < 10 ? v.fmt(1) : "\(Int(v.rounded()))"
        }
    }

    var unit: String {
        switch self {
        case .rssi: "dBm"
        case .snr: "dB"
        case .ping: "мс"
        }
    }

    /// Подписи шкалы слева направо (от плохого к хорошему).
    var legend: (String, String) {
        switch self {
        case .rssi: ("−90 dBm", "−30 dBm")
        case .snr: ("5 dB", "45 dB")
        case .ping: ("100 мс", "2 мс")
        }
    }
}

enum HeatColors {
    /// Красный → оранжевый → жёлтый → зелёный.
    static func rgb(_ t: Double) -> (Double, Double, Double) {
        let stops: [(Double, (Double, Double, Double))] = [
            (0.0, (0.86, 0.15, 0.15)),
            (0.35, (0.96, 0.55, 0.10)),
            (0.6, (0.95, 0.85, 0.15)),
            (1.0, (0.20, 0.78, 0.35)),
        ]
        for i in 1..<stops.count where t <= stops[i].0 {
            let (a, ca) = stops[i - 1], (b, cb) = stops[i]
            let k = (t - a) / (b - a)
            return (ca.0 + (cb.0 - ca.0) * k, ca.1 + (cb.1 - ca.1) * k, ca.2 + (cb.2 - ca.2) * k)
        }
        return stops.last!.1
    }

    static func color(_ t: Double) -> Color {
        let c = rgb(t)
        return Color(red: c.0, green: c.1, blue: c.2)
    }

    /// Интерполяция обратно взвешенными расстояниями. За пределами ~40 % плана
    /// от ближайшей точки карта становится прозрачной: там данных нет.
    static func render(points: [HeatPoint], metric: HeatMetric, aspect: Double) -> CGImage? {
        let pts = points.compactMap { p in metric.value(p).map { (p.x, p.y, metric.quality($0)) } }
        guard !pts.isEmpty else { return nil }
        let w = 160, h = max(20, Int(160 / max(0.2, aspect)))
        let inner = 0.22, outer = 0.38   // полная заливка / граница затухания
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for j in 0..<h {
            let y = (Double(j) + 0.5) / Double(h)
            for i in 0..<w {
                let x = (Double(i) + 0.5) / Double(w)
                var num = 0.0, den = 0.0, nearest = Double.infinity
                var exact: Double?
                for (px0, py0, q) in pts {
                    // расстояние в пропорциях плана
                    let dx = (x - px0) * aspect, dy = y - py0
                    let d2 = dx * dx + dy * dy
                    nearest = min(nearest, d2)
                    if d2 < 1e-9 { exact = q; break }
                    let wgt = 1 / (d2 * d2.squareRoot())   // степень 3: точки влияют локальнее
                    num += wgt * q; den += wgt
                }
                let q = exact ?? num / den
                let d = nearest.squareRoot() / max(1, aspect)
                let alpha = d < inner ? 1 : max(0, 1 - (d - inner) / (outer - inner))
                let (r, g, b) = rgb(q)
                let a = 0.62 * alpha
                let o = (j * w + i) * 4
                px[o] = UInt8(r * a * 255); px[o + 1] = UInt8(g * a * 255)
                px[o + 2] = UInt8(b * a * 255); px[o + 3] = UInt8(a * 255)
            }
        }
        let data = Data(px) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

// MARK: - Модель

@MainActor
final class HeatmapModel: ObservableObject {
    @Published var points: [HeatPoint] = [] { didSet { Store.save("heatmap.points", points); rerender() } }
    @Published var metric: HeatMetric = .rssi { didSet { rerender() } }
    @Published var plan: NSImage?
    @Published var showLabels = true
    @Published var measuring: CGPoint?
    @Published var status: String?
    @Published private(set) var overlay: CGImage?
    @Published var live = WiFiCurrent()

    let location = LocationAuthorizer()
    private var liveTask: Task<Void, Never>?

    init() {
        points = Store.load("heatmap.points", as: [HeatPoint].self) ?? []
        if let url = Self.planURL, FileManager.default.fileExists(atPath: url.path) { plan = NSImage(contentsOf: url) }
        rerender()
    }

    /// Пропорции плана (ширина / высота): по картинке, иначе 4:3.
    var aspect: Double {
        guard let s = plan?.size, s.width > 0, s.height > 0 else { return 4.0 / 3.0 }
        return s.width / s.height
    }

    private static var planURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("SysAdmin Tool", isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("heatmap-plan.png")
    }

    func rerender() { overlay = HeatColors.render(points: points, metric: metric, aspect: aspect) }

    func loadPlan() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .pdf]
        panel.message = "План помещения: картинка или PDF"
        guard panel.runModal() == .OK, let url = panel.url, let img = NSImage(contentsOf: url) else { return }
        if !points.isEmpty {
            let a = NSAlert()
            a.messageText = "Удалить точки замеров?"
            a.informativeText = "Точки привязаны к старому плану и на новом окажутся не на своих местах."
            a.addButton(withTitle: "Удалить точки")
            a.addButton(withTitle: "Оставить")
            if a.runModal() == .alertFirstButtonReturn { points = [] }
        }
        // храним копию в PNG, чтобы план остался после перезапуска
        if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]), let dst = Self.planURL {
            try? png.write(to: dst)
        }
        plan = img
        rerender()
    }

    func clearPlan() {
        if let url = Self.planURL { try? FileManager.default.removeItem(at: url) }
        plan = nil
        rerender()
    }

    func startLive() {
        guard liveTask == nil else { return }
        liveTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.live = Self.readCurrent()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stopLive() { liveTask?.cancel(); liveTask = nil }

    private static func readCurrent() -> WiFiCurrent {
        var c = WiFiCurrent()
        guard let i = CWWiFiClient.shared().interface() else { return c }
        c.powerOn = i.powerOn()
        c.ssid = i.ssid(); c.bssid = i.bssid()
        c.rssi = i.rssiValue(); c.noise = i.noiseMeasurement()
        if let ch = i.wlanChannel() { c.channel = ch.channelNumber; c.band = WiFiFormat.band(ch.channelBand) }
        return c
    }

    /// Замер в точке: 5 отсчётов сигнала за 2 секунды и 4 ping до шлюза параллельно.
    func measure(at x: Double, _ y: Double) {
        guard measuring == nil else { return }
        guard Self.readCurrent().connected else {
            status = "Нет подключения к Wi-Fi: замер невозможен"
            return
        }
        measuring = CGPoint(x: x, y: y)
        status = "Замер…"
        Task {
            async let ping = Self.pingGateway()
            var rssi: [Int] = [], noise: [Int] = []
            var last = WiFiCurrent()
            for k in 0..<5 {
                last = Self.readCurrent()
                if last.connected { rssi.append(last.rssi); if last.noise < 0 { noise.append(last.noise) } }
                if k < 4 { try? await Task.sleep(for: .milliseconds(450)) }
            }
            let (pingMs, loss) = await ping
            measuring = nil
            guard !rssi.isEmpty else { status = "Связь пропала во время замера"; return }
            let avg = Int((Double(rssi.reduce(0, +)) / Double(rssi.count)).rounded())
            let n = noise.isEmpty ? nil : Int((Double(noise.reduce(0, +)) / Double(noise.count)).rounded())
            let p = HeatPoint(x: x, y: y, rssi: avg, noise: n, pingMs: pingMs, loss: loss,
                              ssid: last.ssid, bssid: last.bssid, channel: last.channel)
            points.append(p)
            status = "Точка \(points.count): \(avg) dBm" + (pingMs.map { ", ping \($0.fmt(1)) мс" } ?? "")
        }
    }

    private nonisolated static func pingGateway() async -> (Double?, Double?) {
        guard let gw = await NetInfo.defaultRoute().gateway, Validator.isIPv4(gw) else { return (nil, nil) }
        let r = await Shell.run("/sbin/ping", ["-c", "4", "-i", "0.25", "-W", "1000", "-t", "4", gw], timeout: 5)
        var avg: Double?, loss: Double?
        for line in r.output.split(separator: "\n") {
            if let r = line.range(of: "% packet loss") {
                let num = line[..<r.lowerBound].split(separator: " ").last.map(String.init) ?? ""
                loss = Double(num)
            }
            if line.contains("min/avg"), let eq = line.split(separator: "=").last {
                let parts = eq.trimmingCharacters(in: .whitespaces).split(separator: "/")
                if parts.count >= 2 { avg = Double(parts[1]) }
            }
        }
        return (avg, loss)
    }

    func remove(_ p: HeatPoint) { points.removeAll { $0.id == p.id } }
    func undo() { if !points.isEmpty { points.removeLast() } }

    /// Статистика по выбранному показателю.
    var stats: (min: Double, avg: Double, max: Double, weak: Int)? {
        let v = points.compactMap(metric.value)
        guard !v.isEmpty else { return nil }
        let weak = points.filter { $0.rssi < -70 }.count
        return (v.min()!, v.reduce(0, +) / Double(v.count), v.max()!, weak)
    }

    var report: Report {
        guard !points.isEmpty else { return Report() }
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        var r = Report("Точек замера: \(points.count)")
        let rs = points.map(\.rssi)
        let weak = points.filter { $0.rssi < -70 }.count
        let pings = points.compactMap(\.pingMs)
        r.metrics([
            RMetric("Лучший сигнал", "\(rs.max()!) dBm", signalTone(rs.max()!)),
            RMetric("Средний", "\(rs.reduce(0, +) / rs.count) dBm", signalTone(rs.reduce(0, +) / rs.count)),
            RMetric("Худший", "\(rs.min()!) dBm", signalTone(rs.min()!)),
            RMetric("Слабых точек", "\(weak)", weak > 0 ? .warn : .good, note: "сигнал < −70 dBm"),
            RMetric("Ping медиана", pings.isEmpty ? "—" : msText(pings.sorted()[pings.count / 2])),
        ])
        let w = 760.0, h = w / aspect
        let canvas = HeatmapCanvas(model: self, interactive: false).frame(width: w, height: h)
        let renderer = ImageRenderer(content: canvas)
        renderer.scale = 2
        if let img = renderer.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            r.image(png, "Карта: \(metric.title.lowercased()). \(metric.legend.0) — \(metric.legend.1).")
        }
        r.chart(RChart(title: "Сигнал по точкам", unit: "dBm", series: [RSeries(name: "", values: points.map { Double($0.rssi) }, tone: .good)],
                       xLabels: points.indices.map { "\($0 + 1)" }, bars: points.count <= 40, zero: false))
        if weak > 0 {
            r.notes([(.warn, "В \(weak) точк\(weak == 1 ? "е" : "ах") сигнал слабее −70 dBm: там возможны обрывы видео и звонков. Поможет перенос роутера ближе к центру или mesh-точка.")])
        }
        r.table(["№", ">Сигнал", ">Шум", ">SNR", ">Ping", ">Потери", ">Канал", "BSSID", "Время"], points.enumerated().map { k, p in
            [RCell("\(k + 1)"), RCell("\(p.rssi) dBm", signalTone(p.rssi)), RCell(p.noise.map { "\($0) dBm" } ?? "—"),
             RCell(p.snr.map { "\($0) dB" } ?? "—"), RCell(p.pingMs.map { "\($0.fmt(1)) мс" } ?? "—"),
             RCell(p.loss.map { "\(Int($0)) %" } ?? "—", (p.loss ?? 0) > 0 ? .warn : .plain), RCell("\(p.channel)"),
             RCell(p.bssid ?? "—", mono: true), RCell(f.string(from: p.date))]
        })
        return r
    }

    func saveImage() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ReportExporter.fileName("Тепловая карта Wi-Fi") + ".png"
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let width = 1400.0
        let view = HeatmapPrint(model: self).frame(width: width)
        let r = ImageRenderer(content: view)
        r.scale = 1
        if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
    }
}

// MARK: - UI

struct HeatmapView: View {
    @ObservedObject var model: HeatmapModel
    @ObservedObject private var location: LocationAuthorizer
    @State private var confirmClear = false

    init(model: HeatmapModel) {
        self.model = model
        self.location = model.location
    }

    var body: some View {
        ToolPage(tool: .heatmap, subtitle: "Обойдите помещение и отмечайте на плане, где стоите: покрытие сети строится по замерам",
                 report: { model.report }) {
            Bar(spacing: 8) {
                Button { model.loadPlan() } label: { Label("Загрузить план…", systemImage: "photo") }.fixedSize()
                if model.plan != nil {
                    Button { model.clearPlan() } label: { Image(systemName: "grid") }
                        .help("Убрать план и вернуть сетку")
                }
                Divider().frame(height: 18)
                Picker("", selection: $model.metric) {
                    ForEach(HeatMetric.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Toggle("Значения", isOn: $model.showLabels)
                Spacer()
                Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .help("Удалить последнюю точку").disabled(model.points.isEmpty)
                Button(role: .destructive) { confirmClear = true } label: { Image(systemName: "trash") }
                    .help("Удалить все точки").disabled(model.points.isEmpty)
                Button { model.saveImage() } label: { Label("Сохранить PNG…", systemImage: "square.and.arrow.down") }
                    .disabled(model.points.isEmpty)
            }

            if !location.authorized {
                HStack {
                    Image(systemName: "location.slash").foregroundStyle(.orange)
                    Text("Без доступа к геолокации macOS скрывает имя сети и BSSID точки доступа. Сигнал измеряется и без него.")
                    Spacer()
                    Button("Запросить доступ") { location.request() }
                }
                .font(.callout)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
            }

            Bar(spacing: 10) {
                let c = model.live
                StatCard(title: "Сейчас", value: c.connected ? "\(c.rssi) dBm" : "нет связи",
                         color: c.connected ? WiFiFormat.quality(c.rssi).1 : .secondary, icon: "wifi")
                StatCard(title: "Сеть", value: c.connected ? (c.ssid ?? "скрыто") + " · к. \(c.channel)" : "—",
                         icon: "antenna.radiowaves.left.and.right")
                StatCard(title: "Точек", value: "\(model.points.count)", icon: "mappin.and.ellipse")
                if let s = model.stats {
                    StatCard(title: "\(model.metric.title): мин / средн / макс",
                             value: "\(model.metric.label(s.min)) / \(model.metric.label(s.avg)) / \(model.metric.label(s.max)) \(model.metric.unit)",
                             icon: "chart.bar")
                    StatCard(title: "Слабый сигнал (< −70)", value: "\(s.weak)", color: s.weak > 0 ? .orange : .green,
                             icon: "exclamationmark.triangle")
                }
            }

            HeatmapCanvas(model: model, interactive: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Bar {
                HeatLegend(metric: model.metric).frame(width: 320)
                Spacer()
                Text(model.status ?? (model.points.isEmpty
                    ? "Щёлкните по плану там, где стоите: замер займёт 2–3 секунды. Правый щелчок по точке — удалить."
                    : "Щёлкните по плану, чтобы добавить точку. Правый щелчок по точке — удалить."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .onAppear { model.startLive() }
        .onDisappear { model.stopLive() }
        .confirmationDialog("Удалить все точки замеров?", isPresented: $confirmClear) {
            Button("Удалить \(model.points.count) точ.", role: .destructive) { model.points = [] }
        }
    }
}

/// План, тепловой слой и точки. В неинтерактивном виде используется для сохранения PNG.
struct HeatmapCanvas: View {
    @ObservedObject var model: HeatmapModel
    var interactive: Bool

    var body: some View {
        GeometryReader { geo in
            let a = model.aspect
            let w = min(geo.size.width, geo.size.height * a)
            let h = w / a
            let ox = (geo.size.width - w) / 2, oy = (geo.size.height - h) / 2
            ZStack(alignment: .topLeading) {
                Group {
                    if let plan = model.plan {
                        Image(nsImage: plan).resizable()
                    } else {
                        GridBackground()
                    }
                }
                .frame(width: w, height: h)

                if let overlay = model.overlay {
                    Image(decorative: overlay, scale: 1).resizable().interpolation(.high)
                        .frame(width: w, height: h)
                        .allowsHitTesting(false)
                }

                ForEach(Array(model.points.enumerated()), id: \.element.id) { k, p in
                    let v = model.metric.value(p)
                    PointMarker(color: v.map { HeatColors.color(model.metric.quality($0)) } ?? .gray,
                                text: model.showLabels ? (v.map(model.metric.label) ?? "—") : nil)
                        .position(x: p.x * w, y: p.y * h)
                        .help(Self.tooltip(p, k + 1))
                        .contextMenu {
                            if interactive { Button("Удалить точку \(k + 1)", role: .destructive) { model.remove(p) } }
                        }
                }

                if let m = model.measuring {
                    ProgressView().controlSize(.small)
                        .padding(6).background(Circle().fill(.background))
                        .position(x: m.x * w, y: m.y * h)
                }
            }
            .frame(width: w, height: h)
            .clipShape(RoundedRectangle(cornerRadius: interactive ? 8 : 0))
            .overlay(RoundedRectangle(cornerRadius: interactive ? 8 : 0).stroke(Color(nsColor: .separatorColor)))
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { loc in
                guard interactive else { return }
                model.measure(at: min(1, max(0, loc.x / w)), min(1, max(0, loc.y / h)))
            }
            .offset(x: ox, y: oy)
        }
    }
}

extension HeatmapCanvas {
    static func tooltip(_ p: HeatPoint, _ n: Int) -> String {
        var t = "Точка \(n): \(p.rssi) dBm"
        if let snr = p.snr { t += ", SNR \(snr) dB" }
        if let ms = p.pingMs { t += ", ping \(ms.fmt(1)) мс" }
        t += "\n" + (p.ssid ?? "сеть скрыта")
        if let b = p.bssid { t += " · \(b)" }
        return t + " · канал \(p.channel)"
    }
}

private struct GridBackground: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(nsColor: .textBackgroundColor)))
            let step = max(size.width, size.height) / 24
            var path = Path()
            var x = 0.0
            while x <= size.width { path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height)); x += step }
            var y = 0.0
            while y <= size.height { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y)); y += step }
            ctx.stroke(path, with: .color(.gray.opacity(0.18)), lineWidth: 1)
        }
    }
}

private struct PointMarker: View {
    let color: Color
    let text: String?

    var body: some View {
        VStack(spacing: 2) {
            Circle().fill(color).frame(width: 12, height: 12)
                .overlay(Circle().stroke(.white, lineWidth: 2))
                .shadow(color: .black.opacity(0.4), radius: 2)
            if let text {
                Text(text).font(.system(size: 10, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(Capsule().fill(.black.opacity(0.6)))
                    .foregroundStyle(.white)
            }
        }
        .offset(y: text == nil ? 0 : 8)
    }
}

struct HeatLegend: View {
    let metric: HeatMetric

    var body: some View {
        HStack(spacing: 6) {
            Text(metric.legend.0).font(.caption).foregroundStyle(.secondary)
            LinearGradient(stops: stride(from: 0.0, through: 1.0, by: 0.1).map {
                .init(color: HeatColors.color($0), location: $0)
            }, startPoint: .leading, endPoint: .trailing)
                .frame(height: 8).clipShape(Capsule())
            Text(metric.legend.1).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Картинка для сохранения: заголовок, карта и шкала.
private struct HeatmapPrint: View {
    @ObservedObject var model: HeatmapModel

    var body: some View {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU"); f.dateFormat = "d MMMM yyyy, HH:mm"
        let w = 1400.0 - 48
        return VStack(alignment: .leading, spacing: 12) {
            Text("Тепловая карта Wi-Fi — \(model.metric.title.lowercased())").font(.title2.bold())
            Text("\(f.string(from: Date())) · точек: \(model.points.count)").foregroundStyle(.secondary)
            HeatmapCanvas(model: model, interactive: false).frame(width: w, height: w / model.aspect)
            HeatLegend(metric: model.metric).frame(width: 420)
        }
        .padding(24)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, .dark)
    }
}
#endif
