import SwiftUI

/// База знаний: справочник по стандартам сети, работает без интернета.
struct KnowledgeView: View {
    @AppStorage("knowledge.last") private var last = ""
    @State private var query = ""
    @State private var width = 600.0
    @Environment(\.colorScheme) private var scheme
    private let base = Knowledge.shared

    private var words: [String] { Knowledge.words(query) }
    private var article: Knowledge.Article? { base?.articles.first { $0.id == last } ?? base?.articles.first }

    #if os(iOS)
    @State private var opened: String?

    var body: some View {
        if Platform.isPad {
            GeometryReader { g in
                if g.size.width >= 760 {
                    HStack(spacing: 0) {
                        contents(split: true).frame(width: 330)
                        Divider()
                        if let article { page(article).padding(.leading, 20).padding(.top, 8) }
                    }
                    .toolbar { ExportMenu(title: Tool.knowledge.title, report: { report }) }
                } else { contents(split: false) }
            }
            .background(Color(nsColor: .windowBackgroundColor))
        } else { contents(split: false) }
    }

    private func row(_ id: String, _ title: String, _ note: String, _ split: Bool) -> some View {
        Button { if split { last = id } else { opened = id } } label: { VStack(alignment: .leading, spacing: 2) { Text(title).foregroundStyle(Color.primary); Text(note).font(.caption).foregroundStyle(Color.secondary).lineLimit(2) } }
            .listRowBackground(split && article?.id == id ? Color.accentColor.opacity(0.18) : nil)
    }

    private func contents(split: Bool) -> some View {
        List {
            if let base {
                if words.isEmpty {
                    ForEach(base.sections) { s in
                        Section(s.title) { ForEach(s.articles) { a in
                            row(a.id, a.title, a.summary, split)
                        } }
                    }
                } else {
                    let hits = base.find(query)
                    ForEach(hits) { h in
                        row(h.id, h.article.title, h.place, split)
                    }
                    if hits.isEmpty { ContentUnavailableView("Ничего не найдено", systemImage: "magnifyingglass", description: Text("Попробуйте одно слово или номер: vlan, 443, poe.")) }
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "3389, dfs, 568b, mtu…")
        .autocorrectionDisabled().textInputAutocapitalization(.never)
        .onChange(of: query) { if split, let first = base?.find(query).first { last = first.id } }
        .navigationDestination(item: $opened) { id in
            if let a = base?.articles.first(where: { $0.id == id }) { page(a).padding(.leading, 16).navigationTitle("Статья").navigationBarTitleDisplayMode(.inline)
                .onAppear { last = a.id }
                .toolbar { ExportMenu(title: Tool.knowledge.title, report: { report }) } }
        }
    }
    #else
    var body: some View {
        ToolPage(tool: .knowledge, subtitle: "Стандарты сети: кабели, Wi-Fi, адреса, порты и коды. Работает без интернета", report: { report }) {
            if let base {
                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 8) {
                        TextField("Поиск: 3389, dfs, 568b, mtu…", text: $query).textFieldStyle(.roundedBorder)
                        list(base)
                    }
                    .frame(width: 270)
                    if let article { page(article) }
                }
            } else {
                ContentUnavailableView("Справочник не загрузился", systemImage: "book.closed", description: Text("Скачайте программу заново: в ней не хватает файла со статьями."))
            }
        }
    }

    private func list(_ base: Knowledge) -> some View {
        let hits = base.find(query)
        return List(selection: Binding(get: { article?.id }, set: { if let v = $0 { last = v } })) {
            if words.isEmpty {
                ForEach(base.sections) { s in
                    Section(s.title) { ForEach(s.articles) { a in Text(a.title).lineLimit(2).help(a.summary).tag(a.id) } }
                }
            } else {
                ForEach(hits) { h in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(h.article.title).lineLimit(2)
                        Text(h.place).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }.tag(h.id)
                }
            }
        }
        .listStyle(.inset).clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay { if !words.isEmpty, hits.isEmpty { ContentUnavailableView("Ничего не найдено", systemImage: "magnifyingglass", description: Text("Попробуйте одно слово или номер: vlan, 443, poe.")) } }
        .onChange(of: query) { if let first = base.find(query).first { last = first.id } }
    }

    #endif

    private func page(_ a: Knowledge.Article) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(a.title).font(.title3.bold()); Text(a.summary).foregroundStyle(.secondary)
                    }.id("top")
                    ForEach(a.blocks.indices, id: \.self) { i in block(a.blocks[i], i) }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Источники:").foregroundStyle(.secondary)
                        Text(refs(a)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }.font(.callout)
                }
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 14)
                .background(GeometryReader { g in Color.clear.onAppear { width = g.size.width - 14 }.onChange(of: g.size.width) { width = g.size.width - 14 } })
            }
            .onChange(of: a.id + "\n" + query, initial: true) { DispatchQueue.main.async { proxy.scrollTo(target(a) ?? "top", anchor: target(a) == nil ? .top : .center) } }
        }
    }

    private func refs(_ a: Knowledge.Article) -> AttributedString {
        a.refs.enumerated().reduce(into: AttributedString()) { out, r in
            var s = AttributedString(r.element); s.link = Knowledge.link(r.element)
            out += (r.offset > 0 ? AttributedString(", ") : AttributedString()) + s
        }
    }

    /// Первая найденная строка таблицы.
    private func target(_ a: Knowledge.Article) -> String? {
        if words.isEmpty { return nil }
        for (i, b) in a.blocks.enumerated() { for (n, r) in (b.rows ?? []).enumerated() where found(r) { return "\(i).\(n)" } }
        return nil
    }
    private func found(_ row: [String]) -> Bool { !words.isEmpty && Knowledge.has(row.joined(separator: " · "), words) }

    @ViewBuilder private func block(_ b: Knowledge.Block, _ i: Int) -> some View {
        if let p = b.pic { KnowledgePicture(name: p, alt: b.alt ?? "", dark: scheme == .dark) }
        if let h = b.h { Text(h).font(.headline).padding(.top, 4) }
        if let t = b.text { Text(t).fixedSize(horizontal: false, vertical: true) }
        if let t = b.note {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "lightbulb.fill").foregroundStyle(.orange)
                Text(t).fixedSize(horizontal: false, vertical: true)
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
        }
        if let l = b.list {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(l, id: \.self) { s in
                    HStack(alignment: .firstTextBaseline, spacing: 8) { Text("•").foregroundStyle(.secondary); Text(s).fixedSize(horizontal: false, vertical: true) }
                }
            }
        }
        if let head = b.head, let rows = b.rows {
            let w = Knowledge.widths(b, total: width, char: 8.2, cap: Platform.isPhone && !Platform.isPad ? 24 : 38, scroll: Platform.isPhone)
            VStack(alignment: .leading, spacing: 0) {
                line(head, w).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(rows.indices, id: \.self) { n in
                    Divider()
                    line(rows[n], w).background(found(rows[n]) ? Color.accentColor.opacity(0.28) : n % 2 == 1 ? Color.primary.opacity(0.03) : .clear).id("\(i).\(n)")
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor).opacity(0.6)))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .wideScroll()
        }
    }

    private func line(_ cells: [String], _ w: [Double]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            ForEach(cells.indices, id: \.self) { c in
                Text(cells[c]).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 10).padding(.vertical, 5).frame(width: w[c], alignment: .leading)
            }
        }
    }

    private var report: Report {
        guard let a = article else { return Report() }
        var r = Report(a.title); r.text(a.summary)
        for b in a.blocks {
            if let p = b.pic, let png = Knowledge.picture(p, dark: false) { r.image(png, b.alt) }
            if let h = b.h { r.heading(h) }
            if let t = b.text { r.text(t) }
            if let t = b.note { r.notes([(.warn, t)]) }
            if let l = b.list { r.notes(l.map { (.muted, $0) }) }
            if let h = b.head, let rows = b.rows { r.table(h, rows.map { $0.map { RCell($0) } }) }
        }
        r.text("Источники: " + a.refs.joined(separator: ", "))
        return r
    }
}

/// Рисунок к статье; файл читается один раз, а не при каждой перерисовке.
private struct KnowledgePicture: View {
    let name: String, alt: String, dark: Bool
    @MainActor private static let cache = NSCache<NSString, NSImage>()

    private var image: NSImage? {
        let key = "\(name) \(dark)" as NSString
        if let ready = Self.cache.object(forKey: key) { return ready }
        guard let new = Knowledge.picture(name, dark: dark).flatMap(NSImage.init(data:)) else { return nil }
        Self.cache.setObject(new, forKey: key); return new
    }

    var body: some View {
        if let image {
            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .frame(maxWidth: 560)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor).opacity(0.6)))
                .accessibilityLabel(alt)
        }
    }
}
