import Foundation

/// Список узлов мониторинга в CSV: одинаковый формат на macOS, Windows и Android.
/// Читает также простой список адресов (по одному в строке) и файлы, пересохранённые в Excel.
enum MonitorList {
    struct Row: Equatable {
        var kind: MonitorTarget.Kind
        var address: String
        var port = 0
        var comment: String?
        var group: String?
        /// Адрес узла, от которого зависит этот.
        var parent: String?
        /// Пауза без срока: есть только в резервной копии.
        var paused = false
        /// Своё правило уведомлений: тоже только в резервной копии.
        var rule: AlertRule?
    }

    struct Parsed {
        var rows: [Row] = []
        var errors: [String] = []
    }

    static let maxRows = 1000
    static let maxBytes = 2_000_000

    // MARK: Запись

    static func export(_ rows: [Row]) -> Data {
        func q(_ s: String) -> String {
            let special = s.contains { ";,\"\t\n".contains($0) } || s.first == " " || s.last == " " || s.first == "#"
            return special ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
        }
        var lines = ["Тип;Адрес;Порт;Комментарий;Группа;Зависит от"]
        for r in rows {
            let kind = switch r.kind { case .ping: "Ping"; case .tcp: "TCP"; case .http: "HTTP" }
            lines.append([kind, q(r.address), r.port > 0 ? "\(r.port)" : "", q(r.comment ?? ""), q(r.group ?? ""), q(r.parent ?? "")].joined(separator: ";"))
        }
        // BOM нужен Excel, чтобы узнать UTF-8.
        return Data([0xEF, 0xBB, 0xBF]) + Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    // MARK: Чтение

    /// UTF-8, UTF-16 с меткой или Windows-1251 (так сохраняет русский Excel).
    static func decode(_ d: Data) -> String {
        let b = [UInt8](d.prefix(3))
        var s: String
        if b.starts(with: [0xFF, 0xFE]) || b.starts(with: [0xFE, 0xFF]) {
            s = String(data: d, encoding: .utf16) ?? ""
        } else {
            s = String(data: b == [0xEF, 0xBB, 0xBF] ? d.dropFirst(3) : d, encoding: .utf8) ?? String(data: d, encoding: .windowsCP1251) ?? ""
        }
        if s.hasPrefix("\u{FEFF}") { s.removeFirst() }
        return s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// Разбор CSV с кавычками: номер строки файла и ячейки.
    private static func cells(_ text: String) -> [(line: Int, cells: [String])] {
        let chars = Array(text.unicodeScalars)
        // Разделитель — самый частый в первой непустой строке (вне кавычек).
        var counts: [Unicode.Scalar: Int] = [:]
        var quoted = false, seen = false
        for c in chars {
            if c == "\"" { quoted.toggle() }
            if !quoted {
                if c == "\n" { if seen { break } else { continue } }
                counts[c, default: 0] += 1
            }
            if c != " " { seen = true }
        }
        var sep: Unicode.Scalar = ";"
        for c in [";", "\t", ","] as [Unicode.Scalar] where counts[c, default: 0] > counts[sep, default: 0] { sep = c }

        var out: [(Int, [String])] = []
        var row: [String] = [], cell = String.UnicodeScalarView(), line = 1, start = 1, i = 0
        quoted = false
        func trimmed() -> String { String(cell).trimmingCharacters(in: .whitespacesAndNewlines) }
        func endRow() {
            row.append(trimmed())
            if row.contains(where: { !$0.isEmpty }) { out.append((start, row)) }
            row = []
            cell = .init()
        }
        while i < chars.count {
            let c = chars[i]
            if c == "\n" { line += 1 }
            if quoted {
                if c == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" { cell.append(c); i += 1 } else { quoted = false }
                } else { cell.append(c) }
            } else if c == "\"", trimmed().isEmpty {
                quoted = true
                cell = .init()
            } else if c == sep {
                row.append(trimmed())
                cell = .init()
            } else if c == "\n" {
                endRow()
                start = line
            } else { cell.append(c) }
            i += 1
        }
        endRow()
        return out
    }

    private enum Column { case kind, address, port, comment, group, parent }
    private static let names: [String: Column] = [
        "тип": .kind, "type": .kind, "проверка": .kind,
        "адрес": .address, "address": .address, "host": .address, "ip": .address, "узел": .address,
        "порт": .port, "port": .port,
        "комментарий": .comment, "comment": .comment, "описание": .comment, "имя": .comment, "name": .comment,
        "группа": .group, "group": .group,
        "зависит от": .parent, "depends on": .parent, "parent": .parent,
    ]

    private static func kind(_ s: String) -> MonitorTarget.Kind? {
        let k = s.lowercased()
        if k == "ping" || k == "icmp" { return .ping }
        if k == "tcp" || k == "tcp-порт" { return .tcp }
        if k == "http" || k == "https" || k == "http(s)" { return .http }
        return nil
    }

    static func parse(_ data: Data) -> Parsed {
        var result = Parsed()
        guard data.count <= maxBytes else { result.errors.append("Файл слишком большой для списка узлов"); return result }
        var table = cells(decode(data)).filter { !$0.cells[0].hasPrefix("#") }
        guard let first = table.first else { return result }
        var header: [Column?]?
        if first.cells.contains(where: { names[$0.lowercased()] == .address }) {
            header = first.cells.map { names[$0.lowercased()] }
            table.removeFirst()
        }
        for (line, cells) in table {
            if result.rows.count >= maxRows { result.errors.append("Строка \(line) и далее: больше \(maxRows) узлов не загружается"); break }
            // Без заголовка: «тип, адрес, порт, комментарий, группа» или «адрес, комментарий, группа».
            let columns = header ?? (kind(cells[0]) != nil ? [.kind, .address, .port, .comment, .group, .parent] : [.address, .comment, .group])
            var v: [Column: String] = [:]
            for (c, s) in zip(columns, cells) { if let c, !s.isEmpty, v[c] == nil { v[c] = s } }
            func fail(_ s: String) { result.errors.append("Строка \(line): \(s)") }

            guard var address = v[.address] else { fail("нет адреса"); continue }
            var portText = v[.port]
            // «узел:порт» — ровно одно двоеточие и цифры после него (не IPv6).
            let parts = address.split(separator: ":", omittingEmptySubsequences: false)
            let hostPort = parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty && parts[1].allSatisfy { $0.isASCII && $0.isNumber }
            let k: MonitorTarget.Kind
            if let t = v[.kind] {
                guard let known = kind(t) else { fail("неизвестный тип «\(t.prefix(30))»"); continue }
                k = known
            } else {
                k = address.contains("://") ? .http : hostPort || portText != nil ? .tcp : .ping
            }
            if k == .tcp, portText == nil, hostPort {
                address = String(parts[0])
                portText = String(parts[1])
            }
            let port = k == .tcp ? Int(portText ?? "") ?? 0 : 0
            if let p = MonitorModel.problem(k, address, port) { fail(p); continue }
            if k != .http, let h = Validator.host(address) { address = h }
            result.rows.append(Row(kind: k, address: address, port: port,
                                   comment: v[.comment].flatMap { MonitorTarget.clean($0) }, group: v[.group].flatMap { MonitorTarget.cleanGroup($0) }, parent: v[.parent]))
        }
        return result
    }

    /// Итог загрузки для пользователя.
    static func summary(added: Int, updated: Int, same: Int, lost: Int, errors: [String]) -> String {
        if added + updated + same == 0, errors.isEmpty { return "В файле нет узлов." }
        var s = ["Добавлено: \(added)"]
        if updated > 0 { s.append("Обновлены комментарий, группа или зависимость: \(updated)") }
        if same > 0 { s.append("Уже были в списке: \(same)") }
        if lost > 0 { s.append("Не найден узел из столбца «Зависит от»: \(lost)") }
        if !errors.isEmpty {
            s.append("Пропущено: \(errors.count)")
            s += errors.prefix(5)
            if errors.count > 5 { s.append("…и ещё \(errors.count - 5)") }
        }
        return s.joined(separator: "\n")
    }
}
