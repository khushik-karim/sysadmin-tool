import Foundation

/// Поиск по настройкам и сравнение двух устройств. Строка помнит раздел, в котором стоит.
enum ConfigSearch {
    struct Entry: Hashable, Sendable { var n: Int, section: String, text: String }

    /// Тип по настройкам устройства; для «своей команды» — по тексту.
    static func kind(_ k: String, _ text: String) -> String { k == "custom" ? SecurityRules.shared.flatMap { SecurityConfig.detect(text, $0) } ?? "" : k }

    static func entries(_ kind: String, _ text: String) -> [Entry] {
        if kind == "openwrt" {
            var out: [Entry] = [], package = "", block = ""
            for (i, l) in text.components(separatedBy: "\n").enumerated() {
                let t = l.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty { continue }
                if t.hasPrefix("package ") { package = String(t.dropFirst(8)); block = ""; out.append(.init(n: i + 1, section: "", text: t)) }
                else if t.hasPrefix("config ") { block = t; out.append(.init(n: i + 1, section: package, text: t)) }
                else { out.append(.init(n: i + 1, section: block.isEmpty ? package : package + " | " + block, text: t)) }
            }
            return out
        }
        let src = text.components(separatedBy: "\n")
        return SecurityConfig.flatten(kind, text).map { l in
            switch kind {
            case "mikrotik":
                guard !l.text.hasPrefix("#"), let r = l.text.range(of: " | ") else { return .init(n: l.n, section: "", text: l.text) }
                return .init(n: l.n, section: String(l.text[..<r.lowerBound]), text: String(l.text[r.upperBound...]))
            case "cisco", "huawei", "fortigate":
                let t = src[l.n - 1].trimmingCharacters(in: .whitespacesAndNewlines)
                return .init(n: l.n, section: l.text.count > t.count + 3 ? String(l.text.dropLast(t.count + 3)) : "", text: t)
            default: return .init(n: l.n, section: "", text: l.text)
            }
        }
    }

    /// word — целиком: 192.168.1.1 не находит 192.168.1.10.
    static func find(_ q: String, word: Bool, in list: [Entry]) -> [Entry] {
        let q = q.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        func part(_ c: Character?) -> Bool { c.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false }
        return list.filter { e in
            var from = e.text.startIndex
            while let r = e.text.range(of: q, options: .caseInsensitive, range: from..<e.text.endIndex) {
                if !word || !part(r.lowerBound > e.text.startIndex ? e.text[e.text.index(before: r.lowerBound)] : nil) && !part(r.upperBound < e.text.endIndex ? e.text[r.upperBound] : nil) { return true }
                from = e.text.index(after: r.lowerBound)
            }
            return false
        }
    }

    /// Чем отличаются два устройства: порядок строк не важен, строки собраны по разделам.
    static func compare(_ a: [Entry], _ b: [Entry]) -> (lines: [ConfigText.Line], same: Int, onlyA: Int, onlyB: Int) {
        func useful(_ l: [Entry]) -> [Entry] { l.filter { !$0.text.hasPrefix("#") && !ConfigText.isVolatile($0.text) } }
        func key(_ e: Entry) -> String { e.section + "\n" + e.text }
        func rest(_ l: [Entry], without o: [Entry]) -> [Entry] {
            var left = Dictionary(grouping: o, by: key).mapValues(\.count)
            return l.filter { e in if let n = left[key(e)], n > 0 { left[key(e)] = n - 1; return false }; return true }
        }
        let a = useful(a), b = useful(b), x = rest(a, without: b), y = rest(b, without: a)
        let gx = Dictionary(grouping: x, by: \.section), gy = Dictionary(grouping: y, by: \.section)
        var seen = Set<String>(), lines: [ConfigText.Line] = []
        for s in (x + y).map(\.section) where seen.insert(s).inserted {
            lines.append(.init(kind: .gap, text: s.isEmpty ? "общие строки" : s))
            lines += (gx[s] ?? []).map { .init(kind: .del, text: $0.text) } + (gy[s] ?? []).map { .init(kind: .add, text: $0.text) }
        }
        return (lines, a.count - x.count, x.count, y.count)
    }
}
