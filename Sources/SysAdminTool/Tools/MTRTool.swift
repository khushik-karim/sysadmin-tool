import SwiftUI
import Darwin

// MARK: - Данные хопа

struct MTRHop: Identifiable, Equatable {
    let ttl: Int
    var id: Int { ttl }
    var ip: String?
    var otherIPs: Set<String> = []      // балансировка (ECMP): на этом TTL отвечают разные узлы
    var name = ""
    var sent = 0
    var received = 0
    var last: Double?
    var best: Double?
    var worst: Double?
    var sum = 0.0
    var sumSq = 0.0
    var history: [Double?] = []         // последние ответы, nil — потеря

    var loss: Double { sent == 0 ? 0 : Double(sent - received) / Double(sent) * 100 }
    var avg: Double? { received == 0 ? nil : sum / Double(received) }
    var stdev: Double? {
        guard received > 1, let a = avg else { return nil }
        return (max(0, sumSq / Double(received) - a * a)).squareRoot()
    }

    mutating func record(_ ms: Double?, from addr: String?) {
        sent += 1
        if let ms {
            received += 1
            last = ms
            best = min(best ?? ms, ms)
            worst = max(worst ?? ms, ms)
            sum += ms
            sumSq += ms * ms
        }
        if let addr {
            if ip == nil { ip = addr } else if addr != ip { otherIPs.insert(addr) }
        }
        history.append(ms)
        if history.count > 60 { history.removeFirst(history.count - 60) }
    }
}

// MARK: - Движок: ICMP Echo с растущим TTL без root

/// macOS разрешает обычным приложениям ICMP-сокет SOCK_DGRAM, и в него приходят
/// не только Echo Reply, но и «Time Exceeded» от промежуточных маршрутизаторов.
/// Каждый раунд отправляет по одному запросу на каждый TTL; ответ сопоставляется
/// по идентификатору и номеру последовательности, вложенным в ICMP-ошибку.
final class MTREngine: @unchecked Sendable {
    struct Config {
        let target: String          // IPv4
        let maxTTL: Int
        let interval: Double
        let rounds: Int             // 0 — без ограничения
        let timeout: Double = 2.0
    }

    struct Snapshot {
        let hops: [MTRHop]
        let rounds: Int
        let reached: Bool
    }

    private let cfg: Config
    private let lock = NSLock()
    private var cancelledFlag = false
    private let onUpdate: @Sendable (Snapshot) -> Void
    private let onFinish: @Sendable (String?) -> Void

    init(_ cfg: Config, onUpdate: @escaping @Sendable (Snapshot) -> Void, onFinish: @escaping @Sendable (String?) -> Void) {
        self.cfg = cfg
        self.onUpdate = onUpdate
        self.onFinish = onFinish
    }

    func cancel() { lock.lock(); cancelledFlag = true; lock.unlock() }
    private var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelledFlag }

    private static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    func run() {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard fd >= 0 else {
            onFinish("Не удалось открыть ICMP-сокет: \(String(cString: strerror(errno)))")
            return
        }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        var dst = sockaddr_in()
        dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dst.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, cfg.target, &dst.sin_addr) == 1 else {
            onFinish("Некорректный адрес \(cfg.target)")
            return
        }

        let ident = UInt16.random(in: 1...0xFFFE)
        var hops = (1...cfg.maxTTL).map { MTRHop(ttl: $0) }
        var destTTL = cfg.maxTTL
        var reached = false
        var pending: [UInt16: (ttl: Int, t0: UInt64)] = [:]
        var round = 0
        var nextRound = Self.now()
        var sendingDone = false
        var queue: [Int] = []
        var nextSend: UInt64 = 0
        var gapNs: UInt64 = 0
        var dirty = false
        var lastPublish: UInt64 = 0
        let timeoutNs = UInt64(cfg.timeout * 1e9)
        let intervalNs = UInt64(cfg.interval * 1e9)
        var buf = [UInt8](repeating: 0, count: 1500)

        func publish(force: Bool = false) {
            let t = Self.now()
            guard force || (dirty && t - lastPublish > 100_000_000) else { return }
            lastPublish = t
            dirty = false
            let lastAnswered = hops.lastIndex { $0.received > 0 } ?? -1
            let visible = reached ? destTTL : min(cfg.maxTTL, max(lastAnswered + 2, 1))
            onUpdate(Snapshot(hops: Array(hops.prefix(visible)), rounds: round, reached: reached))
        }

        while !cancelled {
            let t = Self.now()

            // Новый раунд: запросы разносятся по времени, как в mtr, — пачка из десятков
            // пакетов сразу упирается в ограничение частоты ICMP на маршрутизаторах.
            if !sendingDone && queue.isEmpty && t >= nextRound {
                if cfg.rounds > 0 && round >= cfg.rounds {
                    sendingDone = true
                } else {
                    queue = Array(1...destTTL)
                    gapNs = UInt64(min(0.02, cfg.interval * 0.6 / Double(destTTL)) * 1e9)
                    nextSend = t
                    round += 1
                    nextRound = t + intervalNs
                    dirty = true
                }
            }
            while let ttl = queue.first, Self.now() >= nextSend {
                queue.removeFirst()
                guard ttl <= destTTL else { continue }
                var ttlValue = Int32(ttl)
                setsockopt(fd, IPPROTO_IP, IP_TTL, &ttlValue, socklen_t(MemoryLayout<Int32>.size))
                let seq = UInt16(truncatingIfNeeded: ((round - 1) % 1000) * 64 + ttl)
                var pkt = Self.echoRequest(ident: ident, seq: seq)
                let sent = withUnsafePointer(to: &dst) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, &pkt, pkt.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                if sent < 0 {
                    hops[ttl - 1].record(nil, from: nil)
                } else {
                    pending[seq] = (ttl, Self.now())
                }
                nextSend += gapNs
            }
            if sendingDone && pending.isEmpty && queue.isEmpty { break }

            // Истёкшие запросы — потери
            for (seq, p) in pending where Self.now() - p.t0 > timeoutNs {
                pending[seq] = nil
                if p.ttl <= destTTL { hops[p.ttl - 1].record(nil, from: nil); dirty = true }
            }

            // Ожидание ответов
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let nowNs = Self.now()
            let wakeAt = !queue.isEmpty ? nextSend : sendingDone ? nowNs + 50_000_000 : nextRound
            let waitMs = wakeAt > nowNs ? Int((wakeAt - nowNs) / 1_000_000) : 0
            _ = poll(&pfd, 1, Int32(max(1, min(50, waitMs))))

            while true {
                var from = sockaddr_in()
                var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(fd, &buf, buf.count, 0, $0, &fromLen)
                    }
                }
                if n <= 0 { break }
                let tRecv = Self.now()
                guard let reply = Self.parse(buf, n), reply.ident == ident,
                      let p = pending.removeValue(forKey: reply.seq) else { continue }

                var addr = from.sin_addr
                var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                inet_ntop(AF_INET, &addr, &ipBuf, socklen_t(ipBuf.count))
                let ip = ipBuf.asString

                if reply.type == 0 || ip == cfg.target {
                    // Дошли до узла: TTL больше этого уже не нужны.
                    if !reached || p.ttl < destTTL {
                        destTTL = p.ttl
                        reached = true
                        pending = pending.filter { $0.value.ttl <= destTTL }
                    }
                }
                if p.ttl <= destTTL {
                    hops[p.ttl - 1].record(Double(tRecv - p.t0) / 1e6, from: ip)
                    dirty = true
                }
            }
            publish()
        }
        publish(force: true)
        onFinish(nil)
    }

    private struct Reply { let type: UInt8; let ident: UInt16; let seq: UInt16 }

    /// Ответ приходит вместе с IP-заголовком. Для ошибок (Time Exceeded, Unreachable)
    /// идентификатор и номер берутся из вложенного исходного пакета.
    private static func parse(_ b: [UInt8], _ n: Int) -> Reply? {
        guard n >= 20 else { return nil }
        let ihl = Int(b[0] & 0x0F) * 4
        guard n >= ihl + 8 else { return nil }
        let type = b[ihl]
        let off: Int
        switch type {
        case 0:
            off = ihl
        case 3, 11:
            let inner = ihl + 8
            guard n >= inner + 20, b[inner + 9] == UInt8(IPPROTO_ICMP) else { return nil }
            off = inner + Int(b[inner] & 0x0F) * 4
            guard n >= off + 8, b[off] == 8 else { return nil }
        default:
            return nil
        }
        let ident = UInt16(b[off + 4]) << 8 | UInt16(b[off + 5])
        let seq = UInt16(b[off + 6]) << 8 | UInt16(b[off + 7])
        return Reply(type: type, ident: ident, seq: seq)
    }

    private static func echoRequest(ident: UInt16, seq: UInt16) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: 64)
        p[0] = 8
        p[4] = UInt8(ident >> 8); p[5] = UInt8(ident & 0xFF)
        p[6] = UInt8(seq >> 8); p[7] = UInt8(seq & 0xFF)
        for i in 8..<p.count { p[i] = UInt8(truncatingIfNeeded: i) }
        var sum: UInt32 = 0
        for i in stride(from: 0, to: p.count, by: 2) { sum += UInt32(p[i]) << 8 | UInt32(p[i + 1]) }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        let c = ~UInt16(sum)
        p[2] = UInt8(c >> 8); p[3] = UInt8(c & 0xFF)
        return p
    }
}

// MARK: - Модель

@MainActor
final class MTRModel: ObservableObject {
    @Published var host = "8.8.8.8"
    @Published var rounds = 0               // 0 — бесконечно
    @Published var interval = 1.0
    @Published var maxHops = 30
    @Published var resolveNames = true
    @Published var hops: [MTRHop] = []
    @Published var running = false
    @Published var status: String?
    @Published var completedRounds = 0
    @Published var reached = false

    private var engine: MTREngine?
    private var names: [String: String] = [:]
    private var resolving: Set<String> = []
    private var target = ""

    func start() {
        guard let h = Validator.host(host) else {
            status = "Некорректный адрес: \(host)"
            return
        }
        stop()
        hops = []
        completedRounds = 0
        reached = false
        running = true
        status = "Определяю адрес \(h)…"
        Task {
            guard let ip = await Self.resolveIPv4(h) else {
                status = Validator.isIPv6(h) ? "MTR поддерживает только IPv4" : "Не удалось разрешить имя \(h)"
                running = false
                return
            }
            guard running else { return }
            target = ip
            status = ip == h ? "Трассировка до \(ip)" : "Трассировка до \(h) (\(ip))"
            let cfg = MTREngine.Config(target: ip, maxTTL: maxHops, interval: interval, rounds: rounds)
            let engine = MTREngine(cfg, onUpdate: { snap in
                DispatchQueue.main.async { MainActor.assumeIsolated { self.apply(snap) } }
            }, onFinish: { err in
                DispatchQueue.main.async { MainActor.assumeIsolated { self.finished(err) } }
            })
            self.engine = engine
            Thread.detachNewThread { engine.run() }
        }
    }

    func stop() {
        engine?.cancel()
        engine = nil
        if running { running = false }
    }

    private func apply(_ s: MTREngine.Snapshot) {
        guard running else { return }
        completedRounds = s.rounds
        reached = s.reached
        hops = s.hops.map { h in
            var h = h
            if let ip = h.ip { h.name = names[ip] ?? "" }
            return h
        }
        guard resolveNames else { return }
        for ip in s.hops.compactMap(\.ip) where names[ip] == nil && !resolving.contains(ip) {
            resolving.insert(ip)
            Task.detached {
                let n = LANModel.reverseName(ip)
                await MainActor.run {
                    self.names[ip] = n
                    if let i = self.hops.firstIndex(where: { $0.ip == ip }) { self.hops[i].name = n }
                }
            }
        }
    }

    private func finished(_ error: String?) {
        if let error { status = error }
        running = false
        engine = nil
    }

    nonisolated static func resolveIPv4(_ host: String) async -> String? {
        if Validator.isIPv4(host) { return host }
        return await Task.detached {
            var hints = addrinfo()
            hints.ai_family = AF_INET
            hints.ai_socktype = SOCK_DGRAM
            var res: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, nil, &hints, &res) == 0, let first = res else { return nil }
            defer { freeaddrinfo(res) }
            var sin = first.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &sin.sin_addr, &buf, socklen_t(buf.count))
            return buf.asString
        }.value
    }

    /// Текстовый отчёт в стиле `mtr --report`.
    var report: Report {
        guard !hops.isEmpty else { return Report() }
        var r = Report("До \(host.trimmingCharacters(in: .whitespaces)) (\(target)) · раундов: \(completedRounds)")
        let last = hops.last
        let worst = hops.max { $0.loss < $1.loss }
        r.metrics([
            RMetric("Хопов", "\(hops.count)"),
            RMetric("Задержка до цели", msText(last?.avg), latencyTone(last?.avg)),
            RMetric("Потери у цели", String(format: "%.1f %%", last?.loss ?? 0), lossTone(last?.loss ?? 0)),
            RMetric("Худший участок", worst.map { String(format: "%.0f %%", $0.loss) } ?? "—", lossTone(worst?.loss ?? 0),
                    note: worst.map { "хоп \($0.ttl)" }),
        ])
        r.chart(RChart(title: "Задержка по хопам", unit: "мс",
                       series: [RSeries(name: "Средняя", values: hops.map(\.avg)),
                                RSeries(name: "Худшая", values: hops.map(\.worst), tone: .warn)],
                       xLabels: hops.map { "\($0.ttl)" }, bars: true))
        if hops.contains(where: { $0.loss > 0 }) {
            r.chart(RChart(title: "Потери по хопам", unit: "%", series: [RSeries(name: "", values: hops.map(\.loss), tone: .bad)],
                           xLabels: hops.map { "\($0.ttl)" }, bars: true,
                           caption: "Потери только на промежуточном узле при нормальной цели обычно не страшны: роутеры отвечают на ping с низким приоритетом."))
        }
        r.table(["№", "Узел", ">Потери", ">Отпр", ">Посл", ">Сред", ">Лучш", ">Худш", ">Ст.откл"], hops.map { h in
            var node = h.ip ?? "???"
            if !h.name.isEmpty { node += "\n\(h.name)" }
            if !h.otherIPs.isEmpty { node += " +\(h.otherIPs.count)" }
            func f(_ v: Double?) -> RCell { RCell(v.map { String(format: "%.1f", $0) } ?? "—") }
            return [RCell("\(h.ttl)"), RCell(node, h.ip == nil ? .muted : .plain, mono: true),
                    RCell(String(format: "%.1f %%", h.loss), h.loss > 0 ? lossTone(h.loss) : .plain), RCell("\(h.sent)"),
                    f(h.last), RCell(h.avg.map { String(format: "%.1f", $0) } ?? "—", latencyTone(h.avg)), f(h.best), f(h.worst), f(h.stdev)]
        })
        return r
    }
}

// MARK: - Интерфейс

struct MTRView: View {
    @ObservedObject var model: MTRModel

    var body: some View {
        ToolPage(tool: .mtr, subtitle: "Traceroute и ping вместе: потери и задержка на каждом участке маршрута", report: { model.report }) {
            HStack(spacing: 10) {
                TextField("Хост или IP", text: $model.host)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 220)
                    .onSubmit { if !model.running { model.start() } }
                Picker("Раундов", selection: $model.rounds) {
                    Text("10").tag(10); Text("50").tag(50); Text("100").tag(100); Text("∞").tag(0)
                }
                .frame(width: 130)
                Picker("Интервал", selection: $model.interval) {
                    Text("0.5 с").tag(0.5); Text("1 с").tag(1.0); Text("2 с").tag(2.0)
                }
                .frame(width: 150)
                Toggle("Имена", isOn: $model.resolveNames)
                RunButton(isRunning: model.running, start: model.start, stop: model.stop)
            }

            HStack {
                if let s = model.status { Text(s).foregroundStyle(.secondary) }
                if model.completedRounds > 0 {
                    Text("· раундов: \(model.completedRounds)").foregroundStyle(.secondary)
                    if !model.reached && !model.running {
                        Text("· узел не ответил на Echo").foregroundStyle(.orange)
                    }
                }
                Spacer()
                if !model.hops.isEmpty { CopyButton(text: ReportExporter.text(title: "MTR", report: model.report)) }
            }

            Table(model.hops) {
                TableColumn("#") { h in
                    Text("\(h.ttl)").monospacedDigit().foregroundStyle(.secondary)
                }
                .width(28)
                TableColumn("Узел") { h in MTRNodeCell(hop: h) }
                    .width(min: 140, ideal: 170)
                TableColumn("Потери") { h in
                    Text(h.sent == 0 ? "—" : "\(h.loss.fmt())%")
                        .monospacedDigit()
                        .foregroundStyle(MTRView.lossColor(h))
                }
                .width(52)
                TableColumn("Отпр.") { h in Text("\(h.sent)").monospacedDigit() }
                    .width(38)
                TableColumn("Посл.") { h in MTRMsCell(value: h.last) }
                    .width(46)
                TableColumn("Сред.") { h in MTRMsCell(value: h.avg, colored: true) }
                    .width(46)
                TableColumn("Лучш.") { h in MTRMsCell(value: h.best) }
                    .width(46)
                TableColumn("Худш.") { h in MTRMsCell(value: h.worst) }
                    .width(46)
                TableColumn("Ст.откл.") { h in MTRMsCell(value: h.stdev) }
                    .width(54)
                TableColumn("История") { h in MTRHistory(samples: h.history) }
                    .width(min: 80, ideal: 125)
            }

            Text("Потери на промежуточном узле при 0% на следующих обычно означают, что маршрутизатор ограничивает ответы ICMP, а не реальную проблему. Важны потери, которые сохраняются до конца маршрута.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

extension MTRView {
    static func lossColor(_ h: MTRHop) -> Color {
        if h.sent == 0 { return .secondary }
        return h.loss == 0 ? .green : h.loss < 20 ? .orange : .red
    }
}

private struct MTRNodeCell: View {
    let hop: MTRHop

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Text(hop.ip ?? "???")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(hop.ip == nil ? .secondary : .primary)
                if !hop.otherIPs.isEmpty {
                    Text("+\(hop.otherIPs.count)")
                        .font(.caption2.bold())
                        .padding(.horizontal, 4)
                        .background(Capsule().fill(Color.secondary.opacity(0.2)))
                        .help("Балансировка: также отвечали \(hop.otherIPs.sorted().joined(separator: ", "))")
                }
            }
            if !hop.name.isEmpty {
                Text(hop.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .textSelection(.enabled)
    }
}

private struct MTRMsCell: View {
    let value: Double?
    var colored = false

    var body: some View {
        Text(value.map { $0.fmt() } ?? "—")
            .monospacedDigit()
            .foregroundStyle(color)
    }

    private var color: Color {
        guard colored, let v = value else { return value == nil ? .secondary : .primary }
        return v < 30 ? .green : v < 100 ? .orange : .red
    }
}

/// Мини-гистограмма последних ответов: высота — задержка, красный — потеря.
/// Обычные фигуры вместо Canvas: Canvas внутри ячейки Table на macOS не рисуется.
struct MTRHistory: View {
    let samples: [Double?]

    var body: some View {
        // Показываем столько последних проверок, сколько входит в колонку: столбик 3 pt и промежуток 1 pt.
        GeometryReader { g in bars(Array(samples.suffix(min(30, max(0, Int((g.size.width + 1) / 4)))))) }
            .frame(height: 16)
            .frame(maxWidth: .infinity)
    }

    private func bars(_ shown: [Double?]) -> some View {
        let peak = max(10, shown.compactMap { $0 }.max() ?? 10)
        return HStack(alignment: .bottom, spacing: 1) {
            ForEach(shown.indices, id: \.self) { i in
                if let v = shown[i] {
                    Rectangle()
                        .fill(v < 30 ? Color.green : v < 100 ? Color.orange : Color.red)
                        .frame(width: 3, height: max(2, 16 * CGFloat(v / peak)))
                } else {
                    Rectangle()
                        .fill(Color.red.opacity(0.55))
                        .frame(width: 3, height: 16)
                }
            }
        }
        .frame(height: 16, alignment: .bottom)
    }
}
