import Foundation
import Network

/// Замечание проверки безопасности. Уровни: 2 — опасно, 1 — внимание, 0 — к сведению.
struct SecurityFinding: Identifiable {
    let id = UUID()
    var level: Int, title: String, detail: String, advice: String
    /// Постоянное имя: по нему сравнивают с прошлой проверкой и скрывают. «c:» — настройки, остальное — сеть.
    var key = ""
}

/// Правила общие для трёх систем: Resources/security/security.json.
struct SecurityRules: Decodable, Sendable {
    struct Hit: Decodable, Sendable { var level: Int, title: String, advice: String }
    struct Port: Decodable, Sendable { var port: UInt16, level: Int?, title: String, advice: String, send: String?, expect: String?, hit: Hit? }
    struct Web: Decodable, Sendable { var ports: [UInt16], level: Int, title: String, advice: String }
    struct Snmp: Decodable, Sendable { var community: String, level: Int, title: String, advice: String }
    struct Rule: Decodable, Sendable { var id: String, kinds: [String], level: Int, title: String, advice: String, find: String?, only: String?, unless: String? }
    struct Detect: Decodable, Sendable { var kind: String, find: String }
    var ports: [Port], web: Web, snmp: [Snmp], rules: [Rule], detect: [Detect], mask: String

    static let shared: SecurityRules? = Bundle.main.url(forResource: "security", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(SecurityRules.self, from: $0) }
}

/// Проверка сохранённых настроек. К устройствам не подключается.
enum SecurityConfig {
    struct Line { var n: Int, text: String }

    private static func regex(_ p: String) -> NSRegularExpression? { try? NSRegularExpression(pattern: p, options: .caseInsensitive) }
    static func found(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

    /// Настройки в виде плоских строк «раздел | команда» с номерами строк исходного текста.
    static func flatten(_ kind: String, _ text: String) -> [Line] {
        let src = text.components(separatedBy: "\n"); var out: [Line] = []
        func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }
        switch kind {
        case "mikrotik":
            let inline = regex("^(/[a-z0-9 -]+?) ((add|set) .*)$")!
            var path = "", i = 0
            while i < src.count {
                let n = i + 1; var l = src[i]; i += 1
                while l.hasSuffix("\\"), i < src.count { l = String(l.dropLast()) + String(src[i].drop { $0 == " " }); i += 1 }
                l = trim(l)
                if l.isEmpty { continue }
                if l.hasPrefix("#") { out.append(.init(n: n, text: l)) }
                else if l.hasPrefix("/") {
                    if found(inline, l) { out.append(.init(n: n, text: inline.stringByReplacingMatches(in: l, range: NSRange(l.startIndex..., in: l), withTemplate: "$1 | $2"))) } else { path = l }
                } else { out.append(.init(n: n, text: path + " | " + l)) }
            }
        case "cisco", "huawei":
            var stack: [(indent: Int, text: String)] = []
            for (i, l) in src.enumerated() {
                let t = trim(l)
                if t.isEmpty { continue }
                if t.hasPrefix("!") || t == "#" { stack = []; continue }
                let d = l.prefix { $0 == " " }.count
                while let x = stack.last, x.indent >= d { stack.removeLast() }
                stack.append((d, t))
                out.append(.init(n: i + 1, text: stack.map(\.text).joined(separator: " | ")))
            }
        case "fortigate":
            var stack: [String] = []
            for (i, l) in src.enumerated() {
                let t = trim(l)
                if t.isEmpty || t.hasPrefix("#") { continue }
                if t == "next" { if stack.last?.hasPrefix("edit ") == true { stack.removeLast() }; continue }
                if t == "end" { while let x = stack.popLast(), !x.hasPrefix("config ") {}; continue }
                out.append(.init(n: i + 1, text: (stack + [t]).joined(separator: " | ")))
                if t.hasPrefix("config ") || t.hasPrefix("edit ") { stack.append(t) }
            }
        case "openwrt":
            var package = "", open = false
            for (i, l) in src.enumerated() {
                let t = trim(l)
                if t.isEmpty || t.hasPrefix("#") { continue }
                if t.hasPrefix("package ") { package = trim(String(t.dropFirst(8))); open = false }
                else if t.hasPrefix("config ") { out.append(.init(n: i + 1, text: package + " | " + t + " |")); open = true }
                else if open { out[out.count - 1].text += " " + t }
            }
        default:
            for (i, l) in src.enumerated() where !trim(l).isEmpty { out.append(.init(n: i + 1, text: trim(l))) }
        }
        return out
    }

    /// Тип устройства по тексту настроек: для «своей команды».
    static func detect(_ text: String, _ rules: SecurityRules) -> String? {
        let l = text.components(separatedBy: "\n")
        return rules.detect.first { d in regex(d.find).map { r in l.contains { found(r, $0) } } ?? false }?.kind
    }

    static func check(_ kind: String, _ text: String, _ rules: SecurityRules) -> [SecurityFinding] {
        let lines = flatten(kind, text)
        guard let mask = regex(rules.mask) else { return [] }
        func has(_ p: String) -> Bool { regex(p).map { r in lines.contains { found(r, $0.text) } } ?? false }
        return rules.rules.filter { $0.kinds.contains(kind) }.compactMap { r in
            if let o = r.only, !has(o) { return nil }
            if let u = r.unless, has(u) { return nil }
            var detail = "такой защиты в настройках нет"
            if let f = r.find {
                guard let x = regex(f) else { return nil }
                let hits = lines.filter { found(x, $0.text) }
                if hits.isEmpty { return nil }
                detail = hits.prefix(3).map { h in
                    // Пароли и ключи не показываем: отчёт могут переслать.
                    let s = mask.stringByReplacingMatches(in: h.text, range: NSRange(h.text.startIndex..., in: h.text), withTemplate: "$1 •••")
                    return "строка \(h.n): " + (s.count > 160 ? s.prefix(160) + "…" : s)
                }.joined(separator: "\n") + (hits.count > 3 ? "\nи ещё строк: \(hits.count - 3)" : "")
            }
            return SecurityFinding(level: r.level, title: r.title, detail: detail, advice: r.advice, key: "c:" + r.id)
        }
    }
}

/// Проверка одного устройства сети. Пароли не подбираются, настройки не меняются.
enum SecurityProbe {
    private final class Box: @unchecked Sendable {
        let lock = NSLock(); var data = Data(), done = false
    }

    /// Подключиться, отправить строку и прочитать ответ. Байты — в Latin-1, чтобы проверять их выражениями.
    static func talk(_ host: String, _ port: UInt16, send: String?, timeout: Double = 2, limit: Int = 65536, enough: @escaping @Sendable (String) -> Bool = { _ in false }) async -> String {
        guard let p = NWEndpoint.Port(rawValue: port) else { return "" }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp), box = Box()
        return await withCheckedContinuation { cont in
            let finish: @Sendable () -> Void = {
                let s: String? = box.lock.withLock { if box.done { return nil }; box.done = true; return String(data: box.data, encoding: .isoLatin1) ?? "" }
                guard let s else { return }
                conn.cancel(); cont.resume(returning: s)
            }
            @Sendable func read() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { d, _, end, err in
                    let s: String = box.lock.withLock { if let d { box.data.append(d) }; return String(data: box.data, encoding: .isoLatin1) ?? "" }
                    if end || err != nil || s.utf16.count >= limit || enough(s) { finish() } else { read() }
                }
            }
            conn.stateUpdateHandler = { st in
                switch st {
                case .ready:
                    if let d = send?.data(using: .isoLatin1) { conn.send(content: d, completion: .contentProcessed { _ in }) }
                    read()
                case .waiting, .failed: finish()
                default: break
                }
            }
            conn.start(queue: PortProbe.queue)
            PortProbe.queue.asyncAfter(deadline: .now() + timeout) { finish() }
        }
    }

    static func matches(_ p: String, _ s: String) -> Bool { s.range(of: p, options: .regularExpression) != nil }

    /// Есть ли по http:// страница, которая спрашивает пароль. Перенаправление на https — это хорошо.
    static func login(_ host: String, _ port: UInt16) async -> Bool {
        var path = "/"
        for _ in 0..<3 {
            let r = await talk(host, port, send: "GET \(path) HTTP/1.0\r\nHost: \(host)\r\nUser-Agent: SysAdminTool\r\nConnection: close\r\n\r\n", timeout: 3)
            guard r.hasPrefix("HTTP/") else { return false }
            if matches("^HTTP/\\S+ 401", r) && matches("(?im)^WWW-Authenticate: *(Basic|Digest)", r) || matches("(?i)<input[^>]*type=[\"']?password", r) { return true }
            guard matches("^HTTP/\\S+ 30[12378]", r), let m = r.range(of: "(?im)^Location: *[^\\r\\n]+", options: .regularExpression) else { return false }
            guard let next = redirect(String(r[m].drop { $0 != ":" }.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines), host, port) else { return false }
            path = next
        }
        return false
    }

    /// Путь на том же устройстве и порту или nil, если уводят на https или другой адрес.
    static func redirect(_ to: String, _ host: String, _ port: UInt16) -> String? {
        if to.lowercased().hasPrefix("http://") {
            let rest = to.dropFirst(7), i = rest.firstIndex(of: "/") ?? rest.endIndex
            guard [host, "\(host):\(port)"].contains(String(rest[..<i])), port == 80 || rest[..<i].contains(":") else { return nil }
            return i == rest.endIndex ? "/" : String(rest[i...])
        }
        if to.contains("://") || to.hasPrefix("//") { return nil }
        return to.hasPrefix("/") ? to : "/" + to
    }

    static func snmp(_ host: String, _ community: String, port: Int = 161) -> String? {
        for v2 in [true, false] {
            guard let c = try? SnmpClient(host: host, port: port, community: community, v2: v2) else { return nil }
            c.timeout = 0.8; c.tries = 2
            // Любой ответ, даже пустой, значит, что строка подошла.
            do { return try c.get("1.3.6.1.2.1.1.1.0")?.text ?? "" } catch { continue }
        }
        return nil
    }

    static func check(_ host: String, _ port: SecurityRules.Port) async -> SecurityFinding? {
        guard await PortProbe.check(host: host, port: port.port, timeout: 1).0 == .open else { return nil }
        let at = "порт \(port.port)"
        if let e = port.expect, let h = port.hit {
            let r = await talk(host, port.port, send: port.send, enough: { matches(e, $0) })
            if matches(e, r) { return SecurityFinding(level: h.level, title: h.title, detail: at, advice: h.advice, key: "p:\(port.port)!") }
        }
        return port.level.map { SecurityFinding(level: $0, title: port.title, detail: at, advice: port.advice, key: "p:\(port.port)") }
    }

    static func check(_ host: String, web: SecurityRules.Web, port: UInt16) async -> SecurityFinding? {
        guard await PortProbe.check(host: host, port: port, timeout: 1).0 == .open, await login(host, port) else { return nil }
        return SecurityFinding(level: web.level, title: web.title, detail: "http://\(host)" + (port == 80 ? "" : ":\(port)"), advice: web.advice, key: "w:\(port)")
    }

    static func check(_ host: String, snmp: SecurityRules.Snmp) async -> SecurityFinding? {
        // Методы SnmpClient блокируют поток, поэтому не занимаем потоки Swift Concurrency.
        let text: String? = await withCheckedContinuation { c in PortProbe.queue.async { c.resume(returning: Self.snmp(host, snmp.community)) } }
        guard let text else { return nil }
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return SecurityFinding(level: snmp.level, title: snmp.title, detail: "порт 161" + (first.isEmpty ? "" : ", ответ: \(first.prefix(80))"), advice: snmp.advice, key: "s:" + snmp.community)
    }
}
