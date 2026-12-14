import SwiftUI
import Charts

struct PingSample: Identifiable {
    let id = UUID()
    let seq: Int
    let time: Double?   // nil = потерян
}

@MainActor
final class PingModel: RunnerModel {
    @Published var host = "8.8.8.8"
    @Published var count = 20          // 0 — бесконечно
    @Published var interval = 1.0
    @Published var size = 56
    @Published var samples: [PingSample] = []
    @Published var resolvedTitle = ""

    func start() {
        guard let h = Validator.host(host) else {
            runner.output = "Некорректный адрес: \(host)\n"
            return
        }
        samples = []
        var args = ["-i", String(interval), "-s", String(size)]
        if count > 0 { args += ["-c", String(count)] }
        args.append(h)
        let path = Validator.isIPv6(h) ? "/sbin/ping6" : "/sbin/ping"
        runner.onLine = { [weak self] line in self?.parse(line) }
        runner.run(path, args)
    }

    func stop() { runner.stop() }

    private func parse(_ line: String) {
        if let m = line.firstMatch(of: #/icmp_seq=(\d+).*time=([\d.]+)/#) {
            samples.append(PingSample(seq: Int(m.1) ?? samples.count, time: Double(m.2)))
        } else if let m = line.firstMatch(of: #/Request timeout for icmp_seq (\d+)/#) {
            samples.append(PingSample(seq: Int(m.1) ?? samples.count, time: nil))
        }
        if samples.count > 2000 { samples.removeFirst(samples.count - 2000) }
    }

    // Статистика
    var times: [Double] { samples.compactMap(\.time) }
    var sent: Int { samples.count }
    var received: Int { times.count }
    var loss: Double { sent == 0 ? 0 : Double(sent - received) / Double(sent) * 100 }
    var minT: Double? { times.min() }
    var maxT: Double? { times.max() }
    var avgT: Double? { times.isEmpty ? nil : times.reduce(0, +) / Double(times.count) }
    var jitter: Double? {
        guard times.count > 1 else { return nil }
        let diffs = zip(times, times.dropFirst()).map { abs($1 - $0) }
        return diffs.reduce(0, +) / Double(diffs.count)
    }
}

struct PingView: View {
    @ObservedObject var model: PingModel

    var body: some View {
        ToolPage(tool: .ping, subtitle: "Проверка доступности узла, задержки, потерь и джиттера", report: { model.report }) {
            HStack(spacing: 10) {
                TextField("Хост или IP", text: $model.host)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 220)
                    .onSubmit { if !model.runner.isRunning { model.start() } }
                Picker("Пакетов", selection: $model.count) {
                    Text("4").tag(4); Text("10").tag(10); Text("20").tag(20)
                    Text("100").tag(100); Text("∞").tag(0)
                }
                .frame(width: 130)
                Picker("Интервал", selection: $model.interval) {
                    Text("0.2 с").tag(0.2); Text("0.5 с").tag(0.5)
                    Text("1 с").tag(1.0); Text("2 с").tag(2.0)
                }
                .frame(width: 150)
                Picker("Размер", selection: $model.size) {
                    Text("56").tag(56); Text("512").tag(512)
                    Text("1472").tag(1472); Text("8000").tag(8000)
                }
                .frame(width: 130)
                RunButton(isRunning: model.runner.isRunning, start: model.start, stop: model.stop)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 6), spacing: 10) {
                StatCard(title: "Отпр. / получ.", value: "\(model.sent) / \(model.received)")
                StatCard(title: "Потери", value: "\(model.loss.fmt())%", color: model.loss == 0 ? .green : model.loss < 5 ? .orange : .red)
                StatCard(title: "Мин", value: model.minT.map { "\($0.fmt(2)) мс" } ?? "—")
                StatCard(title: "Среднее", value: model.avgT.map { "\($0.fmt(2)) мс" } ?? "—", color: latencyColor(model.avgT))
                StatCard(title: "Макс", value: model.maxT.map { "\($0.fmt(2)) мс" } ?? "—")
                StatCard(title: "Джиттер", value: model.jitter.map { "\($0.fmt(2)) мс" } ?? "—")
            }

            Card {
                Chart {
                    ForEach(model.samples) { s in
                        if let t = s.time {
                            LineMark(x: .value("Пакет", s.seq), y: .value("мс", t))
                                .interpolationMethod(.monotone)
                            PointMark(x: .value("Пакет", s.seq), y: .value("мс", t))
                                .symbolSize(14)
                        } else {
                            RuleMark(x: .value("Пакет", s.seq))
                                .foregroundStyle(.red.opacity(0.5))
                                .lineStyle(StrokeStyle(lineWidth: 2))
                        }
                    }
                    if let avg = model.avgT {
                        RuleMark(y: .value("Среднее", avg))
                            .foregroundStyle(.green.opacity(0.6))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    }
                }
                .chartYAxisLabel("мс")
                .frame(height: 190)
            }

            ConsoleView(text: model.runner.output)
        }
    }

    private func latencyColor(_ v: Double?) -> Color {
        guard let v else { return .primary }
        return v < 30 ? .green : v < 100 ? .orange : .red
    }
}

// MARK: - Traceroute

@MainActor
final class TracerouteModel: RunnerModel {
    @Published var host = "google.com"
    @Published var maxHops = 30
    @Published var resolveNames = false
    @Published var useICMP = true

    func start() {
        guard let h = Validator.host(host) else {
            runner.output = "Некорректный адрес: \(host)\n"
            return
        }
        var args = ["-m", String(maxHops), "-w", "2", "-q", "3"]
        if !resolveNames { args.append("-n") }
        if useICMP { args.append("-I") }
        args.append(h)
        let path = Validator.isIPv6(h) ? "/usr/sbin/traceroute6" : "/usr/sbin/traceroute"
        runner.onLine = nil
        runner.run(path, args, header: "$ traceroute \(args.joined(separator: " "))")
    }

    func stop() { runner.stop() }
}

struct TracerouteView: View {
    @ObservedObject var model: TracerouteModel

    var body: some View {
        ToolPage(tool: .traceroute, subtitle: "Маршрут пакетов до узла по хопам", report: { model.report }) {
            HStack(spacing: 10) {
                TextField("Хост или IP", text: $model.host)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 220)
                    .onSubmit { if !model.runner.isRunning { model.start() } }
                Stepper("Макс. хопов: \(model.maxHops)", value: $model.maxHops, in: 1...64)
                    .fixedSize()
                Toggle("ICMP", isOn: $model.useICMP)
                Toggle("Резолвить имена", isOn: $model.resolveNames)
                RunButton(isRunning: model.runner.isRunning, start: model.start, stop: model.stop)
            }
            ConsoleView(text: model.runner.output)
        }
    }
}

// MARK: - Whois

@MainActor
final class WhoisModel: RunnerModel {
    @Published var query = "apple.com"

    func start() {
        guard let q = Validator.host(query) else {
            runner.output = "Некорректный запрос: \(query)\n"
            return
        }
        runner.onLine = nil
        runner.run("/usr/bin/whois", [q], header: "$ whois \(q)")
    }

    func stop() { runner.stop() }
}

struct WhoisView: View {
    @ObservedObject var model: WhoisModel

    var body: some View {
        ToolPage(tool: .whois, subtitle: "Регистрационные данные домена, IP-адреса или AS", report: { model.report }) {
            HStack(spacing: 10) {
                TextField("Домен, IP или ASxxxx", text: $model.query)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 260)
                    .onSubmit { if !model.runner.isRunning { model.start() } }
                RunButton(isRunning: model.runner.isRunning, startTitle: "Запросить", start: model.start, stop: model.stop)
                Spacer()
            }
            ConsoleView(text: model.runner.output)
        }
    }
}
