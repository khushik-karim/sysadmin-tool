import Foundation

/// Разбор и сравнение настроек сетевого оборудования.
enum ConfigText {
    /// Перевод строк, управляющие последовательности терминала и пробелы в конце строк — не настройки.
    static func clean(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
        let l = t.components(separatedBy: "\n").map { $0.replacingOccurrences(of: "[ \\t\\u0000]+$", with: "", options: .regularExpression) }
        guard let a = l.firstIndex(where: { !$0.isEmpty }), let b = l.lastIndex(where: { !$0.isEmpty }) else { return "" }
        return l[a...b].joined(separator: "\n") + "\n"
    }

    /// Строки, которые меняются сами: время выгрузки, размер, поправка часов.
    private static let volatile = try! NSRegularExpression(pattern: "^(# .* by RouterOS|Building configuration|Current configuration ?:|! Last configuration change at|! NVRAM config last updated|!Time:|ntp clock-period|## Last commit:|#conf_file_ver=)", options: .caseInsensitive)

    static func lines(_ s: String) -> [String] {
        var l = s.components(separatedBy: "\n")
        if l.last == "" { l.removeLast() }
        return l.filter { !isVolatile($0) }
    }

    static func isVolatile(_ s: String) -> Bool { volatile.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

    private static let refusal = try! NSRegularExpression(pattern: "^\\s*(% ?(invalid|unknown|incomplete|ambiguous|authorization|unrecognized)|bad command|syntax error|expected |error:|unknown action|command fail|.*(command )?not found$|.*permission denied)", options: .caseInsensitive)

    /// Вместо настроек пришёл отказ: такую копию сохранять нельзя.
    static func problem(_ text: String, custom: Bool) -> String? {
        let l = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if l.isEmpty { return "устройство ничего не ответило" }
        if let e = l.prefix(3).first(where: { refusal.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }) { return "устройство отказало: \(e.prefix(120))" }
        // Постраничный вывод обрывается на первой странице.
        if l.contains(where: { $0.range(of: "^-+ ?\\(?more.*-+$", options: [.regularExpression, .caseInsensitive]) != nil }) { return "устройство выводит настройки постранично: отключите это для пользователя" }
        if !custom, l.count < 3 { return "ответ не похож на настройки: \(l[0].prefix(120))" }
        return nil
    }

    /// Cisco и Huawei рвут связь сразу после вывода. Копия цела, если дошла последняя строка.
    static func finished(_ text: String) -> Bool { ["end", "return"].contains(text.split(separator: "\n").last?.trimmingCharacters(in: .whitespaces) ?? "") }

    struct Line: Equatable { enum Kind { case same, add, del, gap }; var kind: Kind; var text: String }

    /// Построчное сравнение: наибольшая общая подпоследовательность.
    static func diff(_ a: [String], _ b: [String]) -> [Line] {
        var p = 0
        while p < a.count, p < b.count, a[p] == b[p] { p += 1 }
        var q = 0
        while q < a.count - p, q < b.count - p, a[a.count - 1 - q] == b[b.count - 1 - q] { q += 1 }
        let x = Array(a[p..<(a.count - q)]), y = Array(b[p..<(b.count - q)]), n = x.count, m = y.count
        var out = a[..<p].map { Line(kind: .same, text: $0) }
        if n > 0, m > 0, n * m <= 9_000_000 {
            var t = [Int32](repeating: 0, count: (n + 1) * (m + 1))
            for i in stride(from: n - 1, through: 0, by: -1) { for j in stride(from: m - 1, through: 0, by: -1) {
                t[i * (m + 1) + j] = x[i] == y[j] ? t[(i + 1) * (m + 1) + j + 1] + 1 : max(t[(i + 1) * (m + 1) + j], t[i * (m + 1) + j + 1])
            } }
            var i = 0, j = 0
            while i < n || j < m {
                if i < n, j < m, x[i] == y[j] { out.append(Line(kind: .same, text: x[i])); i += 1; j += 1 }
                else if i < n, j == m || t[(i + 1) * (m + 1) + j] >= t[i * (m + 1) + j + 1] { out.append(Line(kind: .del, text: x[i])); i += 1 }
                else { out.append(Line(kind: .add, text: y[j])); j += 1 }
            }
        } else { out += x.map { Line(kind: .del, text: $0) } + y.map { Line(kind: .add, text: $0) } }
        return out + a[(a.count - q)...].map { Line(kind: .same, text: $0) }
    }

    /// Изменения и по 3 строки вокруг, остальное свёрнуто.
    static func hunks(_ d: [Line], around: Int = 3) -> [Line] {
        var keep = [Bool](repeating: false, count: d.count)
        for (i, l) in d.enumerated() where l.kind != .same { for k in max(0, i - around)...min(d.count - 1, i + around) { keep[k] = true } }
        var out: [Line] = [], skipped = 0
        func gap() { if skipped > 0 { out.append(Line(kind: .gap, text: "… без изменений строк: \(skipped)")); skipped = 0 } }
        for (i, l) in d.enumerated() { if keep[i] { gap(); out.append(l) } else { skipped += 1 } }
        if !out.isEmpty { gap() }
        return out
    }

    static func counts(_ d: [Line]) -> (add: Int, del: Int) { (d.filter { $0.kind == .add }.count, d.filter { $0.kind == .del }.count) }
}
