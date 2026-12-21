import SwiftUI

/// Счётчик переданных байт для всех запросов сессии (скачивание и отдача).
private final class SpeedCounter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Int64 = 0
    private var waiters: [Int: CheckedContinuation<Void, Never>] = [:]

    var total: Int64 { lock.withLock { bytes } }

    func register(_ id: Int, _ c: CheckedContinuation<Void, Never>) { lock.withLock { waiters[id] = c } }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { bytes += Int64(data.count) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        lock.withLock { bytes += bytesSent }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let c = lock.withLock { waiters.removeValue(forKey: task.taskIdentifier) }
        c?.resume()
    }
}

enum SpeedPhase: String {
    case idle = "Готов к запуску"
    case latency = "Задержка…"
    case download = "Скачивание…"
    case upload = "Отдача…"
    case done = "Готово"
}

@MainActor
final class SpeedTestModel: ObservableObject {
    @Published var phase: SpeedPhase = .idle
    @Published var download: Double?        // Мбит/с
    @Published var upload: Double?
    @Published var live: Double?            // текущая скорость
    @Published var ping: Double?
    @Published var jitter: Double?
    @Published var loadedPing: Double?
    @Published var colo = ""
    @Published var usedMB = 0.0
    @Published var downSeries: [Double] = []
    @Published var upSeries: [Double] = []
    @Published var error: String?
    @Published var finishedAt: Date?

    nonisolated static let base = "https://speed.cloudflare.com"
    nonisolated static let streams = 4
    static let downSeconds = 10.0
    static let upSeconds = 8.0

    private var task: Task<Void, Never>?
    private var sessions: [URLSession] = []

    var running: Bool { phase != .idle && phase != .done }

    func start() {
        guard !running else { return }
        download = nil; upload = nil; live = nil; ping = nil; jitter = nil; loadedPing = nil
        downSeries = []; upSeries = []; usedMB = 0; error = nil; colo = ""
        task = Task {
            await runLatency()
            if Task.isCancelled { return finish() }
            if error != nil { phase = .idle; return }
            download = await runTransfer(upload: false)
            if Task.isCancelled { return finish() }
            upload = await runTransfer(upload: true)
            finish()
        }
    }

    func stop() {
        task?.cancel()
        sessions.forEach { $0.invalidateAndCancel() }
        sessions = []
        finish()
    }

    private func finish() {
        live = nil
        phase = .done
        finishedAt = Date()
    }

    private func newSession(_ delegate: URLSessionDelegate? = nil) -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        c.httpMaximumConnectionsPerHost = Self.streams + 2
        c.timeoutIntervalForRequest = 15
        let s = URLSession(configuration: c, delegate: delegate, delegateQueue: nil)
        sessions.append(s)
        return s
    }

    /// Одна «пустая» загрузка: время ответа ≈ задержка до узла Cloudflare.
    nonisolated private static func probe(_ session: URLSession) async -> (Double, String)? {
        var req = URLRequest(url: URL(string: "\(base)/__down?bytes=0")!)
        req.setValue("SysAdminTool speedtest", forHTTPHeaderField: "User-Agent")
        let t0 = Date()
        guard let (_, resp) = try? await session.data(for: req), let h = resp as? HTTPURLResponse, h.statusCode == 200 else { return nil }
        // Вычитаем время обработки на сервере (Server-Timing: cfSpeedEdge;dur=3, cfSpeedWorker;dur=15),
        // остаётся сетевая задержка — так считает и сам speed.cloudflare.com.
        let server = (h.value(forHTTPHeaderField: "Server-Timing") ?? "")
            .matches(of: #/dur=([\d.]+)/#).compactMap { Double($0.1) }.reduce(0, +)
        let ms = max(0.1, Date().timeIntervalSince(t0) * 1000 - server)
        let ray = h.value(forHTTPHeaderField: "cf-ray") ?? ""
        return (ms, ray.split(separator: "-").last.map(String.init) ?? "")
    }

    private func runLatency() async {
        phase = .latency
        let s = newSession()
        guard let first = await Self.probe(s) else {
            error = "Сервер теста (speed.cloudflare.com) недоступен"
            return
        }
        colo = first.1
        var samples: [Double] = []
        for _ in 0..<15 {
            if Task.isCancelled { return }
            if let (ms, _) = await Self.probe(s) { samples.append(ms) }
        }
        guard !samples.isEmpty else { return }
        ping = Self.median(samples)
        jitter = zip(samples, samples.dropFirst()).map { abs($0 - $1) }.reduce(0, +) / Double(max(1, samples.count - 1))
    }

    /// Несколько параллельных потоков в течение фиксированного времени; итог — без первой секунды разгона.
    private func runTransfer(upload: Bool) async -> Double? {
        phase = upload ? .upload : .download
        let counter = SpeedCounter()
        let session = newSession(counter)
        let pingSession = newSession()
        let duration = upload ? Self.upSeconds : Self.downSeconds
        let start = Date()
        let deadline = start.addingTimeInterval(duration)
        let payload = upload ? Data((0..<(8 << 20)).map { _ in UInt8.random(in: 0...255) }) : Data()

        let workers = Task.detached {
            await withTaskGroup(of: Void.self) { g in
                for _ in 0..<Self.streams {
                    g.addTask {
                        while Date() < deadline, !Task.isCancelled {
                            var req = URLRequest(url: URL(string: upload ? "\(Self.base)/__up" : "\(Self.base)/__down?bytes=25000000")!)
                            req.setValue("SysAdminTool speedtest", forHTTPHeaderField: "User-Agent")
                            if upload {
                                req.httpMethod = "POST"
                                req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                            }
                            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                                let t = upload ? session.uploadTask(with: req, from: payload) : session.dataTask(with: req)
                                counter.register(t.taskIdentifier, c)
                                t.resume()
                            }
                        }
                    }
                }
            }
        }

        // Задержка под нагрузкой — только во время скачивания.
        var loaded: [Double] = []
        let pinger = upload ? nil : Task.detached { () -> [Double] in
            var out: [Double] = []
            while Date() < deadline, !Task.isCancelled {
                if let (ms, _) = await Self.probe(pingSession) { out.append(ms) }
                try? await Task.sleep(for: .milliseconds(400))
            }
            return out
        }

        let baseMB = usedMB
        var marks: [(Date, Int64)] = [(start, 0)]
        var warmBytes: Int64 = 0
        var warmTime: Date?
        while Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            let now = Date(), b = counter.total
            marks.append((now, b))
            if warmTime == nil, now.timeIntervalSince(start) >= 1 { warmTime = now; warmBytes = b }
            // Текущая скорость — по последней секунде.
            if let ref = marks.last(where: { now.timeIntervalSince($0.0) >= 1 }) {
                let mbps = Double(b - ref.1) * 8 / now.timeIntervalSince(ref.0) / 1e6
                live = mbps
                if upload { upSeries.append(mbps) } else { downSeries.append(mbps) }
            }
            usedMB = baseMB + Double(b) / 1e6
        }
        session.invalidateAndCancel()
        workers.cancel()
        _ = await workers.value
        if let p = pinger { loaded = await p.value; pingSession.invalidateAndCancel() }
        if !loaded.isEmpty { loadedPing = Self.median(loaded) }

        let end = Date(), total = counter.total
        usedMB = baseMB + Double(total) / 1e6
        live = nil
        guard let wt = warmTime, end.timeIntervalSince(wt) > 0.5, total > warmBytes else {
            return total > 0 ? Double(total) * 8 / end.timeIntervalSince(start) / 1e6 : nil
        }
        return Double(total - warmBytes) * 8 / end.timeIntervalSince(wt) / 1e6
    }

    nonisolated static func median(_ a: [Double]) -> Double {
        let s = a.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    static func fmtSpeed(_ v: Double?) -> String {
        guard let v else { return "—" }
        return v >= 100 ? String(format: "%.0f", v) : String(format: "%.1f", v)
    }

    var report: Report {
        guard download != nil || ping != nil else { return Report() }
        var r = Report("Cloudflare, узел \(colo.isEmpty ? "?" : colo)" + (finishedAt.map { " · \($0.formatted(date: .abbreviated, time: .standard))" } ?? ""))
        func tone(_ v: Double?) -> RTone { guard let v else { return .muted }; return v >= 50 ? .good : v >= 10 ? .warn : .bad }
        r.metrics([
            RMetric("Скачивание", "\(Self.fmtSpeed(download)) Мбит/с", tone(download)),
            RMetric("Отдача", "\(Self.fmtSpeed(upload)) Мбит/с", tone(upload)),
            RMetric("Задержка", msText(ping), latencyTone(ping), note: "джиттер \(msText(jitter))"),
            RMetric("Под нагрузкой", msText(loadedPing), latencyTone(loadedPing)),
            RMetric("Передано", "\(usedMB.fmt(0)) МБ"),
        ])
        let n = max(downSeries.count, upSeries.count)
        if n > 1 {
            r.chart(RChart(title: "Скорость во время теста", unit: "Мбит/с",
                           series: [RSeries(name: "Скачивание", values: downSeries.map { $0 } + Array(repeating: nil, count: n - downSeries.count), tone: .accent),
                                    RSeries(name: "Отдача", values: upSeries.map { $0 } + Array(repeating: nil, count: n - upSeries.count), tone: .good)]))
        }
        if let p = ping, let l = loadedPing, l - p > 100 {
            r.notes([(.warn, "Под нагрузкой задержка выросла на \(Int(l - p)) мс — признак переполненных буферов (bufferbloat). Помогает SQM/QoS на роутере.")])
        }
        return r
    }
}

struct SpeedTestView: View {
    @ObservedObject var model: SpeedTestModel

    var body: some View {
        ToolPage(tool: .speedtest, subtitle: "Скорость скачивания и отдачи, задержка и джиттер через серверы Cloudflare",
                 report: { model.report }) {
            HStack {
                RunButton(isRunning: model.running, startTitle: "Начать тест", start: model.start, stop: model.stop)
                Text(model.phase.rawValue).foregroundStyle(.secondary)
                if model.running { ProgressView().controlSize(.small) }
                Spacer()
                if !model.colo.isEmpty { Text("Узел Cloudflare: \(model.colo)").foregroundStyle(.secondary) }
            }
            if let e = model.error { Text(e).foregroundStyle(.red) }
            HStack(spacing: 12) {
                bigCard("Скачивание", icon: "arrow.down.circle.fill", color: .blue,
                        value: model.phase == .download ? model.live : model.download, active: model.phase == .download)
                bigCard("Отдача", icon: "arrow.up.circle.fill", color: .purple,
                        value: model.phase == .upload ? model.live : model.upload, active: model.phase == .upload)
            }
            HStack(spacing: 10) {
                StatCard(title: "Задержка", value: model.ping.map { "\($0.fmt()) мс" } ?? "—", icon: "timer")
                StatCard(title: "Джиттер", value: model.jitter.map { "\($0.fmt()) мс" } ?? "—", icon: "waveform")
                StatCard(title: "Под нагрузкой", value: model.loadedPing.map { "\($0.fmt()) мс" } ?? "—",
                         color: loadedColor, icon: "gauge.with.dots.needle.67percent")
                StatCard(title: "Передано", value: "\(model.usedMB.fmt(0)) МБ", icon: "arrow.up.arrow.down")
            }
            Card(title: "Скорость во время теста, Мбит/с") {
                SpeedChart(down: model.downSeries, up: model.upSeries)
                    .frame(height: 160)
                HStack(spacing: 16) {
                    Label("скачивание", systemImage: "circle.fill").foregroundStyle(.blue)
                    Label("отдача", systemImage: "circle.fill").foregroundStyle(.purple)
                }
                .font(.caption)
            }
            Text("Тест передаёт много данных (на быстром канале — сотни мегабайт). Рост задержки под нагрузкой больше чем на 30–50 мс говорит о переполненных буферах роутера (bufferbloat): страдают звонки и игры. Ваш IP-адрес, который возвращает сервер, приложение не показывает и не сохраняет.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }

    private var loadedColor: Color {
        guard let l = model.loadedPing, let p = model.ping else { return .primary }
        return l - p > 50 ? .red : l - p > 30 ? .orange : .green
    }

    private func bigCard(_ title: String, icon: String, color: Color, value: Double?, active: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).foregroundStyle(color).font(.headline)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(SpeedTestModel.fmtSpeed(value))
                    .font(.system(size: 44, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("Мбит/с").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(active ? color : Color(nsColor: .separatorColor).opacity(0.6), lineWidth: active ? 2 : 1))
    }
}

struct SpeedChart: View {
    let down: [Double]
    let up: [Double]

    var body: some View {
        GeometryReader { geo in
            let peak = Self.niceCeil((down + up).max() ?? 0)
            let n = max(down.count, up.count, 30)
            let empty = down.isEmpty && up.isEmpty
            ZStack(alignment: .topLeading) {
                ForEach(0..<5) { i in
                    let y = geo.size.height * CGFloat(i) / 4
                    Path { p in p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: geo.size.width, y: y)) }
                        .stroke(Color.secondary.opacity(0.15))
                    if !empty, i < 4 {
                        Text(String(format: "%.0f", peak * Double(4 - i) / 4))
                            .font(.caption2).foregroundStyle(.secondary)
                            .offset(x: 2, y: y + 1)
                    }
                }
                line(down, n: n, peak: peak, size: geo.size).stroke(Color.blue, lineWidth: 2)
                line(up, n: n, peak: peak, size: geo.size).stroke(Color.purple, lineWidth: 2)
            }
        }
    }

    /// Верх шкалы: «круглое» число не меньше максимума (10, 20, 50, 100, 200…).
    static func niceCeil(_ v: Double) -> Double {
        guard v > 0 else { return 10 }
        let mag = pow(10, floor(log10(v)))
        for m in [1.0, 2.0, 2.5, 5.0, 10.0] where m * mag >= v * 1.05 { return m * mag }
        return 10 * mag
    }

    private func line(_ v: [Double], n: Int, peak: Double, size: CGSize) -> Path {
        Path { p in
            for (i, x) in v.enumerated() {
                let pt = CGPoint(x: size.width * CGFloat(i) / CGFloat(max(1, n - 1)),
                                 y: size.height * (1 - CGFloat(x / peak)))
                i == 0 ? p.move(to: pt) : p.addLine(to: pt)
            }
        }
    }
}
