import SwiftUI
import Charts
import CoreWLAN

// Помехи Wi-Fi: (1) соседние сети на том же и перекрывающихся каналах, (2) наблюдение
// за эфиром во времени — всплески шума, провалы сигнала, скачки задержки и потери до роутера.
// Обычный адаптер не видит радиоспектр, поэтому помехи не от Wi-Fi (микроволновка, Bluetooth,
// радионяни) заметны только косвенно: по росту шума и по задержке с потерями.

// MARK: - Каналы и перекрытие

enum AirKind: String { case co = "Тот же канал", adjacent = "Перекрытие" }

struct Interferer: Identifiable {
    var id: String { net.id }
    let net: WiFiNetwork
    let kind: AirKind
    let overlap: Double     // доля полосы вашей сети, которую занимает соседняя (0…1)
    let impact: Double      // 0…1
    let mine: Bool          // другая точка доступа вашей же сети (mesh, повторитель)
}

struct AirAnalysis {
    let band: String
    let channel: Int
    let width: Int
    let interferers: [Interferer]
    let score: Double
    let recommended: (channel: Int, score: Double)?

    var coCount: Int { interferers.filter { $0.kind == .co }.count }
    var adjCount: Int { interferers.filter { $0.kind == .adjacent }.count }
    var level: (String, Color) { AirMath.level(score) }
}

enum AirMath {
    /// Занятая полоса в МГц с учётом ширины канала.
    static func span(band: String, channel ch: Int, width: Int) -> ClosedRange<Double> {
        let w = Double(max(20, width))
        switch band {
        case "2.4 ГГц":
            let c = ch == 14 ? 2484.0 : 2407.0 + 5 * Double(ch)
            if width >= 40 { return ch <= 7 ? (c - 11)...(c + 31) : (c - 31)...(c + 11) }
            return (c - 11)...(c + 11)
        case "5 ГГц", "6 ГГц":
            let is6 = band == "6 ГГц"
            let f0 = is6 ? 5950.0 : 5000.0
            if width <= 20 { let c = f0 + 5 * Double(ch); return (c - 10)...(c + 10) }
            let base = is6 ? 1 : (ch <= 144 ? 36 : 149)
            let n = max(1, width / 20) * 4
            let start = base + max(0, (ch - base)) / n * n
            let lo = f0 + 5 * Double(start) - 10
            return lo...(lo + w)
        default:
            let c = 5000.0 + 5 * Double(ch)
            return (c - w / 2)...(c + w / 2)
        }
    }

    static func overlap(_ a: ClosedRange<Double>, _ b: ClosedRange<Double>) -> Double {
        max(0, min(a.upperBound, b.upperBound) - max(a.lowerBound, b.lowerBound))
    }

    /// Влияние соседней сети на канал (band, ch, width); nil — не мешает.
    static func impact(of n: WiFiNetwork, band: String, channel ch: Int, width: Int) -> (AirKind, Double, Double)? {
        guard n.band == band, n.channel > 0 else { return nil }
        let mine = span(band: band, channel: ch, width: width)
        let their = span(band: band, channel: n.channel, width: n.width)
        let ov = overlap(mine, their)
        guard ov > 0.5 else { return nil }
        let frac = min(1, ov / (mine.upperBound - mine.lowerBound))
        if n.channel == ch {
            // соседи на том же канале делят эфир: заметно уже с −90 dBm, максимум к −60
            let i = min(1, max(0, Double(n.rssi + 90) / 30))
            return i > 0 ? (.co, frac, i) : nil
        }
        let i = frac * min(1, max(0, Double(n.rssi + 85) / 25))
        return i > 0.02 ? (.adjacent, frac, i) : nil
    }

    static func score(_ nets: [WiFiNetwork], band: String, channel: Int, width: Int) -> Double {
        nets.reduce(0) { $0 + (impact(of: $1, band: band, channel: channel, width: width)?.2 ?? 0) }
    }

    static func level(_ s: Double) -> (String, Color) {
        s < 0.6 ? ("Низкие", .green) : s < 1.8 ? ("Умеренные", .yellow) : ("Высокие", .red)
    }

    static func candidates(band: String, width: Int) -> [Int] {
        switch band {
        case "2.4 ГГц": [1, 6, 11]
        case "5 ГГц":
            switch width {
            case ...20: [36, 40, 44, 48, 149, 153, 157, 161, 165]
            case ...40: [36, 44, 149, 157]
            case ...80: [36, 149]
            default: [36]
            }
        default: []
        }
    }

    static func analyze(current c: WiFiCurrent, networks: [WiFiNetwork]) -> AirAnalysis? {
        guard c.connected else { return nil }
        let others = networks.filter { !$0.isCurrent && !($0.bssid == c.bssid && c.bssid != nil) }
        let list = others.compactMap { n -> Interferer? in
            guard let (k, f, i) = impact(of: n, band: c.band, channel: c.channel, width: c.width) else { return nil }
            return Interferer(net: n, kind: k, overlap: f, impact: i, mine: c.ssid != nil && n.ssid == c.ssid)
        }.sorted { $0.impact > $1.impact }
        let total = list.reduce(0) { $0 + $1.impact }
        var rec: (Int, Double)?
        let scored = candidates(band: c.band, width: c.width).map { ($0, score(others, band: c.band, channel: $0, width: c.width)) }
        if let best = scored.min(by: { $0.1 < $1.1 }), best.0 != c.channel, best.1 < total - 0.3 { rec = best }
        return AirAnalysis(band: c.band, channel: c.channel, width: c.width, interferers: list, score: total,
                           recommended: rec.map { (channel: $0.0, score: $0.1) })
    }
}

// MARK: - Наблюдение во времени

struct AirSample: Identifiable {
    let id: Int          // секунда от начала
    let rssi: Int?
    let noise: Int?
    let ping: Double?
    let lost: Bool
    var down = false
}

struct AirEpisode: Identifiable {
    let id: Int
    var start: Int, end: Int
    var loss = 0, spikes = 0, noiseUp = 0, drops = 0, down = 0
    var maxPing: Double?
    var minRssi: Int?
    var maxNoise: Int?

    var duration: Int { end - start + 1 }
    var kinds: String {
        var k: [String] = []
        if down > 0 { k.append("нет связи \(down)") }
        if loss > 0 { k.append("потери \(loss)") }
        if spikes > 0 { k.append("скачки ping \(spikes)") }
        if noiseUp > 0 { k.append("рост шума \(noiseUp)") }
        if drops > 0 { k.append("провал сигнала \(drops)") }
        return k.joined(separator: ", ")
    }
}

struct AirWatchStats {
    var count = 0
    var lossPct: Double?
    var median: Double?
    var p95: Double?
    var jitter: Double?
    var episodes: [AirEpisode] = []
    var disturbedPct = 0.0
    var medRssi: Int?
    var medNoise: Int?
    var findings: [(String, String, Color)] = []   // иконка, текст, цвет

    static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted(); let m = s.count / 2
        return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
    }

    static func compute(_ samples: [AirSample], band: String, pingAvailable: Bool, neighbors: AirAnalysis?) -> AirWatchStats {
        var st = AirWatchStats()
        st.count = samples.count
        guard !samples.isEmpty else { return st }
        let pings = samples.compactMap(\.ping)
        if pingAvailable {
            st.lossPct = 100 * Double(samples.filter(\.lost).count) / Double(samples.count)
            st.median = median(pings)
            if !pings.isEmpty { st.p95 = pings.sorted()[min(pings.count - 1, Int(Double(pings.count) * 0.95))] }
            if pings.count > 1 { st.jitter = zip(pings, pings.dropFirst()).map { abs($1 - $0) }.reduce(0, +) / Double(pings.count - 1) }
        }
        let rssis = samples.compactMap(\.rssi), noises = samples.compactMap(\.noise)
        st.medRssi = median(rssis.map(Double.init)).map { Int($0.rounded()) }
        st.medNoise = median(noises.map(Double.init)).map { Int($0.rounded()) }
        let enough = samples.count >= 10

        // отметки по секундам
        var flagged: [(Int, Bool, Bool, Bool, Bool, Bool)] = []   // сек, потеря, скачок, шум, провал, нет связи
        for s in samples {
            let loss = s.lost
            var spike = false, noise = false, drop = false
            if enough, let p = s.ping, let m = st.median { spike = p > max(m * 3, m + 15) }
            if enough, let n = s.noise, let m = st.medNoise { noise = n > m + 6 }
            if enough, let r = s.rssi, let m = st.medRssi { drop = r < m - 8 }
            if loss || spike || noise || drop || s.down { flagged.append((s.id, loss, spike, noise, drop, s.down)) }
        }
        // склейка в эпизоды с разрывами до 2 секунд
        var eps: [AirEpisode] = []
        for f in flagged {
            if eps.isEmpty || f.0 - eps[eps.count - 1].end > 3 { eps.append(AirEpisode(id: eps.count, start: f.0, end: f.0)) }
            var e = eps.removeLast()
            e.end = f.0
            if f.1 { e.loss += 1 }; if f.2 { e.spikes += 1 }; if f.3 { e.noiseUp += 1 }; if f.4 { e.drops += 1 }; if f.5 { e.down += 1 }
            if let s = samples.first(where: { $0.id == f.0 }) {
                if let p = s.ping { e.maxPing = max(e.maxPing ?? 0, p) }
                if let r = s.rssi { e.minRssi = min(e.minRssi ?? 0, r) }
                if let n = s.noise { e.maxNoise = max(e.maxNoise ?? -200, n) }
            }
            eps.append(e)
        }
        st.episodes = eps
        st.disturbedPct = 100 * Double(eps.reduce(0) { $0 + $1.duration }) / Double(samples.count)

        // выводы
        let noise = eps.reduce(0) { $0 + $1.noiseUp }, drops = eps.reduce(0) { $0 + $1.drops }
        let down = eps.reduce(0) { $0 + $1.down }
        if !enough {
            st.findings.append(("hourglass", "Идёт сбор данных: выводы появятся через 10 секунд.", .secondary))
            return st
        }
        if eps.isEmpty && (st.lossPct ?? 0) < 1 {
            st.findings.append(("checkmark.seal", "Эфир спокойный: за время наблюдения не было всплесков шума, провалов сигнала, скачков задержки и потерь.", .green))
        }
        if down > 0 {
            st.findings.append(("wifi.slash", "Компьютер терял подключение к Wi-Fi на \(down) с: роутер перезагружался, сеть отключала устройство или связь пропадала из-за слабого сигнала.", .red))
        }
        if noise > 0 {
            st.findings.append(("waveform.path.ecg", "Уровень шума поднимался на \(noise) с. Рядом работает источник помех не из Wi-Fi: микроволновка, Bluetooth, радионяня, беспроводная камера или удлинитель HDMI/USB 3." +
                (band == "2.4 ГГц" ? " В диапазоне 2,4 ГГц так чаще всего мешает микроволновка — проверьте, совпадают ли всплески с её работой." : ""), .orange))
        }
        if drops > 0 {
            st.findings.append(("antenna.radiowaves.left.and.right.slash", "Сигнал проседал на 8 dB и больше (\(drops) с): препятствие между вами и роутером, движение людей, перемещение устройства или роутер снижал мощность.", .orange))
        }
        let quietEps = eps.filter { $0.loss + $0.spikes > 0 && $0.noiseUp == 0 && $0.drops == 0 && $0.down == 0 }
        let quiet = quietEps.reduce(0) { $0 + $1.duration }
        if quiet > 0 {
            let ql = quietEps.reduce(0) { $0 + $1.loss }, qs = quietEps.reduce(0) { $0 + $1.spikes }
            let what = ql > 0 && qs > 0 ? "Задержка подскакивала и пакеты терялись" : ql > 0 ? "Пакеты терялись" : "Задержка подскакивала"
            var t = "\(what) при ровном сигнале\(st.medNoise != nil ? " и шуме" : "") (\(quiet) с): эфир занят другими устройствами и соседними сетями, либо перегружен сам роутер."
            if let a = neighbors, a.coCount + a.adjCount > 0 { t += " Рядом \(a.coCount + a.adjCount) сет. на вашем и соседних каналах — см. список выше." }
            st.findings.append(("person.3", t, .orange))
        }
        if let l = st.lossPct, l >= 2 {
            st.findings.append(("xmark.octagon", "Потери до роутера \(l.fmt(1)) %: звонки и игры будут прерываться. Норма — меньше 1 %.", .red))
        }
        if let j = st.jitter, j > 10, let m = st.median, let p = st.p95, p - m > 10 {
            st.findings.append(("chart.line.uptrend.xyaxis", "Большой разброс задержки (джиттер \(j.fmt(1)) мс) — признак борьбы за эфир.", .orange))
        }
        return st
    }
}

/// ICMP echo до шлюза без root: датаграммный ICMP-сокет macOS.
final class GatewayPinger: @unchecked Sendable {
    private let fd: Int32
    private var dst = sockaddr_in()
    private let ident = UInt16.random(in: 1...0xFFFE)
    private var seq: UInt16 = 0

    init?(_ ip: String) {
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard fd >= 0 else { return nil }
        dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dst.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, ip, &dst.sin_addr) == 1 else { close(fd); return nil }
    }

    deinit { close(fd) }

    /// Время ответа в мс; nil — ответа нет за timeout секунд.
    func ping(timeout: Double) -> Double? {
        seq &+= 1
        let s = seq
        var p = [UInt8](repeating: 0, count: 56)
        p[0] = 8
        p[4] = UInt8(ident >> 8); p[5] = UInt8(ident & 0xFF)
        p[6] = UInt8(s >> 8); p[7] = UInt8(s & 0xFF)
        for i in 8..<p.count { p[i] = UInt8(truncatingIfNeeded: i) }
        var sum: UInt32 = 0
        for i in stride(from: 0, to: p.count, by: 2) { sum += UInt32(p[i]) << 8 | UInt32(p[i + 1]) }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        let c = ~UInt16(sum)
        p[2] = UInt8(c >> 8); p[3] = UInt8(c & 0xFF)

        let t0 = DispatchTime.now().uptimeNanoseconds
        let sent = withUnsafePointer(to: &dst) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, p, p.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard sent > 0 else { return nil }
        let deadline = t0 + UInt64(timeout * 1e9)
        var buf = [UInt8](repeating: 0, count: 1500)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= deadline { return nil }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&pfd, 1, Int32((deadline - now) / 1_000_000) + 1) <= 0 { continue }
            let n = recv(fd, &buf, buf.count, 0)
            guard n > 0 else { continue }
            let t1 = DispatchTime.now().uptimeNanoseconds
            var off = 0
            if buf[0] >> 4 == 4 { off = Int(buf[0] & 0x0F) * 4 }
            guard n >= off + 8, buf[off] == 0 else { continue }
            let id = UInt16(buf[off + 4]) << 8 | UInt16(buf[off + 5])
            let sq = UInt16(buf[off + 6]) << 8 | UInt16(buf[off + 7])
            if sq == s && id == ident { return Double(t1 - t0) / 1e6 }
        }
    }
}

// MARK: - Модель

@MainActor
final class InterferenceModel: ObservableObject {
    @Published var current = WiFiCurrent()
    @Published var networks: [WiFiNetwork] = []
    @Published var scanning = false
    @Published var scanError: String?
    @Published var lastScan: Date?

    @Published var minutes = 5
    @Published var samples: [AirSample] = []
    @Published var watching = false
    @Published var watchStart: Date?
    @Published var pingAvailable = false
    @Published var gateway: String?
    @Published var stats = AirWatchStats()

    let location = LocationAuthorizer()
    private var liveTask: Task<Void, Never>?
    private var watchTask: Task<Void, Never>?

    var analysis: AirAnalysis? { AirMath.analyze(current: current, networks: networks) }

    func appear() {
        if !watching { startLive() }
        if lastScan == nil { scan() }
    }

    func disappear() { if !watching { stopLive() } }

    private func startLive() {
        guard liveTask == nil else { return }
        liveTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.current = Self.readCurrent()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func stopLive() { liveTask?.cancel(); liveTask = nil }

    static func readCurrent() -> WiFiCurrent {
        var c = WiFiCurrent()
        guard let i = CWWiFiClient.shared().interface() else { return c }
        c.interfaceName = i.interfaceName ?? "—"
        c.powerOn = i.powerOn()
        c.ssid = i.ssid(); c.bssid = i.bssid()
        c.rssi = i.rssiValue(); c.noise = i.noiseMeasurement()
        if let ch = i.wlanChannel() {
            c.channel = ch.channelNumber
            c.band = WiFiFormat.band(ch.channelBand)
            c.width = WiFiFormat.width(ch.channelWidth)
        }
        return c
    }

    func scan() {
        guard !scanning else { return }
        scanning = true
        scanError = nil
        current = Self.readCurrent()
        let cur = current
        Task.detached(priority: .userInitiated) {
            var result: [WiFiNetwork] = []
            var err: String?
            if let i = CWWiFiClient.shared().interface() {
                do {
                    for n in try i.scanForNetworks(withSSID: nil) {
                        let ch = n.wlanChannel
                        let channel = ch?.channelNumber ?? 0
                        let bssid = n.bssid ?? "скрыт"
                        let ssid = n.ssid ?? "<скрытая сеть>"
                        let isCur = (cur.bssid != nil && n.bssid == cur.bssid)
                            || (cur.bssid == nil && n.ssid != nil && n.ssid == cur.ssid && channel == cur.channel)
                        result.append(WiFiNetwork(id: "\(bssid)-\(ssid)-\(channel)", ssid: ssid, bssid: bssid,
                                                  rssi: n.rssiValue, noise: n.noiseMeasurement, channel: channel,
                                                  band: WiFiFormat.band(ch?.channelBand), width: WiFiFormat.width(ch?.channelWidth),
                                                  security: WiFiFormat.security(of: n), isCurrent: isCur))
                    }
                } catch { err = error.localizedDescription }
            } else { err = "Wi-Fi интерфейс не найден" }
            let final = result, finalErr = err
            await MainActor.run {
                self.networks = final
                self.scanError = finalErr
                self.lastScan = Date()
                self.scanning = false
                self.restat()
            }
        }
    }

    func startWatch() {
        guard watchTask == nil else { return }
        current = Self.readCurrent()
        guard current.connected else { scanError = "Нет подключения к Wi-Fi"; return }
        stopLive()
        samples = []
        stats = AirWatchStats()
        watching = true
        watchStart = Date()
        let total = minutes * 60
        watchTask = Task { [weak self] in
            let gw = await NetInfo.defaultRoute().gateway
            let pinger = gw.flatMap { Validator.isIPv4($0) ? GatewayPinger($0) : nil }
            await MainActor.run { self?.gateway = gw; self?.pingAvailable = pinger != nil }
            let t0 = Date()
            var k = 0
            while !Task.isCancelled && k < total {
                let tick = t0.addingTimeInterval(Double(k))
                let rtt: Double? = await Task.detached { pinger?.ping(timeout: 0.9) }.value
                guard let self, !Task.isCancelled else { break }
                let c = Self.readCurrent()
                self.current = c
                self.samples.append(AirSample(id: k, rssi: c.connected ? c.rssi : nil,
                                              noise: c.connected && c.noise < 0 ? c.noise : nil,
                                              ping: rtt, lost: pinger != nil && rtt == nil, down: !c.connected))
                self.restat()
                k += 1
                let wait = tick.addingTimeInterval(1).timeIntervalSinceNow
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            }
            self?.finishWatch()
        }
    }

    func stopWatch() { watchTask?.cancel(); finishWatch() }

    private func finishWatch() {
        watchTask = nil
        watching = false
        startLive()
    }

    private func restat() {
        stats = AirWatchStats.compute(samples, band: current.band, pingAvailable: pingAvailable, neighbors: analysis)
    }

    var report: Report {
        let c = current
        guard c.connected else { return Report() }
        var r = Report("Сеть \(c.ssid ?? "скрыто") · канал \(c.channel) (\(c.band), \(c.width) МГц)")
        func tone(_ col: Color) -> RTone { col == .green ? .good : col == .red ? .bad : col == .orange ? .warn : .muted }
        var m = [
            RMetric("Сигнал", "\(c.rssi) dBm", signalTone(c.rssi)),
            RMetric("Шум", "\(c.noise) dBm"),
            RMetric("SNR", "\(c.rssi - c.noise) dB", c.rssi - c.noise >= 25 ? .good : c.rssi - c.noise >= 15 ? .warn : .bad),
        ]
        if let a = analysis {
            m.append(RMetric("Помехи от соседей", a.level.0, tone(a.level.1), note: "оценка \(a.score.fmt(2))"))
            m.append(RMetric("Соседних сетей", "\(a.coCount + a.adjCount)", note: "на канале \(a.coCount), с перекрытием \(a.adjCount)"))
        }
        r.metrics(m)
        if let a = analysis {
            r.heading("Соседние сети, которые мешают")
            if let rec = a.recommended {
                r.notes([(.warn, "Свободнее канал \(rec.channel): оценка помех \(rec.score.fmt(2)) против \(a.score.fmt(2)) сейчас.")])
            } else {
                r.notes([(.good, "Текущий канал — один из лучших в этом диапазоне.")])
            }
            if !a.interferers.isEmpty {
                r.chart(RChart(title: "Влияние соседних сетей", unit: "%",
                               series: [RSeries(name: "", values: a.interferers.map { ($0.impact * 100).rounded() }, tone: .warn)],
                               xLabels: a.interferers.map { String(($0.net.ssid.isEmpty ? "скрытая" : $0.net.ssid).prefix(12)) }, bars: true))
                r.table(["Сеть", "BSSID", ">Канал", ">Ширина", ">Сигнал", "Тип", ">Влияние"], a.interferers.map { i in
                    [RCell((i.net.ssid.isEmpty ? "(скрытая)" : i.net.ssid) + (i.mine ? " (ваша)" : ""), i.mine ? .accent : .plain),
                     RCell(i.net.bssid, mono: true), RCell("\(i.net.channel)"), RCell("\(i.net.width) МГц"),
                     RCell("\(i.net.rssi) dBm", signalTone(i.net.rssi)), RCell(i.kind.rawValue),
                     RCell("\(Int((i.impact * 100).rounded())) %", i.impact >= 0.5 ? .bad : i.impact >= 0.2 ? .warn : .plain)]
                })
            }
        }
        let s = stats
        if s.count > 0 {
            r.heading("Наблюдение за эфиром", "\(Self.clock(s.count)) · каждую секунду")
            r.metrics([
                RMetric("Потери", s.lossPct.map { "\($0.fmt(1)) %" } ?? "—", lossTone(s.lossPct ?? 0)),
                RMetric("Ping медиана", msText(s.median), latencyTone(s.median), note: "95 %: \(msText(s.p95))"),
                RMetric("Джиттер", msText(s.jitter), (s.jitter ?? 0) > 10 ? .warn : .plain),
                RMetric("Эпизодов помех", "\(s.episodes.count)", s.episodes.isEmpty ? .good : .warn, note: "\(s.disturbedPct.fmt(0)) % времени"),
            ])
            let bands = s.episodes.map { $0.start...$0.end }
            let labels = samples.map { Self.clock($0.id) }
            r.chart(RChart(title: "Ping до роутера", unit: "мс", series: [RSeries(name: "Ping", values: samples.map(\.ping))],
                           xLabels: labels, bands: bands, marks: samples.filter { $0.lost }.map(\.id)))
            r.chart(RChart(title: "Сигнал и шум", unit: "dBm",
                           series: [RSeries(name: "Сигнал", values: samples.map { $0.rssi.map(Double.init) }, tone: .good),
                                    RSeries(name: "Шум", values: samples.map { $0.noise.map(Double.init) }, tone: .bad)],
                           xLabels: labels, bands: bands, zero: false))
            r.notes(s.findings.map { (tone($0.2), $0.1) })
            if !s.episodes.isEmpty {
                r.heading("Эпизоды")
                r.table(["Время", ">Длит.", "Что было", ">Ping до", ">Сигнал до"], s.episodes.map { e in
                    [RCell("\(Self.clock(e.start))–\(Self.clock(e.end + 1))", mono: true), RCell("\(e.duration) с"), RCell(e.kinds, .warn),
                     RCell(e.maxPing.map { "\(Int($0)) мс" } ?? "—"), RCell(e.minRssi.map { "\($0) dBm" } ?? "—")]
                })
            }
        }
        return r
    }

    static func clock(_ sec: Int) -> String { String(format: "%d:%02d", sec / 60, sec % 60) }
}

// MARK: - UI

struct InterferenceView: View {
    @ObservedObject var model: InterferenceModel
    @ObservedObject private var location: LocationAuthorizer

    init(model: InterferenceModel) {
        self.model = model
        self.location = model.location
    }

    var body: some View {
        ToolPage(tool: .interference, subtitle: "Соседние сети на вашем канале и наблюдение за эфиром: шум, провалы сигнала, задержка и потери",
                 report: { model.report }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !location.authorized {
                        HStack {
                            Image(systemName: "location.slash").foregroundStyle(.orange)
                            Text("Без доступа к геолокации macOS скрывает имена и BSSID сетей: каналы и сигнал видны, а свою сеть не отличить от чужих.")
                            Spacer()
                            Button("Запросить доступ") { location.request() }
                        }
                        .font(.callout)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
                    }
                    summary
                    neighbors
                    watch
                }
                .padding(.trailing, 4)
            }
        }
        .onAppear { model.appear() }
        .onDisappear { model.disappear() }
    }

    private var summary: some View {
        let c = model.current
        let a = model.analysis
        return HStack(spacing: 10) {
            StatCard(title: "Сеть", value: c.connected ? "\(c.ssid ?? "скрыто") · к. \(c.channel)" : "нет связи", icon: "wifi")
            StatCard(title: "Диапазон и ширина", value: c.connected ? "\(c.band) · \(c.width) МГц" : "—", icon: "ruler")
            StatCard(title: "Сигнал / шум", value: c.connected ? "\(c.rssi) / \(c.noise) dBm" : "—",
                     color: c.connected ? WiFiFormat.quality(c.rssi).1 : .secondary, icon: "waveform")
            StatCard(title: "SNR", value: c.connected ? "\(c.rssi - c.noise) dB" : "—",
                     color: !c.connected ? .secondary : c.rssi - c.noise >= 25 ? .green : c.rssi - c.noise >= 15 ? .yellow : .red,
                     icon: "dial.medium")
            StatCard(title: "Помехи от соседей", value: a.map { $0.level.0 } ?? "—",
                     color: a?.level.1 ?? .secondary, icon: "exclamationmark.triangle")
        }
    }

    private var neighbors: some View {
        Card(title: nil) {
            HStack {
                Text("Соседние сети, которые мешают").font(.headline)
                Spacer()
                if let t = model.lastScan {
                    Text("Скан: \(t.formatted(date: .omitted, time: .standard))").font(.caption).foregroundStyle(.secondary)
                }
                Button { model.scan() } label: {
                    if model.scanning { ProgressView().controlSize(.small) } else { Label("Сканировать", systemImage: "arrow.clockwise") }
                }
                .disabled(model.scanning)
            }
            if let e = model.scanError { Text(e).foregroundStyle(.orange).font(.callout) }
            if let a = model.analysis {
                HStack(spacing: 16) {
                    Label("На том же канале: \(a.coCount)", systemImage: "equal.circle")
                    Label("С перекрытием: \(a.adjCount)", systemImage: "square.on.square")
                    Spacer()
                    if let r = a.recommended {
                        Label("Свободнее канал \(r.channel)", systemImage: "lightbulb").foregroundStyle(.green)
                            .help("Сумма помех на нём \(r.score.fmt(2)) против \(a.score.fmt(2)) на текущем. Канал меняется в настройках роутера.")
                    } else if model.lastScan != nil {
                        Label("Текущий канал — один из лучших", systemImage: "checkmark.circle").foregroundStyle(.green)
                    }
                }
                .font(.callout)
                if a.interferers.isEmpty {
                    Text(model.lastScan == nil ? "Идёт сканирование…" : "На вашем канале и соседних нет других сетей.")
                        .foregroundStyle(.secondary)
                } else {
                    interfererTable(a)
                }
                Text(a.band == "2.4 ГГц"
                     ? "В 2,4 ГГц не перекрываются только каналы 1, 6 и 11. Сети на промежуточных каналах (2–5, 7–10) мешают сильнее, чем сети на том же канале: их передачу роутер не может распознать и просто принимает за шум."
                     : "Сети на том же канале делят с вашей эфир по очереди. Сети, чья широкая полоса (40/80/160 МГц) накрывает ваш канал, мешают частично.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Подключитесь к Wi-Fi, чтобы оценить помехи.").foregroundStyle(.secondary)
            }
        }
    }

    private func interfererTable(_ a: AirAnalysis) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
            GridRow {
                ForEach(["Сеть", "BSSID", "Канал", "Ширина", "Сигнал", "Тип", "Влияние"], id: \.self) {
                    Text($0).font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            ForEach(a.interferers.prefix(30)) { i in
                GridRow {
                    HStack(spacing: 4) {
                        Text(i.net.ssid).lineLimit(1)
                        if i.mine { Text("ваша").font(.caption2).padding(.horizontal, 4).background(Capsule().fill(Color.accentColor.opacity(0.25))) }
                    }
                    Text(i.net.bssid).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
                    Text("\(i.net.channel)").monospacedDigit()
                    Text("\(i.net.width) МГц").monospacedDigit()
                    Text("\(i.net.rssi) dBm").monospacedDigit().foregroundStyle(WiFiFormat.quality(i.net.rssi).1)
                    Text(i.kind.rawValue)
                    HStack(spacing: 6) {
                        ProgressView(value: i.impact).frame(width: 80)
                            .tint(i.impact > 0.66 ? .red : i.impact > 0.33 ? .orange : .yellow)
                        Text("\(Int((i.impact * 100).rounded())) %").monospacedDigit().font(.caption)
                    }
                }
            }
        }
    }

    private var watch: some View {
        Card(title: nil) {
            HStack {
                Text("Наблюдение за эфиром").font(.headline)
                Spacer()
                Picker("Длительность", selection: $model.minutes) {
                    ForEach([1, 2, 5, 10, 30], id: \.self) { Text("\($0) мин").tag($0) }
                }
                .fixedSize().disabled(model.watching)
                RunButton(isRunning: model.watching, startTitle: "Наблюдать", start: { model.startWatch() }, stop: { model.stopWatch() })
            }
            if model.samples.isEmpty && !model.watching {
                Text("Каждую секунду записываются сигнал, шум и ping до роутера. Оставьте компьютер на месте и пользуйтесь сетью как обычно: всплески будут отмечены на графике. Чтобы проверить подозрительный прибор, включите его во время наблюдения.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                let s = model.stats
                HStack(spacing: 10) {
                    StatCard(title: "Прошло", value: "\(InterferenceModel.clock(s.count)) из \(model.minutes):00", icon: "clock")
                    StatCard(title: "Потери", value: s.lossPct.map { "\($0.fmt(1)) %" } ?? "—",
                             color: (s.lossPct ?? 0) >= 2 ? .red : (s.lossPct ?? 0) > 0 ? .orange : .green, icon: "xmark.octagon")
                    StatCard(title: "Ping медиана / 95 %", value: s.median.map { "\($0.fmt(1)) / \((s.p95 ?? $0).fmt(1)) мс" } ?? "—", icon: "timer")
                    StatCard(title: "Джиттер", value: s.jitter.map { "\($0.fmt(1)) мс" } ?? "—",
                             color: (s.jitter ?? 0) > 10 ? .orange : .primary, icon: "chart.line.uptrend.xyaxis")
                    StatCard(title: "Эпизодов помех", value: "\(s.episodes.count) · \(s.disturbedPct.fmt(0)) %",
                             color: s.episodes.isEmpty ? .green : .orange, icon: "bolt.trianglebadge.exclamationmark")
                }
                if !model.pingAvailable && !model.samples.isEmpty {
                    Text("Шлюз не найден или недоступен — записываются только сигнал и шум.").font(.callout).foregroundStyle(.orange)
                }
                charts(s)
                ForEach(Array(s.findings.enumerated()), id: \.offset) { _, f in
                    Label { Text(f.1) } icon: { Image(systemName: f.0).foregroundStyle(f.2) }
                        .font(.callout)
                }
                if !s.episodes.isEmpty {
                    Text("Эпизоды").font(.subheadline.bold()).padding(.top, 4)
                    ForEach(s.episodes.suffix(20).reversed()) { e in
                        HStack(spacing: 12) {
                            Text("\(InterferenceModel.clock(e.start))–\(InterferenceModel.clock(e.end + 1))").monospacedDigit()
                            Text("\(e.duration) с").monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
                            Text(e.kinds)
                            Spacer()
                            if let p = e.maxPing { Text("ping до \(p.fmt(0)) мс").foregroundStyle(.secondary) }
                            if let n = e.maxNoise, e.noiseUp > 0 { Text("шум \(n) dBm").foregroundStyle(.secondary) }
                            if let r = e.minRssi, e.drops > 0 { Text("сигнал \(r) dBm").foregroundStyle(.secondary) }
                        }
                        .font(.callout)
                    }
                }
            }
        }
    }

    private func charts(_ s: AirWatchStats) -> some View {
        let maxX = max(60, model.samples.count)
        // шкала по данным: иначе Swift Charts тянет её до 0 dBm и линии прижимаются к низу
        let dbm = model.samples.flatMap { [$0.rssi, $0.noise].compactMap { $0 } }
        let dbmDomain = (Double(dbm.min() ?? -100) - 5)...(Double(dbm.max() ?? -30) + 5)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Ping до роутера, мс · красные линии — потери, оранжевые полосы — эпизоды помех").font(.caption).foregroundStyle(.secondary)
            Chart {
                ForEach(s.episodes) { e in
                    RectangleMark(xStart: .value("с", Double(e.start) - 0.5), xEnd: .value("с", Double(e.end) + 0.5))
                        .foregroundStyle(Color.orange.opacity(0.15))
                }
                ForEach(model.samples.filter(\.lost)) { p in
                    RuleMark(x: .value("с", p.id)).foregroundStyle(Color.red.opacity(0.7)).lineStyle(StrokeStyle(lineWidth: 1.5))
                }
                ForEach(model.samples.filter { $0.ping != nil }) { p in
                    LineMark(x: .value("с", p.id), y: .value("мс", p.ping!)).foregroundStyle(Color.accentColor)
                        .interpolationMethod(.monotone)
                }
            }
            .chartXScale(domain: 0...maxX)
            .chartXAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { if let x = v.as(Int.self) { Text(InterferenceModel.clock(x)) } } } }
            .frame(height: 140)

            Text("Сигнал и шум, dBm").font(.caption).foregroundStyle(.secondary)
            Chart {
                ForEach(s.episodes) { e in
                    RectangleMark(xStart: .value("с", Double(e.start) - 0.5), xEnd: .value("с", Double(e.end) + 0.5))
                        .foregroundStyle(Color.orange.opacity(0.15))
                }
                ForEach(model.samples.filter { $0.rssi != nil }) { p in
                    LineMark(x: .value("с", p.id), y: .value("dBm", p.rssi!), series: .value("Показатель", "Сигнал"))
                        .foregroundStyle(by: .value("Показатель", "Сигнал"))
                }
                ForEach(model.samples.filter { $0.noise != nil }) { p in
                    LineMark(x: .value("с", p.id), y: .value("dBm", p.noise!), series: .value("Показатель", "Шум"))
                        .foregroundStyle(by: .value("Показатель", "Шум"))
                }
            }
            .chartForegroundStyleScale(["Сигнал": Color.green, "Шум": Color.red])
            .chartYScale(domain: dbmDomain)
            .chartXScale(domain: 0...maxX)
            .chartXAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { if let x = v.as(Int.self) { Text(InterferenceModel.clock(x)) } } } }
            .frame(height: 140)
        }
    }
}
