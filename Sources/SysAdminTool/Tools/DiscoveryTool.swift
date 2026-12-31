import SwiftUI
import Darwin

/// Найденный сервис: Bonjour (mDNS) или UPnP (SSDP).
struct FoundService: Identifiable, Hashable {
    enum Source: String { case bonjour = "Bonjour", ssdp = "UPnP" }
    var id: String { "\(source.rawValue)|\(type)|\(name)|\(ip)" }
    let source: Source
    var name: String
    var type: String          // _http._tcp или ST/модель для UPnP
    var host: String = ""
    var ip: String = ""
    var port: Int = 0
    var details: String = ""  // TXT-записи / производитель и модель

    var typeTitle: String { ServiceTypes.title(type) }
    var sortIP: UInt32 { IPv4Calc.parse(ip) ?? UInt32.max }
    var webScheme: String? {
        if type.hasPrefix("_https.") { return "https" }
        if type.hasPrefix("_http.") || source == .ssdp { return "http" }
        return nil
    }
}

enum ServiceTypes {
    /// Распространённые типы: ищем их сразу, не дожидаясь перечисления.
    static let seeds = [
        "_http._tcp.", "_https._tcp.", "_ssh._tcp.", "_sftp-ssh._tcp.", "_smb._tcp.", "_afpovertcp._tcp.",
        "_ipp._tcp.", "_ipps._tcp.", "_printer._tcp.", "_pdl-datastream._tcp.", "_uscan._tcp.", "_scanner._tcp.",
        "_airplay._tcp.", "_raop._tcp.", "_googlecast._tcp.", "_spotify-connect._tcp.", "_hap._tcp.",
        "_homekit._tcp.", "_companion-link._tcp.", "_device-info._tcp.", "_workstation._tcp.", "_rfb._tcp.",
        "_adisk._tcp.", "_nfs._tcp.", "_ftp._tcp.", "_webdav._tcp.", "_daap._tcp.", "_matter._tcp.",
        "_meshcop._udp.", "_mqtt._tcp.", "_home-assistant._tcp.", "_hue._tcp.", "_sonos._tcp.", "_esphomelib._tcp.",
        "_rdlink._tcp.", "_sleep-proxy._udp.", "_amzn-wplay._tcp.", "_androidtvremote2._tcp.",
    ]

    static let names: [String: String] = [
        "_http": "Веб (HTTP)", "_https": "Веб (HTTPS)", "_ssh": "SSH", "_sftp-ssh": "SFTP", "_smb": "Общие файлы (SMB)",
        "_afpovertcp": "Общие файлы (AFP)", "_ipp": "Принтер (IPP)", "_ipps": "Принтер (IPPS)", "_printer": "Принтер (LPD)",
        "_pdl-datastream": "Принтер (RAW 9100)", "_uscan": "Сканер (eSCL)", "_scanner": "Сканер",
        "_airplay": "AirPlay", "_raop": "AirPlay-аудио", "_googlecast": "Chromecast / Google Cast",
        "_spotify-connect": "Spotify Connect", "_hap": "HomeKit", "_homekit": "HomeKit", "_companion-link": "Устройство Apple",
        "_device-info": "Сведения об устройстве", "_workstation": "Компьютер", "_rfb": "Экран (VNC)",
        "_adisk": "Time Machine", "_nfs": "NFS", "_ftp": "FTP", "_webdav": "WebDAV", "_daap": "Медиатека iTunes",
        "_matter": "Matter", "_meshcop": "Thread (граничный маршрутизатор)", "_mqtt": "MQTT", "_home-assistant": "Home Assistant",
        "_hue": "Philips Hue", "_sonos": "Sonos", "_esphomelib": "ESPHome", "_rdlink": "Удалённый рабочий стол",
        "_sleep-proxy": "Bonjour Sleep Proxy", "_amzn-wplay": "Amazon Fire TV", "_androidtvremote2": "Android TV",
        "_airport": "AirPort", "_touch-able": "Пульт Apple TV", "_mediaremotetv": "Пульт Apple TV", "_apple-mobdev2": "iPhone/iPad (синхронизация)",
        "_remotepairing": "Устройство Apple", "_rdp": "Удалённый рабочий стол (RDP)", "_dacp": "Пульт iTunes",
        "_teamviewer": "TeamViewer", "_elg": "Elgato", "_miio": "Xiaomi", "_viziocast": "Vizio Cast",
    ]

    static func title(_ type: String) -> String {
        let key = String(type.split(separator: ".").first ?? "")
        return names[key] ?? key.replacingOccurrences(of: "_", with: "")
    }
}

/// Bonjour через NetServiceBrowser: сначала перечисляем типы сервисов в сети, затем экземпляры и их адреса.
@MainActor
final class BonjourScanner: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    var onFound: (FoundService) -> Void = { _ in }
    private var typeBrowser: NetServiceBrowser?
    private var browsers: [String: NetServiceBrowser] = [:]
    private var pending: [NetService] = []

    func start() {
        let tb = NetServiceBrowser()
        tb.delegate = self
        tb.searchForServices(ofType: "_services._dns-sd._udp.", inDomain: "local.")
        typeBrowser = tb
        ServiceTypes.seeds.forEach(browse)
    }

    func stop() {
        typeBrowser?.stop()
        browsers.values.forEach { $0.stop() }
        pending.forEach { $0.stop() }
        browsers = [:]
        pending = []
        typeBrowser = nil
    }

    private func browse(_ type: String) {
        guard browsers[type] == nil else { return }
        let b = NetServiceBrowser()
        b.delegate = self
        b.searchForServices(ofType: type, inDomain: "local.")
        browsers[type] = b
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        // Для перечисления типов: name = "_http", type = "_tcp.local."
        let name = service.name, type = service.type
        MainActor.assumeIsolated {
            if browser === typeBrowser {
                let proto = type.split(separator: ".").first.map(String.init) ?? "_tcp"
                browse("\(name).\(proto).")
            } else {
                service.delegate = self
                pending.append(service)
                service.resolve(withTimeout: 5)
            }
        }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        MainActor.assumeIsolated {
            var ip = ""
            for d in sender.addresses ?? [] {
                if let a = Self.ipv4(d) { ip = a; break }
            }
            var txt: [String] = []
            if let data = sender.txtRecordData() {
                for (k, v) in NetService.dictionary(fromTXTRecord: data).sorted(by: { $0.key < $1.key }) {
                    let value = String(decoding: v, as: UTF8.self)
                    if !k.isEmpty, txt.count < 8 { txt.append(value.isEmpty ? k : "\(k)=\(value.prefix(40))") }
                }
            }
            onFound(FoundService(source: .bonjour, name: sender.name, type: sender.type,
                                 host: (sender.hostName ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ".")),
                                 ip: ip, port: sender.port, details: txt.joined(separator: "  ")))
            sender.stop()
        }
    }

    nonisolated func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {}

    nonisolated static func ipv4(_ data: Data) -> String? {
        data.withUnsafeBytes { raw -> String? in
            guard let sa = raw.baseAddress?.assumingMemoryBound(to: sockaddr.self), sa.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
            var addr = raw.load(as: sockaddr_in.self).sin_addr
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &addr, &buf, socklen_t(buf.count))
            return buf.asString
        }
    }
}

/// UPnP/DLNA: M-SEARCH на 239.255.255.250:1900, ответы собираем несколько секунд.
enum SSDP {
    struct Reply { let ip: String; let headers: [String: String] }

    static func search(seconds: Double = 3) -> [Reply] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var tv = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var ttl: UInt8 = 2
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))

        var dst = sockaddr_in()
        dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dst.sin_family = sa_family_t(AF_INET)
        dst.sin_port = in_port_t(1900).bigEndian
        inet_pton(AF_INET, "239.255.255.250", &dst.sin_addr)
        let msg = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: ssdp:all\r\nUSER-AGENT: macOS/14 UPnP/1.1 SysAdminTool/1.2\r\n\r\n"
        func send() {
            _ = msg.withCString { p in
                withUnsafePointer(to: &dst) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, p, strlen(p), 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                }
            }
        }
        send()
        var out: [Reply] = []
        let deadline = Date().addingTimeInterval(seconds)
        var sends = 1
        var buf = [UInt8](repeating: 0, count: 4096)
        while Date() < deadline {
            if sends < 3, Date() > deadline.addingTimeInterval(-seconds * Double(3 - sends) / 3) { send(); sends += 1 }
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) }
            }
            guard n > 0 else { continue }
            var a = from.sin_addr
            var ipb = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &a, &ipb, socklen_t(ipb.count))
            var headers: [String: String] = [:]
            for line in String(decoding: buf[0..<n], as: UTF8.self).components(separatedBy: "\r\n").dropFirst() {
                guard let c = line.firstIndex(of: ":") else { continue }
                headers[line[..<c].trimmingCharacters(in: .whitespaces).uppercased()] = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
            }
            out.append(Reply(ip: ipb.asString, headers: headers))
        }
        return out
    }

    /// Описание устройства (XML по LOCATION). Загружаем только с того же частного адреса, что ответил.
    static func describe(location: String, ip: String) async -> (name: String, details: String, port: Int)? {
        guard let u = URL(string: location), u.host == ip, NetInfo.isPrivateIPv4(ip),
              u.scheme == "http" || u.scheme == "https" else { return nil }
        var req = URLRequest(url: u, timeoutInterval: 3)
        req.setValue("SysAdminTool/1.2 UPnP", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession(configuration: .ephemeral).data(for: req), data.count < 512_000 else { return nil }
        let xml = String(decoding: data, as: UTF8.self)
        func tag(_ t: String) -> String {
            guard let r = xml.range(of: "<\(t)>"), let e = xml.range(of: "</\(t)>", range: r.upperBound..<xml.endIndex) else { return "" }
            return String(xml[r.upperBound..<e.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let name = tag("friendlyName")
        let parts = [tag("manufacturer"), tag("modelName"), tag("modelNumber")].filter { !$0.isEmpty }
        var details = parts.joined(separator: " ")
        let type = tag("deviceType").split(separator: ":").dropLast().last.map(String.init) ?? ""
        if !type.isEmpty { details = "\(type) · " + details }
        return (name, details, u.port ?? (u.scheme == "https" ? 443 : 80))
    }
}

@MainActor
final class DiscoveryModel: ObservableObject {
    @Published var services: [FoundService] = []
    @Published var running = false
    @Published var status: String?
    @Published var filter = ""
    @Published var sortOrder = [KeyPathComparator(\FoundService.sortIP)]

    private let bonjour = BonjourScanner()
    private var task: Task<Void, Never>?

    var visible: [FoundService] {
        let f = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let list = f.isEmpty ? services : services.filter {
            "\($0.name) \($0.typeTitle) \($0.type) \($0.ip) \($0.host) \($0.details)".lowercased().contains(f)
        }
        return list.sorted(using: sortOrder)
    }

    var deviceCount: Int { Set(services.map { $0.ip.isEmpty ? $0.host : $0.ip }).count }

    func start() {
        guard !running else { return }
        services = []
        running = true
        status = "Поиск через Bonjour и UPnP…"
        bonjour.onFound = { [weak self] s in self?.add(s) }
        bonjour.start()
        task = Task {
            let replies = await Task.detached { SSDP.search(seconds: 3.5) }.value
            // Один ответ на устройство: группируем по LOCATION.
            var byLocation: [String: SSDP.Reply] = [:]
            for r in replies { byLocation[r.headers["LOCATION"] ?? r.ip] = byLocation[r.headers["LOCATION"] ?? r.ip] ?? r }
            await withTaskGroup(of: FoundService?.self) { g in
                for (loc, r) in byLocation {
                    g.addTask {
                        let info = await SSDP.describe(location: loc, ip: r.ip)
                        let server = r.headers["SERVER"] ?? ""
                        return FoundService(source: .ssdp, name: info?.name.isEmpty == false ? info!.name : (server.isEmpty ? "UPnP-устройство" : server),
                                            type: "UPnP", host: "", ip: r.ip, port: info?.port ?? URL(string: loc)?.port ?? 0,
                                            details: info?.details.isEmpty == false ? info!.details : server)
                    }
                }
                for await s in g { if let s { self.add(s) } }
            }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self.finish() }
        }
    }

    func stop() {
        task?.cancel()
        finish()
    }

    private func finish() {
        bonjour.stop()
        running = false
        status = services.isEmpty
            ? "Ничего не найдено. Проверьте разрешение «Локальная сеть» для приложения в настройках конфиденциальности."
            : "Найдено сервисов: \(services.count) на \(deviceCount) устройствах"
    }

    private func add(_ s: FoundService) {
        if let i = services.firstIndex(where: { $0.id == s.id }) { services[i] = s } else { services.append(s) }
        if running { status = "Найдено сервисов: \(services.count)…" }
    }

    var report: Report {
        guard !services.isEmpty else { return Report() }
        var r = Report("Bonjour и UPnP")
        let groups = Dictionary(grouping: services) { $0.ip.isEmpty ? $0.host : $0.ip }
        r.metrics([RMetric("Устройств", "\(groups.count)"), RMetric("Сервисов", "\(services.count)")])
        if let s = status { r.text(s) }
        var rows: [[RCell]] = []
        for key in groups.keys.sorted(by: { (IPv4Calc.parse($0) ?? .max) < (IPv4Calc.parse($1) ?? .max) }) {
            let list = groups[key]!.sorted { $0.typeTitle < $1.typeTitle }
            let host = list.first { !$0.host.isEmpty }?.host ?? ""
            for (i, s) in list.enumerated() {
                rows.append([RCell(i == 0 ? key + (host.isEmpty || host == key ? "" : "\n\(host)") : "", mono: true),
                             RCell(s.typeTitle, .accent), RCell(s.name), RCell(s.port > 0 ? "\(s.port)" : "—"),
                             RCell(s.source.rawValue, .muted), RCell(s.details)])
            }
        }
        r.table(["Устройство", "Сервис", "Имя", ">Порт", "Источник", "Подробности"], rows)
        return r
    }
}

struct DiscoveryView: View {
    @ObservedObject var model: DiscoveryModel

    var body: some View {
        ToolPage(tool: .discovery, subtitle: "Принтеры, AirPlay, Chromecast, NAS, умный дом и другие сервисы: Bonjour (mDNS) и UPnP (SSDP)",
                 report: { model.report }) {
            Bar {
                RunButton(isRunning: model.running, startTitle: "Найти сервисы", start: model.start, stop: model.stop)
                if model.running { ProgressView().controlSize(.small) }
                TextField("Фильтр", text: $model.filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                Spacer()
                Text(Platform.menuHint).font(.caption).foregroundStyle(.secondary)
            }
            if let s = model.status { Text(s).foregroundStyle(.secondary) }
            Bar(spacing: 10) {
                StatCard(title: "Сервисов", value: "\(model.services.count)", icon: "square.stack.3d.up")
                StatCard(title: "Устройств", value: "\(model.deviceCount)", icon: "desktopcomputer")
                StatCard(title: "Bonjour", value: "\(model.services.filter { $0.source == .bonjour }.count)", icon: "bonjour")
                StatCard(title: "UPnP", value: "\(model.services.filter { $0.source == .ssdp }.count)", icon: "tv")
            }
            if Platform.isPhone { Text("На \(Platform.deviceWord) поиск UPnP может ничего не найти: Apple не даёт программам рассылать запросы всей сети. Bonjour работает.").font(.caption).foregroundStyle(.secondary) }
            Table(model.visible, sortOrder: $model.sortOrder) {
                TableColumn("Имя", value: \.name) { s in
                    Text(s.name).lineLimit(1).help(s.name).textSelection(.enabled)
                }
                .width(min: 120, ideal: 180)
                TableColumn("Сервис", value: \.typeTitle) { s in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(s.typeTitle)
                        Text(s.source == .ssdp ? "UPnP / SSDP" : s.type).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .width(min: 110, ideal: 150)
                TableColumn("Адрес", value: \.sortIP) { s in
                    Text(s.ip.isEmpty ? "—" : (s.port > 0 ? "\(s.ip):\(s.port)" : s.ip))
                        .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }
                .width(min: 120, ideal: 145)
                TableColumn("Хост", value: \.host) { s in Text(s.host).lineLimit(1).help(s.host) }
                    .width(min: 70, ideal: 120)
                TableColumn("Подробности", value: \.details) { s in
                    Text(s.details).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(s.details)
                }
                .width(min: 80, ideal: 160)
            }
            .contextMenu(forSelectionType: FoundService.ID.self) { ids in
                if let id = ids.first, let s = model.services.first(where: { $0.id == id }), !s.ip.isEmpty {
                    DeviceMenu(ip: s.ip, name: s.host.isEmpty ? s.name : s.host, port: s.port, scheme: s.webScheme)
                }
            }
            Text("Поиск идёт около 8 секунд. Сервисы видны только в своём сегменте сети (multicast не проходит через роутеры). Для работы нужно разрешение «Локальная сеть».")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
