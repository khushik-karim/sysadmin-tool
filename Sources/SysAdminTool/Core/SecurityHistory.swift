import Foundation

/// Что нашли в прошлый раз и какие замечания пользователь скрыл. Хранится только на этом компьютере.
struct SecurityHistory {
    struct Item: Codable { var level: Int, title: String }
    /// mac отличает устройство от чужого с тем же адресом: ноутбук бывает в разных сетях.
    struct Side: Codable { var at: Date, items: [String: Item], mac = "" }
    /// Сеть и настройки запоминаются отдельно: их можно проверять по одному.
    struct Host: Codable { var name = "", net: Side?, configs: Side? }

    struct Ignored: Codable, Identifiable, Equatable {
        var host: String, key: String, title: String, reason: String, date: Date, mac = ""
        var id: String { Self.id(host, key) + " " + mac }
        func hides(_ h: String, _ mac: String, _ k: String) -> Bool { h == host && k == key && (isConfig(k) || same(mac, self.mac)) }
        static func id(_ host: String, _ key: String) -> String { host + " " + key }
    }

    struct Fixed: Identifiable {
        var host: String, name: String, title: String, level: Int, key: String
        let id = UUID()
        var how: String {
            if isConfig(key) { return "в новой копии настроек этого нет" }
            if key.hasPrefix("s:") { return "эта строка больше не подходит" }
            if key.hasPrefix("w:") { return "страница входа по http больше не открывается" }
            return key.hasSuffix("!") ? "без пароля больше не отвечает" : "служба больше не отвечает"
        }
    }

    /// Сравнение с прошлой проверкой. Устройства, которых сейчас нет в сети, сюда не попадают.
    struct Diff { var since: Date, fixed: [Fixed], fresh: Set<String>, same: Int }

    var hosts: [String: Host]

    static func isConfig(_ key: String) -> Bool { key.hasPrefix("c:") }
    static func same(_ a: String, _ b: String) -> Bool { a.isEmpty || b.isEmpty || a == b }

    /// Сравнить и запомнить. net и configs — адреса, проверенные сейчас до конца. nil — раньше их не проверяли.
    mutating func update(_ found: [(host: String, name: String, mac: String, findings: [SecurityFinding])], net: Set<String>, configs: Set<String>, ignored: Set<String>, now: Date = Date()) -> Diff? {
        var diff = Diff(since: .distantPast, fixed: [], fresh: [], same: 0), compared = false
        for d in found {
            var h = hosts[d.host] ?? Host()
            if !d.name.isEmpty { h.name = d.name }
            for config in [true, false] where (config ? configs : net).contains(d.host) {
                let cur = d.findings.filter { Self.isConfig($0.key) == config }
                if let old = config ? h.configs : h.net, config || Self.same(old.mac, d.mac) {
                    compared = true
                    diff.since = max(diff.since, old.at)
                    let keys = Set(cur.map(\.key))
                    // «Порт открыт» и «открыт без пароля» («!») — одна служба: ухудшение не «исправлено», улучшение не «новое».
                    diff.fixed += old.items.filter { !keys.contains($0.key) && !keys.contains($0.key + "!") }.sorted { ($1.value.level, $0.key) < ($0.value.level, $1.key) }
                        .map { Fixed(host: d.host, name: h.name, title: $0.value.title, level: $0.value.level, key: $0.key) }
                    for k in keys where !ignored.contains(Ignored.id(d.host, k)) {
                        if old.items[k] == nil, old.items[k + "!"] == nil { diff.fresh.insert(Ignored.id(d.host, k)) } else { diff.same += 1 }
                    }
                }
                let side = Side(at: now, items: Dictionary(cur.map { ($0.key, Item(level: $0.level, title: $0.title)) }) { a, _ in a }, mac: config ? "" : d.mac)
                if config { h.configs = side } else { h.net = side }
            }
            hosts[d.host] = h
        }
        // Год не виденные устройства забываем.
        hosts = hosts.filter { max($0.value.net?.at ?? .distantPast, $0.value.configs?.at ?? .distantPast) > now.addingTimeInterval(-365 * 86400) }
        return compared ? diff : nil
    }
}
