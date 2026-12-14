import SwiftUI

struct DNSRecord: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let ttl: Int
    let type: String
    let data: String
}

struct DNSServerResult: Identifiable {
    let id = UUID()
    let label: String
    let server: String
    var timeMs: Int?
    var status: String
    var answers: [String]
}

struct DNSResolver: Hashable {
    let label: String
    let address: String   // "" = системный

    static let presets: [DNSResolver] = [
        .init(label: "Системный", address: ""),
        .init(label: "Cloudflare", address: "1.1.1.1"),
        .init(label: "Google", address: "8.8.8.8"),
        .init(label: "Quad9", address: "9.9.9.9"),
        .init(label: "OpenDNS", address: "208.67.222.222"),
        .init(label: "Яндекс", address: "77.88.8.8"),
        .init(label: "AdGuard", address: "94.140.14.14"),
    ]
}

@MainActor
final class DNSModel: ObservableObject {
    @Published var name = "example.com"
    @Published var type = "A"
    @Published var resolver = DNSResolver.presets[0]
    @Published var customServer = ""
    @Published var useCustom = false
    @Published var records: [DNSRecord] = []
    @Published var raw = ""
    @Published var queryTime: String?
    @Published var status: String?
    @Published var running = false
    @Published var compare: [DNSServerResult] = []
    @Published var comparing = false

    static let types = ["A", "AAAA", "CNAME", "MX", "NS", "TXT", "SOA", "PTR", "SRV", "CAA", "DS", "DNSKEY", "ANY"]

    private var server: String? {
        if useCustom {
            let s = customServer.trimmingCharacters(in: .whitespaces)
            return Validator.host(s)
        }
        return resolver.address.isEmpty ? nil : resolver.address
    }

    private func digArgs(name: String, type: String, server: String?, short: Bool) -> [String] {
        var args: [String] = []
        if let server { args.append("@\(server)") }
        // Для PTR по IP-адресу используем -x
        if type == "PTR", Validator.isIPv4(name) || Validator.isIPv6(name) {
            args += ["-x", name]
        } else {
            args += [name, type]
        }
        args += ["+time=3", "+tries=1"]
        if short { args += ["+noall", "+answer", "+comments", "+stats"] }
        return args
    }

    func lookup() async {
        guard let n = Validator.host(name) else {
            status = "Некорректное имя"
            return
        }
        running = true
        let args = digArgs(name: n, type: type, server: server, short: false)
        let r = await Shell.run("/usr/bin/dig", args)
        raw = "$ dig " + args.joined(separator: " ") + "\n\n" + r.output
        let parsed = Self.parse(r.output)
        records = parsed.records
        queryTime = parsed.time.map { "\($0) мс" }
        status = parsed.status ?? (r.status == 0 ? nil : "ошибка (код \(r.status))")
        running = false
    }

    func runCompare() async {
        guard let n = Validator.host(name) else { return }
        comparing = true
        let servers = DNSResolver.presets
        compare = servers.map { DNSServerResult(label: $0.label, server: $0.address.isEmpty ? "системный" : $0.address,
                                                 timeMs: nil, status: "…", answers: []) }
        let t = type
        await withTaskGroup(of: (Int, DNSServerResult).self) { group in
            for (i, s) in servers.enumerated() {
                let args = digArgs(name: n, type: t, server: s.address.isEmpty ? nil : s.address, short: true)
                group.addTask {
                    let r = await Shell.run("/usr/bin/dig", args)
                    let p = DNSModel.parse(r.output)
                    return (i, DNSServerResult(label: s.label,
                                               server: s.address.isEmpty ? "системный" : s.address,
                                               timeMs: p.time,
                                               status: p.status ?? (r.status == 0 ? "OK" : "таймаут"),
                                               answers: p.records.map(\.data)))
                }
            }
            for await (i, res) in group {
                compare[i] = res
            }
        }
        comparing = false
    }

    nonisolated static func parse(_ out: String) -> (records: [DNSRecord], time: Int?, status: String?) {
        var records: [DNSRecord] = []
        var time: Int?
        var status: String?
        var inAnswer = false
        for line in out.split(separator: "\n", omittingEmptySubsequences: false) {
            let s = String(line)
            if let m = s.firstMatch(of: #/Query time: (\d+) msec/#) { time = Int(m.1) }
            if let m = s.firstMatch(of: #/status: ([A-Z]+)/#) { status = String(m.1) }
            if s.hasPrefix(";; ANSWER SECTION:") { inAnswer = true; continue }
            if s.isEmpty || s.hasPrefix(";") { inAnswer = false; continue }
            guard inAnswer else { continue }
            let parts = s.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count >= 5, let ttl = Int(parts[1]) else { continue }
            records.append(DNSRecord(name: parts[0], ttl: ttl, type: parts[3],
                                     data: parts[4...].joined(separator: " ")))
        }
        return (records, time, status)
    }
}

struct DNSView: View {
    @ObservedObject var model: DNSModel
    @State private var tab = 0

    var body: some View {
        ToolPage(tool: .dns, subtitle: "Запросы DNS-записей через dig и сравнение публичных резолверов", report: { model.report }) {
            HStack(spacing: 10) {
                TextField("Домен или IP (для PTR)", text: $model.name)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 220)
                    .onSubmit { go() }
                Picker("Тип", selection: $model.type) {
                    ForEach(DNSModel.types, id: \.self) { Text($0).tag($0) }
                }
                .frame(width: 120)
                Toggle("Свой сервер", isOn: $model.useCustom)
                if model.useCustom {
                    TextField("IP сервера", text: $model.customServer)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 140)
                } else {
                    Picker("Сервер", selection: $model.resolver) {
                        ForEach(DNSResolver.presets, id: \.self) { r in
                            Text(r.address.isEmpty ? r.label : "\(r.label) (\(r.address))").tag(r)
                        }
                    }
                    .frame(width: 230)
                }
                Button {
                    go()
                } label: {
                    Label("Запрос", systemImage: "magnifyingglass")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [])
                .disabled(model.running || model.comparing)
                if model.running || model.comparing { ProgressView().controlSize(.small) }
            }

            Picker("", selection: $tab) {
                Text("Результат").tag(0)
                Text("Сравнение серверов").tag(1)
                Text("Полный вывод dig").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 480)

            switch tab {
            case 0:
                HStack(spacing: 10) {
                    StatCard(title: "Статус", value: model.status ?? "—",
                             color: model.status == "NOERROR" ? .green : (model.status == nil ? .primary : .orange))
                    StatCard(title: "Время ответа", value: model.queryTime ?? "—")
                    StatCard(title: "Записей", value: "\(model.records.count)")
                }
                .frame(maxWidth: 600)
                Table(model.records) {
                    TableColumn("Имя", value: \.name).width(min: 140, ideal: 200)
                    TableColumn("TTL") { r in Text(verbatim: String(r.ttl)) }.width(70)
                    TableColumn("Тип", value: \.type).width(60)
                    TableColumn("Данные") { r in
                        Text(r.data).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    }
                }
            case 1:
                Table(model.compare) {
                    TableColumn("Резолвер", value: \.label).width(110)
                    TableColumn("Адрес", value: \.server).width(130)
                    TableColumn("Время") { r in
                        Text(r.timeMs.map { "\($0) мс" } ?? "—")
                            .foregroundStyle(color(for: r.timeMs))
                    }
                    .width(70)
                    TableColumn("Статус", value: \.status).width(90)
                    TableColumn("Ответ") { r in
                        Text(r.answers.joined(separator: ", "))
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                if model.compare.isEmpty {
                    Text("Нажмите «Запрос», чтобы опросить все резолверы параллельно.")
                        .foregroundStyle(.secondary)
                }
            default:
                ConsoleView(text: model.raw)
            }
        }
    }

    private func go() {
        Task {
            if tab == 1 {
                await model.runCompare()
            } else {
                await model.lookup()
            }
        }
    }

    private func color(for ms: Int?) -> Color {
        guard let ms else { return .secondary }
        return ms < 30 ? .green : ms < 100 ? .orange : .red
    }
}
