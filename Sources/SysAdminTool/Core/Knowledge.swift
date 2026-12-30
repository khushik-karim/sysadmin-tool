import Foundation

/// База знаний по стандартам сети. Статьи общие для трёх систем: Resources/knowledge/knowledge.json.
struct Knowledge: Decodable {
    /// Часть статьи: рисунок, заголовок, текст, важное, список или таблица.
    struct Block: Decodable { var pic: String?, alt: String?, h: String?, text: String?, note: String?, list: [String]?, head: [String]?, rows: [[String]]? }
    struct Article: Decodable, Identifiable { var id: String, title: String, summary: String, tags: String, refs: [String], blocks: [Block] }
    struct Section: Decodable, Identifiable { var title: String, articles: [Article]; var id: String { title } }
    /// Найденная статья и место в ней.
    struct Hit: Identifiable { var article: Article, place: String; var id: String { article.id } }
    var sections: [Section]

    static let shared: Knowledge? = Bundle.main.url(forResource: "knowledge", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Knowledge.self, from: $0) }

    /// Рисунок к статье: есть светлый и тёмный.
    static func picture(_ name: String, dark: Bool) -> Data? {
        Bundle.main.resourceURL.flatMap { try? Data(contentsOf: $0.appendingPathComponent("pics/\(name)\(dark ? "-dark" : "").png")) }
    }

    var articles: [Article] { sections.flatMap(\.articles) }

    static func fold(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "ё", with: "е") }
    static func words(_ q: String) -> [String] { fold(q).split(whereSeparator: \.isWhitespace).map(String.init) }

    /// Все слова есть в тексте. Число ищется целиком: 22 не найдёт 220.
    static func has(_ text: String, _ words: [String]) -> Bool {
        let t = fold(text)
        return words.allSatisfy { w in
            guard w.allSatisfy({ $0.isASCII && $0.isNumber }) else { return t.contains(w) }
            var from = t.startIndex
            while let r = t.range(of: w, range: from..<t.endIndex) {
                let before = r.lowerBound > t.startIndex && t[t.index(before: r.lowerBound)].isNumber
                if !before, r.upperBound == t.endIndex || !t[r.upperBound].isNumber { return true }
                from = t.index(after: r.lowerBound)
            }
            return false
        }
    }

    /// Сначала совпадения в названии, затем в одной строке, затем в ключевых словах и во всей статье.
    func find(_ q: String) -> [Hit] {
        let w = Self.words(q); if w.isEmpty { return [] }
        var out: [(rank: Int, hit: Hit)] = []
        for a in articles {
            var parts: [String] = []
            for b in a.blocks { parts += [b.h, b.text, b.note].compactMap { $0 } + (b.list ?? []) + (b.rows ?? []).map { $0.joined(separator: " · ") } }
            let place = parts.first { Self.has($0, w) }
            let rank = Self.has(a.title, w) ? 0 : place != nil ? 1 : Self.has(a.tags + " " + a.summary, w) ? 2
                : Self.has(([a.title, a.tags, a.summary] + parts + a.refs + a.blocks.flatMap { $0.head ?? [] }).joined(separator: "\n"), w) ? 3 : -1
            if rank >= 0 { out.append((rank, Hit(article: a, place: place ?? a.summary))) }
        }
        return (0...3).flatMap { r in out.filter { $0.rank == r }.map(\.hit) }
    }

    /// Ссылка на текст RFC; у остальных источников открытых страниц нет.
    static func link(_ ref: String) -> URL? {
        guard ref.hasPrefix("RFC "), let n = Int(ref.dropFirst(4)) else { return nil }
        return URL(string: "https://www.rfc-editor.org/rfc/rfc\(n)")
    }

    /// Ширина столбцов: по длине текста, а если не помещаются — пропорционально ей.
    static func widths(_ b: Block, total: Double, char: Double, cap: Int, scroll: Bool = false) -> [Double] {
        let head = b.head ?? [], rows = b.rows ?? [], pad = 24.0
        let word = head.indices.map { i in ([head[i]] + rows.map { $0[i] }).flatMap { $0.split(separator: " ") }.map(\.count).max() ?? 1 }
        let full = head.indices.map { i in max(head[i].count, rows.map { $0[i].count }.max() ?? 1) }
        let want = full.indices.map { Double(max(min(full[$0], cap), word[$0])) * char + pad }, sum = want.reduce(0, +)
        if sum <= total { // лишнее место — тем, чей текст не поместился целиком, иначе последнему
            let need = full.indices.map { max(0, Double(full[$0]) * char + pad - want[$0]) }, all = need.reduce(0, +), free = total - sum
            if all == 0 { return want.indices.map { $0 == want.count - 1 ? want[$0] + free : want[$0] } }
            return want.indices.map { want[$0] + need[$0] / all * free }
        }
        if scroll { return want }
        // Самое длинное слово должно поместиться, остальное делим.
        let least = word.map { Double($0) * char + pad }, base = least.reduce(0, +)
        if base >= total { return least.map { $0 / base * total } }
        let extra = want.indices.map { want[$0] - least[$0] }, sumExtra = extra.reduce(0, +)
        return want.indices.map { least[$0] + extra[$0] / sumExtra * (total - base) }
    }
}
