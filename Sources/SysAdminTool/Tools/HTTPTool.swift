import SwiftUI
import Security

struct CertInfo: Identifiable {
    let id = UUID()
    let subject: String
    let issuer: String
    let notBefore: Date?
    let notAfter: Date?

    var daysLeft: Int? {
        notAfter.map { Calendar.current.dateComponents([.day], from: Date(), to: $0).day ?? 0 }
    }
}

struct HeaderRow: Identifiable {
    let id = UUID()
    let name: String
    let value: String
}

struct TimingRow: Identifiable {
    let id = UUID()
    let name: String
    let ms: Double
}

private final class ProbeDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    var followRedirects = true
    var redirects: [String] = []
    var trust: SecTrust?
    var metrics: URLSessionTaskMetrics?

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        redirects.append("\(response.statusCode) → \(request.url?.absoluteString ?? "?")")
        completionHandler(followRedirects ? request : nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            trust = challenge.protectionSpace.serverTrust
        }
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        self.metrics = metrics
    }
}

@MainActor
final class HTTPModel: ObservableObject {
    @Published var url = "https://www.apple.com"
    @Published var method = "GET"
    @Published var followRedirects = true
    @Published var running = false

    @Published var status: Int?
    @Published var statusText = ""
    @Published var totalMs: Double?
    @Published var size: Int?
    @Published var httpVersion = ""
    @Published var remoteAddress = ""
    @Published var tlsVersion = ""
    @Published var headers: [HeaderRow] = []
    @Published var certs: [CertInfo] = []
    @Published var timings: [TimingRow] = []
    @Published var redirects: [String] = []
    @Published var error: String?

    func run() async {
        var s = url.trimmingCharacters(in: .whitespaces)
        if !s.contains("://") { s = "https://" + s }
        guard let u = URL(string: s), let scheme = u.scheme, ["http", "https"].contains(scheme), u.host != nil else {
            error = "Некорректный URL"
            return
        }
        running = true
        error = nil
        status = nil; headers = []; certs = []; timings = []; redirects = []
        totalMs = nil; size = nil; httpVersion = ""; remoteAddress = ""; tlsVersion = ""

        var req = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
        req.httpMethod = method
        req.setValue("SysAdminTool/1.0", forHTTPHeaderField: "User-Agent")

        let delegate = ProbeDelegate()
        delegate.followRedirects = followRedirects
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let start = Date()
        do {
            let (data, response) = try await session.data(for: req)
            totalMs = Date().timeIntervalSince(start) * 1000
            size = data.count
            if let h = response as? HTTPURLResponse {
                status = h.statusCode
                statusText = Self.reason(h.statusCode)
                headers = h.allHeaderFields
                    .map { HeaderRow(name: "\($0.key)", value: "\($0.value)") }
                    .sorted { $0.name.lowercased() < $1.name.lowercased() }
            }
        } catch {
            totalMs = Date().timeIntervalSince(start) * 1000
            self.error = error.localizedDescription
        }

        redirects = delegate.redirects
        if let trust = delegate.trust { certs = Self.certificates(trust) }
        if let m = delegate.metrics?.transactionMetrics.last { fillMetrics(m) }
        running = false
    }

    private func fillMetrics(_ m: URLSessionTaskTransactionMetrics) {
        func diff(_ a: Date?, _ b: Date?) -> Double? {
            guard let a, let b else { return nil }
            return b.timeIntervalSince(a) * 1000
        }
        var rows: [TimingRow] = []
        if let v = diff(m.domainLookupStartDate, m.domainLookupEndDate) { rows.append(.init(name: "DNS", ms: v)) }
        if let v = diff(m.connectStartDate, m.secureConnectionStartDate ?? m.connectEndDate) { rows.append(.init(name: "TCP", ms: v)) }
        if let v = diff(m.secureConnectionStartDate, m.secureConnectionEndDate) { rows.append(.init(name: "TLS", ms: v)) }
        if let v = diff(m.requestStartDate, m.responseStartDate) { rows.append(.init(name: "Ожидание (TTFB)", ms: v)) }
        if let v = diff(m.responseStartDate, m.responseEndDate) { rows.append(.init(name: "Загрузка", ms: v)) }
        timings = rows
        httpVersion = m.networkProtocolName ?? ""
        if let a = m.remoteAddress { remoteAddress = a + (m.remotePort.map { ":\($0)" } ?? "") }
        if let v = m.negotiatedTLSProtocolVersion {
            switch v {
            case .TLSv13: tlsVersion = "TLS 1.3"
            case .TLSv12: tlsVersion = "TLS 1.2"
            case .TLSv11: tlsVersion = "TLS 1.1"
            case .TLSv10: tlsVersion = "TLS 1.0"
            default: tlsVersion = "другая"
            }
        }
    }

    static func reason(_ code: Int) -> String {
        let known: [Int: String] = [
            200: "OK", 201: "Created", 202: "Accepted", 204: "No Content", 206: "Partial Content",
            301: "Moved Permanently", 302: "Found", 303: "See Other", 304: "Not Modified",
            307: "Temporary Redirect", 308: "Permanent Redirect",
            400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
            405: "Method Not Allowed", 408: "Request Timeout", 409: "Conflict", 410: "Gone",
            418: "I'm a teapot", 429: "Too Many Requests",
            500: "Internal Server Error", 501: "Not Implemented", 502: "Bad Gateway",
            503: "Service Unavailable", 504: "Gateway Timeout",
        ]
        return known[code] ?? HTTPURLResponse.localizedString(forStatusCode: code).capitalized
    }

    nonisolated static func certificates(_ trust: SecTrust) -> [CertInfo] {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] else { return [] }
        return chain.map { cert in
            let subject = SecCertificateCopySubjectSummary(cert) as String? ?? "?"
            var notBefore: Date?, notAfter: Date?
            var issuer = "?"
            #if os(iOS)
            if let f = CertFields.parse(SecCertificateCopyData(cert) as Data) { notBefore = f.notBefore; notAfter = f.notAfter; issuer = f.commonName ?? f.organization ?? "?" }
            #else
            let keys = [kSecOIDX509V1ValidityNotAfter, kSecOIDX509V1ValidityNotBefore, kSecOIDX509V1IssuerName] as CFArray
            if let vals = SecCertificateCopyValues(cert, keys, nil) as? [String: Any] {
                func date(_ key: CFString) -> Date? {
                    guard let d = vals[key as String] as? [String: Any],
                          let n = d[kSecPropertyKeyValue as String] as? NSNumber else { return nil }
                    return Date(timeIntervalSinceReferenceDate: n.doubleValue)
                }
                notAfter = date(kSecOIDX509V1ValidityNotAfter)
                notBefore = date(kSecOIDX509V1ValidityNotBefore)
                if let d = vals[kSecOIDX509V1IssuerName as String] as? [String: Any],
                   let items = d[kSecPropertyKeyValue as String] as? [[String: Any]] {
                    let cn = items.first { ($0[kSecPropertyKeyLabel as String] as? String) == (kSecOIDCommonName as String) }
                    let org = items.first { ($0[kSecPropertyKeyLabel as String] as? String) == (kSecOIDOrganizationName as String) }
                    issuer = (cn?[kSecPropertyKeyValue as String] as? String)
                        ?? (org?[kSecPropertyKeyValue as String] as? String) ?? "?"
                }
            }
            #endif
            return CertInfo(subject: subject, issuer: issuer, notBefore: notBefore, notAfter: notAfter)
        }
    }
}

struct HTTPView: View {
    @ObservedObject var model: HTTPModel

    var body: some View {
        ToolPage(tool: .http, subtitle: "Код ответа, заголовки, тайминги запроса и цепочка SSL-сертификатов", report: { model.report }) {
            Bar(spacing: 10) {
                Picker("", selection: $model.method) {
                    Text("GET").tag("GET"); Text("HEAD").tag("HEAD")
                }
                .labelsHidden()
                .frame(width: 80)
                TextField("https://example.com", text: $model.url)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await model.run() } }
                Toggle("Следовать редиректам", isOn: $model.followRedirects)
                Button {
                    Task { await model.run() }
                } label: {
                    Label("Проверить", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [])
                .disabled(model.running)
                if model.running { ProgressView().controlSize(.small) }
            }

            if let e = model.error {
                Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    StatGrid(5) {
                        StatCard(title: "Статус", value: model.status.map { "\($0) \(model.statusText)" } ?? "—",
                                 color: statusColor)
                        StatCard(title: "Время", value: model.totalMs.map { "\(Int($0)) мс" } ?? "—")
                        StatCard(title: "Размер", value: model.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "—")
                        StatCard(title: "Протокол", value: model.httpVersion.isEmpty ? "—" : model.httpVersion.uppercased())
                        StatCard(title: "TLS", value: model.tlsVersion.isEmpty ? "—" : model.tlsVersion)
                    }

                    Columns(alignment: .top, spacing: 12) {
                        Card(title: "Тайминги") {
                            if model.timings.isEmpty {
                                Text("—").foregroundStyle(.secondary)
                            }
                            let maxMs = model.timings.map(\.ms).max() ?? 1
                            ForEach(model.timings) { t in
                                HStack {
                                    Text(t.name).frame(width: 130, alignment: .leading).foregroundStyle(.secondary)
                                    GeometryReader { g in
                                        Capsule().fill(Color.accentColor.opacity(0.7))
                                            .frame(width: max(2, g.size.width * t.ms / max(maxMs, 1)))
                                    }
                                    .frame(height: 8)
                                    Text("\(t.ms.fmt()) мс").font(.system(.body, design: .monospaced))
                                        .frame(width: 90, alignment: .trailing)
                                }
                            }
                            if !model.remoteAddress.isEmpty { KVRow(key: "Удалённый адрес", value: model.remoteAddress) }
                        }
                        Card(title: "Редиректы") {
                            if model.redirects.isEmpty {
                                Text("Нет").foregroundStyle(.secondary)
                            }
                            ForEach(model.redirects, id: \.self) { r in
                                Text(r).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            }
                        }
                    }

                    if !model.certs.isEmpty {
                        Card(title: "Цепочка сертификатов") {
                            ForEach(Array(model.certs.enumerated()), id: \.element.id) { i, c in
                                HStack(alignment: .top) {
                                    Image(systemName: i == 0 ? "lock.doc" : "building.columns")
                                        .foregroundStyle(.secondary)
                                        .frame(width: 20)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(c.subject).fontWeight(.semibold).textSelection(.enabled)
                                        Text("Издатель: \(c.issuer)").font(.caption).foregroundStyle(.secondary)
                                        if let from = c.notBefore, let to = c.notAfter {
                                            Text("Действителен: \(from.formatted(date: .abbreviated, time: .omitted)) — \(to.formatted(date: .abbreviated, time: .omitted))")
                                                .font(.caption)
                                        }
                                    }
                                    Spacer()
                                    if let d = c.daysLeft {
                                        Text(d < 0 ? "истёк" : "осталось \(d) дн.")
                                            .font(.callout.bold())
                                            .foregroundStyle(d < 0 ? .red : d < 30 ? .orange : .green)
                                    }
                                }
                                if i < model.certs.count - 1 { Divider() }
                            }
                        }
                    }

                    if !model.headers.isEmpty {
                        Card(title: "Заголовки ответа") {
                            ForEach(model.headers) { h in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(h.name).font(.system(.body, design: .monospaced).bold())
                                        .frame(width: 240, alignment: .leading)
                                    Text(h.value).font(.system(.body, design: .monospaced))
                                        .textSelection(.enabled)
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var statusColor: Color {
        guard let s = model.status else { return .primary }
        switch s {
        case 200..<300: return .green
        case 300..<400: return .blue
        case 400..<500: return .orange
        default: return .red
        }
    }
}
