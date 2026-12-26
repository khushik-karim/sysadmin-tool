import Foundation

// Отчёт инструмента: итоги-карточки, таблицы, графики и выводы.
// Из одного отчёта получаются текст (копирование, TXT), HTML и PDF.

enum RTone: String { case plain, good, warn, bad, accent, muted }

struct RCell: ExpressibleByStringLiteral {
    var text: String
    var tone: RTone = .plain
    var mono = false
    init(_ text: String, _ tone: RTone = .plain, mono: Bool = false) { self.text = text; self.tone = tone; self.mono = mono }
    init(stringLiteral v: String) { text = v }
}

struct RMetric {
    var label: String
    var value: String
    var tone: RTone = .plain
    var note: String? = nil
    init(_ label: String, _ value: String, _ tone: RTone = .plain, note: String? = nil) {
        self.label = label; self.value = value; self.tone = tone; self.note = note
    }
}

struct RSeries {
    var name: String
    var values: [Double?]
    var tone: RTone = .accent
}

struct RChart {
    var title: String
    var unit = ""
    var series: [RSeries]
    /// Подписи по оси X (по одной на точку); показываются выборочно.
    var xLabels: [String] = []
    /// Отрезки индексов, выделенные оранжевым (эпизоды).
    var bands: [ClosedRange<Int>] = []
    /// Индексы, отмеченные красной линией (потери).
    var marks: [Int] = []
    var bars = false
    /// Ось Y от нуля (для неотрицательных величин).
    var zero = true
    var caption: String? = nil
}

enum RBlock {
    case heading(String, String?)
    case metrics([RMetric])
    /// Колонка с «>» в начале названия выравнивается вправо.
    case table([String], [[RCell]])
    case chart(RChart)
    case notes([(RTone, String)])
    case text(String)
    case pre(String)
    case pairs([(String, RCell)])
    /// PNG-картинка (карта и т. п.) с подписью.
    case image(Data, String?)
}

struct Report {
    var subtitle = ""
    var blocks: [RBlock] = []
    var isEmpty: Bool { blocks.isEmpty }

    init(_ subtitle: String = "") { self.subtitle = subtitle }

    mutating func heading(_ t: String, _ caption: String? = nil) { blocks.append(.heading(t, caption)) }
    mutating func metrics(_ m: [RMetric]) { if !m.isEmpty { blocks.append(.metrics(m)) } }
    mutating func table(_ cols: [String], _ rows: [[RCell]]) { if !rows.isEmpty { blocks.append(.table(cols, rows)) } }
    mutating func chart(_ c: RChart) {
        if c.series.contains(where: { $0.values.contains { $0 != nil } }) { blocks.append(.chart(c)) }
    }
    mutating func notes(_ n: [(RTone, String)]) { if !n.isEmpty { blocks.append(.notes(n)) } }
    mutating func text(_ s: String) { if !s.isEmpty { blocks.append(.text(s)) } }
    mutating func pre(_ s: String) {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { blocks.append(.pre(t)) }
    }
    mutating func pairs(_ p: [(String, RCell)]) { if !p.isEmpty { blocks.append(.pairs(p)) } }
    mutating func image(_ png: Data, _ caption: String? = nil) { blocks.append(.image(png, caption)) }
}

// MARK: - Текст

enum ReportText {
    static func render(title: String, date: String, _ r: Report) -> String {
        var out = "SysAdmin Tool — \(title)\n"
        if !r.subtitle.isEmpty { out += r.subtitle + "\n" }
        out += date + "\n" + String(repeating: "─", count: 48) + "\n"
        if r.isEmpty { return out + "\nНет данных: сначала запустите проверку.\n" }
        for b in r.blocks {
            out += "\n"
            switch b {
            case .heading(let t, let c):
                out += t.uppercased() + "\n" + (c.map { $0 + "\n" } ?? "")
            case .metrics(let m):
                let w = m.map(\.label.count).max() ?? 0
                for x in m { out += pad(x.label + ":", w + 2) + x.value + (x.note.map { " (\($0))" } ?? "") + "\n" }
            case .table(let cols, let rows):
                out += table(cols, rows)
            case .chart(let c):
                out += "График «\(c.title)»"
                for s in c.series {
                    let v = s.values.compactMap { $0 }
                    guard let lo = v.min(), let hi = v.max() else { continue }
                    let avg = v.reduce(0, +) / Double(v.count)
                    out += "\n  " + (s.name.isEmpty ? "" : s.name + ": ") + "точек: \(v.count), мин \(num(lo)), средн \(num(avg)), макс \(num(hi))" + (c.unit.isEmpty ? "" : " \(c.unit)")
                }
                out += "\n"
            case .notes(let n):
                for (t, s) in n { out += mark(t) + " " + s.replacingOccurrences(of: "\n", with: "\n  ") + "\n" }
            case .text(let s):
                out += s + "\n"
            case .pre(let s):
                out += s + "\n"
            case .pairs(let p):
                let w = p.map(\.0.count).max() ?? 0
                for (k, v) in p { out += pad(k + ":", w + 2) + v.text + "\n" }
            case .image(_, let c):
                out += "[Изображение\(c.map { ": " + $0 } ?? "")]\n"
            }
        }
        return out
    }

    static func mark(_ t: RTone) -> String {
        switch t { case .good: "✓"; case .warn: "!"; case .bad: "✗"; default: "•" }
    }

    static func table(_ cols: [String], _ rows: [[RCell]]) -> String {
        let titles = cols.map { $0.hasPrefix(">") ? String($0.dropFirst()) : $0 }
        let right = cols.map { $0.hasPrefix(">") }
        var w = titles.map(\.count)
        for r in rows { for (i, c) in r.enumerated() where i < w.count { w[i] = max(w[i], min(c.text.count, 60)) } }
        func line(_ cells: [String]) -> String {
            cells.enumerated().map { i, s in
                let last = i == cells.count - 1
                if right[safe: i] == true { return String(repeating: " ", count: max(0, w[i] - s.count)) + s }
                return last ? s : pad(s, w[i])
            }.joined(separator: "  ").replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) + "\n"
        }
        var out = line(titles)
        out += w.map { String(repeating: "─", count: $0) }.joined(separator: "  ") + "\n"
        for r in rows { out += line(r.map { $0.text.replacingOccurrences(of: "\n", with: " ") }) }
        return out
    }

    static func pad(_ s: String, _ n: Int) -> String {
        s.count >= n ? s : s + String(repeating: " ", count: n - s.count)
    }

    static func num(_ v: Double) -> String {
        abs(v) >= 100 || v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.1f", v)
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: - HTML

enum ReportHTML {
    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func render(title: String, date: String, version: String, _ r: Report) -> String {
        var b = ""
        if r.isEmpty { b = "<p class=\"empty\">Нет данных: сначала запустите проверку.</p>" }
        var pending = ""   // заголовок держим на одной странице со следующим блоком
        for block in r.blocks {
            var wrap = false
            if case .heading = block {} else if !pending.isEmpty { b += "<div class=\"keep\">" + pending; pending = ""; wrap = true }
            defer { if wrap { b += "</div>" } }
            switch block {
            case .heading(let t, let c):
                b += pending
                pending = "<h2>\(esc(t))</h2>" + (c.map { "<p class=\"cap\">\(esc($0))</p>" } ?? "")
            case .metrics(let m):
                b += "<div class=\"tiles\">" + m.map { x in
                    "<div class=\"tile\"><div class=\"tl\">\(esc(x.label))</div><div class=\"tv \(x.tone)\">\(esc(x.value))</div>"
                        + (x.note.map { "<div class=\"tn\">\(esc($0))</div>" } ?? "") + "</div>"
                }.joined() + "</div>"
            case .table(let cols, let rows):
                let right = cols.map { $0.hasPrefix(">") }
                b += "<table><thead><tr>" + cols.enumerated().map { i, c in
                    "<th\(right[i] ? " class=\"r\"" : "")>\(esc(right[i] ? String(c.dropFirst()) : c))</th>"
                }.joined() + "</tr></thead><tbody>"
                for row in rows {
                    b += "<tr>" + row.enumerated().map { i, c in
                        var cls = [String]()
                        if right[safe: i] == true { cls.append("r") }
                        if c.tone != .plain { cls.append(c.tone.rawValue) }
                        if c.mono { cls.append(c.text.count <= 24 ? "m nb" : "m") }   // короткий адрес не переносим
                        if c.text.split(whereSeparator: \.isWhitespace).allSatisfy({ $0.count <= 12 }) { cls.append("w") }   // обычные слова не рвём
                        let attr = cls.isEmpty ? "" : " class=\"\(cls.joined(separator: " "))\""
                        let text = esc(c.text).replacingOccurrences(of: "\n", with: "<br>")
                        return "<td\(attr)>\(c.tone == .bad || c.tone == .good || c.tone == .warn ? "<span class=\"pill\">\(text)</span>" : text)</td>"
                    }.joined() + "</tr>"
                }
                b += "</tbody></table>"
            case .chart(let c):
                b += chart(c)
            case .notes(let n):
                b += "<div class=\"notes\">" + n.map { t, s in
                    "<div class=\"note \(t)\"><span class=\"ic\">\(icon(t))</span><span>\(noteText(s))</span></div>"
                }.joined() + "</div>"
            case .text(let s):
                b += "<p>\(esc(s).replacingOccurrences(of: "\n", with: "<br>"))</p>"
            case .pre(let s):
                b += "<pre>\(esc(s))</pre>"
            case .pairs(let p):
                b += "<dl>" + p.map { k, v in
                    "<dt>\(esc(k))</dt><dd class=\"\(v.tone)\(v.mono ? " m" : "")\">\(esc(v.text))</dd>"
                }.joined() + "</dl>"
            case .image(let png, let c):
                b += "<figure class=\"img\"><img alt=\"\" src=\"data:image/png;base64,\(png.base64EncodedString())\">"
                    + (c.map { "<p class=\"cap\">\(esc($0))</p>" } ?? "") + "</figure>"
            }
        }
        b += pending
        return """
        <!DOCTYPE html><html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(esc(title)) — SysAdmin Tool</title><style>\(css)</style></head><body><main>
        <header><div class="brand"><span class="logo">⌘</span>SysAdmin Tool</div>
        <h1>\(esc(title))</h1>\(r.subtitle.isEmpty ? "" : "<div class=\"sub\">\(esc(r.subtitle))</div>")
        <div class="date">\(esc(date))</div></header>
        \(b)
        <footer>SysAdmin Tool \(esc(version)) · \(esc(date))</footer></main></body></html>
        """
    }

    /// Первая строка — заголовок, остальные — пояснение мелким шрифтом.
    static func noteText(_ s: String) -> String {
        let lines = s.split(separator: "\n", maxSplits: 1).map(String.init)
        guard lines.count == 2 else { return esc(s) }
        return "<b>\(esc(lines[0]))</b><small>\(esc(lines[1]).replacingOccurrences(of: "\n", with: "<br>"))</small>"
    }

    static func icon(_ t: RTone) -> String {
        switch t { case .good: "✓"; case .warn: "!"; case .bad: "✕"; default: "i" }
    }

    static func color(_ t: RTone) -> String {
        switch t {
        case .accent: "#2563eb"
        case .good: "#16a34a"
        case .warn: "#d97706"
        case .bad: "#dc2626"
        case .muted: "#94a3b8"
        case .plain: "#7c3aed"
        }
    }

    static func niceStep(_ range: Double) -> Double {
        guard range > 0 else { return 1 }
        let raw = range / 4
        let mag = pow(10, floor(log10(raw)))
        let f = raw / mag
        return (f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10) * mag
    }

    static func f(_ v: Double) -> String { String(format: "%.1f", v) }

    static func chart(_ c: RChart) -> String {
        let n = c.series.map(\.values.count).max() ?? 0
        let all = c.series.flatMap { $0.values.compactMap { $0 } }
        guard n > 0, var lo = all.min(), var hi = all.max() else { return "" }
        if c.zero && lo >= 0 { lo = 0 }
        if c.bars && hi <= 0 { hi = 0 }
        if hi == lo { hi = lo + 1 }
        let step = niceStep(hi - lo)
        lo = floor(lo / step) * step
        hi = ceil(hi / step) * step
        let W = 720.0, H = 210.0, pl = 46.0, pr = 10.0, pt = 10.0, pb = 26.0
        let w = W - pl - pr, h = H - pt - pb
        func x(_ i: Double) -> Double {
            c.bars ? pl + (i + 0.5) * w / Double(n) : pl + (n > 1 ? i * w / Double(n - 1) : w / 2)
        }
        func y(_ v: Double) -> Double { pt + h - (v - lo) / (hi - lo) * h }
        let slot = c.bars ? w / Double(n) : (n > 1 ? w / Double(n - 1) : w)
        var s = "<svg viewBox=\"0 0 \(Int(W)) \(Int(H))\" role=\"img\">"
        // Сетка и подписи оси Y
        var v = lo
        while v <= hi + step / 2 {
            let yy = y(v)
            s += "<line x1=\"\(f(pl))\" x2=\"\(f(W - pr))\" y1=\"\(f(yy))\" y2=\"\(f(yy))\" class=\"grid\"/>"
            s += "<text x=\"\(f(pl - 6))\" y=\"\(f(yy + 3.5))\" class=\"ya\">\(ReportText.num(v))</text>"
            v += step
        }
        // Эпизоды и потери
        for band in c.bands {
            let a = x(Double(band.lowerBound)) - slot / 2, bnd = x(Double(band.upperBound)) + slot / 2
            let x0 = max(pl, a), x1 = min(W - pr, bnd)
            s += "<rect x=\"\(f(x0))\" y=\"\(f(pt))\" width=\"\(f(max(2, x1 - x0)))\" height=\"\(f(h))\" class=\"band\"/>"
        }
        for m in c.marks { s += "<line x1=\"\(f(x(Double(m))))\" x2=\"\(f(x(Double(m))))\" y1=\"\(f(pt))\" y2=\"\(f(pt + h))\" class=\"mark\"/>" }
        // Данные
        let k = Double(c.series.count)
        for (si, sr) in c.series.enumerated() {
            let col = color(sr.tone)
            if c.bars {
                let bw = slot * 0.72 / k
                for (i, val) in sr.values.enumerated() {
                    guard let val else { continue }
                    let x0 = x(Double(i)) - slot * 0.36 + Double(si) * bw
                    let base = y(max(lo, min(0, hi))), top = y(val)
                    s += "<rect x=\"\(f(x0))\" y=\"\(f(min(base, top)))\" width=\"\(f(max(1, bw - 1)))\" height=\"\(f(max(1, abs(base - top))))\" rx=\"2\" fill=\"\(col)\"><title>\(esc(c.xLabels[safe: i] ?? "\(i + 1)")): \(ReportText.num(val)) \(esc(c.unit))</title></rect>"
                }
            } else {
                var seg = [String]()
                func flush() {
                    if seg.count > 1 { s += "<polyline points=\"\(seg.joined(separator: " "))\" fill=\"none\" stroke=\"\(col)\" stroke-width=\"1.8\" stroke-linejoin=\"round\" vector-effect=\"non-scaling-stroke\"/>" }
                    else if seg.count == 1 {
                        let p = seg[0].split(separator: ",")
                        s += "<circle cx=\"\(p[0])\" cy=\"\(p[1])\" r=\"2.5\" fill=\"\(col)\"/>"
                    }
                    seg = []
                }
                for (i, val) in sr.values.enumerated() {
                    if let val { seg.append("\(f(x(Double(i)))),\(f(y(val)))") } else { flush() }
                }
                flush()
                if n <= 40 {
                    for (i, val) in sr.values.enumerated() {
                        guard let val else { continue }
                        s += "<circle cx=\"\(f(x(Double(i))))\" cy=\"\(f(y(val)))\" r=\"2.6\" fill=\"\(col)\"><title>\(esc(c.xLabels[safe: i] ?? "\(i + 1)")): \(ReportText.num(val)) \(esc(c.unit))</title></circle>"
                    }
                }
            }
        }
        // Подписи оси X
        if !c.xLabels.isEmpty {
            let showAll = n <= (c.bars ? 16 : 12)
            let idx: [Int] = showAll ? Array(0..<n) : Array(Set((0...5).map { Int((Double($0) * Double(n - 1) / 5).rounded()) })).sorted()
            for i in idx where i < c.xLabels.count {
                let anchor = c.bars ? "middle" : (i == 0 ? "start" : i == n - 1 ? "end" : "middle")
                s += "<text x=\"\(f(x(Double(i))))\" y=\"\(f(H - 8))\" class=\"xa\" text-anchor=\"\(anchor)\">\(esc(c.xLabels[i]))</text>"
            }
        }
        s += "</svg>"
        var legend = ""
        if c.series.count > 1 || !(c.series.first?.name.isEmpty ?? true) {
            legend = "<div class=\"legend\">" + c.series.map { "<span><i style=\"background:\(color($0.tone))\"></i>\(esc($0.name))</span>" }.joined()
            if !c.bands.isEmpty { legend += "<span><i class=\"lb\"></i>эпизоды помех</span>" }
            if !c.marks.isEmpty { legend += "<span><i class=\"lm\"></i>потери</span>" }
            legend += "</div>"
        }
        return "<figure class=\"chart\"><figcaption>\(esc(c.title))\(c.unit.isEmpty ? "" : "<span>, \(esc(c.unit))</span>")</figcaption>\(legend)\(s)"
            + (c.caption.map { "<p class=\"cap\">\(esc($0))</p>" } ?? "") + "</figure>"
    }

    static let css = """
    :root{--fg:#0f172a;--mut:#64748b;--line:#e2e8f0;--bg:#f8fafc;--card:#fff;--soft:#f1f5f9;--acc:#2563eb}
    @media screen and (prefers-color-scheme:dark){:root{--fg:#e2e8f0;--mut:#94a3b8;--line:#334155;--bg:#0b1220;--card:#111a2e;--soft:#16213a}}
    *{box-sizing:border-box}html{-webkit-print-color-adjust:exact;print-color-adjust:exact}
    body{margin:0;background:var(--bg);color:var(--fg);font:13px/1.45 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,"Helvetica Neue",Arial,sans-serif}
    main{max-width:880px;margin:0 auto;padding:28px 28px 20px}
    header{background:linear-gradient(135deg,#1d4ed8,#2563eb 55%,#0ea5e9);color:#fff;border-radius:14px;padding:18px 22px 16px;margin-bottom:18px}
    .brand{font-size:11px;letter-spacing:.08em;text-transform:uppercase;opacity:.85;display:flex;align-items:center;gap:7px}
    .logo{display:inline-grid;place-items:center;width:18px;height:18px;border-radius:5px;background:rgba(255,255,255,.22);font-size:11px}
    h1{margin:6px 0 2px;font-size:24px;line-height:1.2}.sub{font-size:14px;opacity:.95;word-break:break-word}.date{font-size:12px;opacity:.8;margin-top:6px}
    h2{font-size:15px;margin:22px 0 8px;padding-bottom:5px;border-bottom:2px solid var(--line);break-after:avoid;page-break-after:avoid}
    .cap{color:var(--mut);font-size:12px;margin:-2px 0 8px}
    .tiles{display:grid;grid-template-columns:repeat(auto-fill,minmax(150px,1fr));gap:8px;margin:10px 0}
    .tile{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:9px 12px;break-inside:avoid}
    .tl{font-size:10.5px;text-transform:uppercase;letter-spacing:.04em;color:var(--mut)}
    .tv{font-size:18px;font-weight:650;margin-top:2px;word-break:break-word}.tn{font-size:11px;color:var(--mut)}
    .good{color:#16a34a}.warn{color:#d97706}.bad{color:#dc2626}.accent{color:var(--acc)}.muted{color:var(--mut)}
    table{width:100%;border-collapse:separate;border-spacing:0;background:var(--card);border:1px solid var(--line);border-radius:10px;overflow:hidden;margin:8px 0 12px;font-size:12px}
    thead{display:table-header-group}th{background:var(--soft);text-align:left;font-weight:600;color:var(--mut);font-size:11px;text-transform:uppercase;letter-spacing:.03em;padding:7px 9px;border-bottom:1px solid var(--line)}
    td{padding:6px 9px;border-bottom:1px solid var(--line);vertical-align:top;word-break:break-word}tr:last-child td{border-bottom:0}
    tbody tr:nth-child(even) td{background:color-mix(in srgb,var(--soft) 55%,transparent)}tr{break-inside:avoid;page-break-inside:avoid}
    .r{text-align:right;font-variant-numeric:tabular-nums;white-space:nowrap}.nb{white-space:nowrap}.w{word-break:normal}.m{font-family:ui-monospace,Menlo,Consolas,monospace;font-size:11.5px}
    td.good .pill,td.warn .pill,td.bad .pill{display:inline-block;padding:1px 8px;border-radius:999px;font-weight:600;font-size:11px}
    td.good .pill{background:#dcfce7}td.warn .pill{background:#fef3c7}td.bad .pill{background:#fee2e2}
    @media screen and (prefers-color-scheme:dark){td.good .pill{background:#14532d}td.warn .pill{background:#713f12}td.bad .pill{background:#7f1d1d}.good,td.good{color:#4ade80}.bad,td.bad{color:#f87171}.warn,td.warn{color:#fbbf24}}
    .chart{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:10px 12px 6px;margin:10px 0;break-inside:avoid;page-break-inside:avoid}
    figcaption{font-weight:600;font-size:12.5px}figcaption span{font-weight:400;color:var(--mut)}
    svg{width:100%;height:auto;display:block;margin-top:4px;overflow:visible}
    .grid{stroke:var(--line);stroke-width:1;vector-effect:non-scaling-stroke}.ya,.xa{fill:var(--mut);font-size:10px}.ya{text-anchor:end}
    .band{fill:#f59e0b;opacity:.2}.mark{stroke:#dc2626;stroke-width:1.4;opacity:.75;vector-effect:non-scaling-stroke}
    .legend{display:flex;flex-wrap:wrap;gap:12px;font-size:11px;color:var(--mut);margin-top:3px}.legend i{display:inline-block;width:10px;height:10px;border-radius:3px;margin-right:5px;vertical-align:-1px}
    .legend .lb{background:#f59e0b;opacity:.45}.legend .lm{background:#dc2626;width:3px}
    .notes{display:grid;gap:6px;margin:8px 0}
    .note{display:flex;gap:9px;align-items:flex-start;background:var(--card);border:1px solid var(--line);border-left:4px solid var(--mut);border-radius:8px;padding:8px 11px;break-inside:avoid}
    .note .ic{flex:none;display:inline-grid;place-items:center;width:18px;height:18px;border-radius:50%;color:#fff;background:var(--mut);font-size:11px;font-weight:700}
    .note.good{border-left-color:#16a34a;color:inherit}.note.good .ic{background:#16a34a}.note.warn{border-left-color:#d97706;color:inherit}.note.warn .ic{background:#d97706}
    .note.bad{border-left-color:#dc2626;color:inherit}.note.bad .ic{background:#dc2626}.note.accent{border-left-color:#2563eb;color:inherit}.note.accent .ic{background:#2563eb}
    pre{background:var(--soft);border:1px solid var(--line);border-radius:10px;padding:10px 12px;font:11px/1.45 ui-monospace,Menlo,Consolas,monospace;white-space:pre-wrap;word-break:break-all}
    dl{display:grid;grid-template-columns:max-content 1fr;gap:5px 16px;background:var(--card);border:1px solid var(--line);border-radius:10px;padding:10px 14px;margin:8px 0}
    dt{color:var(--mut)}dd{margin:0;font-weight:500;word-break:break-word}
    .note small{display:block;color:var(--mut);font-size:11.5px;margin-top:2px;white-space:pre-wrap}
    .img{margin:10px 0;break-inside:avoid}.img img{width:100%;border-radius:10px;border:1px solid var(--line);display:block}
    p{margin:6px 0}.empty{color:var(--mut);font-size:15px;text-align:center;padding:40px 0}
    footer{margin-top:22px;padding-top:8px;border-top:1px solid var(--line);color:var(--mut);font-size:11px;text-align:center}
    @page{size:A4;margin:12mm 11mm}
    .keep{break-inside:avoid;page-break-inside:avoid}
    @media print{body{background:#fff}main{max-width:none;padding:0 3px}.tile,.chart,table,dl,.note{box-shadow:none}}
    """
}
