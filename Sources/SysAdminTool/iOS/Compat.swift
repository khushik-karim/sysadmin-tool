#if os(iOS)
import SwiftUI
import UIKit

// Код инструментов общий с macOS. Здесь — версии тех же элементов для узкого экрана: имена совпадают с SwiftUI и заменяют их внутри программы.

typealias NSColor = UIColor
typealias NSImage = UIImage

extension UIColor {
    static var textBackgroundColor: UIColor { .secondarySystemGroupedBackground }
    static var controlBackgroundColor: UIColor { .secondarySystemGroupedBackground }
    static var windowBackgroundColor: UIColor { .systemGroupedBackground }
    static var separatorColor: UIColor { .separator }
}

extension Color { init(nsColor: UIColor) { self.init(uiColor: nsColor) } }
extension Image { init(nsImage: UIImage) { self.init(uiImage: nsImage) } }
extension ToggleStyle where Self == NearToggle { static var checkbox: NearToggle { .init() } }

/// На широком экране системный переключатель уезжает к правому краю, далеко от подписи. На iPad ставим его рядом.
struct NearToggle: ToggleStyle {
    func makeBody(configuration c: Configuration) -> some View {
        if Platform.isPad {
            HStack(spacing: 10) { c.label; Toggle("", isOn: c.$isOn).labelsHidden().toggleStyle(.switch) }.accessibilityElement(children: .combine)
        } else { Toggle(c).toggleStyle(.automatic) }
    }
}
extension PrimitiveButtonStyle where Self == BorderlessButtonStyle { static var link: BorderlessButtonStyle { .init() } }

// MARK: - Ширина страницы

private struct PageWidthKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }
extension EnvironmentValues {
    /// Сколько места на странице iPad; 0 — iPhone, раскладка всегда узкая.
    var pageWidth: CGFloat { get { self[PageWidthKey.self] } set { self[PageWidthKey.self] = newValue } }
}

// MARK: - Строка с полями и кнопками

/// Строка, которая переносит элементы, когда они не помещаются. Растягивающиеся (поля ввода, карточки) делят остаток ширины.
struct Bar: Layout {
    var spacing: CGFloat = 10
    init(alignment: VerticalAlignment = .center, spacing: CGFloat? = nil) { self.spacing = spacing ?? 10 }

    struct Item { var i: Int, width: CGFloat, flexible: Bool, spacer = false, lead: CGFloat = 0 }

    /// Размеры элементов меряются один раз на раскладку: вложенные строки иначе пересчитывались бы многократно.
    struct Cache {
        var sizes: [(ideal: CGFloat, most: CGFloat, least: CGFloat)] = []
        var width: CGFloat = -1
        var rows: [[Item]] = [], heights: [CGFloat] = []
    }

    func makeCache(subviews v: Subviews) -> Cache {
        Cache(sizes: v.map { ($0.sizeThatFits(.unspecified).width, $0.sizeThatFits(.init(width: 10_000, height: nil)).width, $0.sizeThatFits(.zero).width) })
    }

    private func fit(_ v: Subviews, _ width: CGFloat, _ c: inout Cache) {
        guard c.width != width else { return }
        c.width = width
        c.rows = rows(c.sizes, width)
        c.heights = c.rows.map { $0.map { v[$0.i].sizeThatFits(.init(width: $0.width, height: nil)).height }.max() ?? 0 }
    }

    private func rows(_ sizes: [(ideal: CGFloat, most: CGFloat, least: CGFloat)], _ width: CGFloat) -> [[Item]] {
        var out: [[Item]] = [], row: [Item] = [], used: CGFloat = 0, spacer = false
        func close() {
            guard !row.isEmpty else { return }
            let n = row.filter(\.flexible).count
            if n > 0 { let extra = max(0, width - used) / CGFloat(n); for k in row.indices where row[k].flexible { row[k].width += extra } }
            // На iPad отступ (Spacer) отодвигает следующие элементы к правому краю.
            else if Platform.isPad, let k = row.indices.dropFirst().last(where: { row[$0].spacer }) { row[k].lead = max(0, width - used) }
            out.append(row); row = []; used = 0
        }
        for (i, size) in sizes.enumerated() {
            let (ideal, most, least) = size
            let grows = most > ideal + 40
            if grows, least < 12, ideal < 12 { spacer = true; continue }   // Spacer: при переносе он не нужен
            let w = min(width, grows ? max(ideal, least, 104) : ideal)
            if !row.isEmpty, used + spacing + w > width + 0.5 { close() }
            used += (row.isEmpty ? 0 : spacing) + w
            row.append(Item(i: i, width: w, flexible: grows, spacer: spacer)); spacer = false
        }
        close()
        return out
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = min(proposal.width ?? 340, 5000)
        fit(subviews, width, &cache)
        return CGSize(width: width, height: cache.heights.reduce(0, +) + spacing * CGFloat(max(0, cache.heights.count - 1)))
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        fit(subviews, b.width, &cache)
        var y = b.minY
        for (row, h) in zip(cache.rows, cache.heights) {
            var x = b.minX
            for e in row {
                x += e.lead
                subviews[e.i].place(at: CGPoint(x: x, y: y + h / 2), anchor: .leading, proposal: .init(width: e.width, height: h))
                x += e.width + spacing
            }
            y += h + spacing
        }
    }
}

// MARK: - Окна и выбор

struct Columns<Content: View>: View {
    var alignment: VerticalAlignment, spacing: CGFloat?
    @ViewBuilder var content: Content
    @Environment(\.pageWidth) private var width
    init(alignment: VerticalAlignment = .center, spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) { self.alignment = alignment; self.spacing = spacing; self.content = content() }
    var body: some View {
        let layout = width >= 780 ? AnyLayout(HStackLayout(alignment: alignment, spacing: spacing ?? 12)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        layout { content }
    }
}

struct StatGrid<Content: View>: View {
    let count: Int
    @ViewBuilder var content: Content
    @Environment(\.pageWidth) private var width
    init(_ count: Int, @ViewBuilder content: () -> Content) { self.count = count; self.content = content() }
    var body: some View {
        if width >= CGFloat(count) * 125 {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: count), spacing: 10) { content }
        } else { Bar(spacing: 10) { content } }
    }
}

/// Системная форма прокручивается сама и внутри прокрутки не видна.
struct Form<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View { VStack(alignment: .leading, spacing: 12) { content } }
}

struct FormField: View {
    let title: String, text: Binding<String>
    var prompt = "", secure = false
    init(_ title: String, text: Binding<String>, prompt: String = "", secure: Bool = false) { self.title = title; self.text = text; self.prompt = prompt; self.secure = secure }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Group { if secure { SecureField(prompt, text: text) } else { TextField(prompt, text: text) } }.textFieldStyle(.roundedBorder)
        }
    }
}

struct FormNumber: View {
    let title: String, value: Binding<Int>
    init(_ title: String, value: Binding<Int>) { self.title = title; self.value = value }
    var body: some View {
        HStack { Text(title); Spacer(); TextField("0", value: value, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 90) }
    }
}

extension View {
    func wideScroll() -> some View { ScrollView(.horizontal, showsIndicators: false) { self } }

    /// Размер окна на Mac; на телефоне окно занимает экран и прокручивается.
    func sheetSize(width: CGFloat? = nil, minWidth: CGFloat? = nil, minHeight: CGFloat? = nil) -> some View {
        SheetPage(large: (minWidth ?? 0) > 700, content: self)
    }
}

private struct SheetPage<Content: View>: View {
    let large: Bool, content: Content

    private var page: some View {
        ScrollView { content.frame(maxWidth: .infinity, alignment: .leading) }.textInputAutocapitalization(.never).autocorrectionDisabled().presentationDragIndicator(.visible)
    }

    var body: some View {
        if !Platform.isPad { page } else {
            let sized = GeometryReader { g in page.environment(\.pageWidth, g.size.width - 40) }
            if large, #available(iOS 18, *) { sized.presentationSizing(.page) } else { sized }
        }
    }
}

/// На iPhone подпись выбора вне формы не показывается, поэтому выводим её сами.
struct Picker<Value: Hashable, Content: View>: View {
    let title: String
    let selection: Binding<Value>
    let content: Content

    init(_ title: String, selection: Binding<Value>, @ViewBuilder content: () -> Content) {
        self.title = title; self.selection = selection; self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if title.isEmpty { SwiftUI.Picker(title, selection: selection) { content }.labelsHidden() } else {
                Text(title).font(.caption).foregroundStyle(.secondary)
                SwiftUI.Picker(title, selection: selection) { content }.labelsHidden().padding(.leading, -12)
            }
        }
        .frame(maxWidth: title.isEmpty ? nil : .infinity, alignment: .leading)
    }
}

// MARK: - Таблица

struct TableColumn<Row> {
    let title: String
    let cell: (Row) -> AnyView
    var sort: KeyPathComparator<Row>?
    /// Пустое значение: подпись без значения на карточке не нужна.
    var blank: (Row) -> Bool = { _ in false }

    init<V: View>(_ title: String, @ViewBuilder content: @escaping (Row) -> V) { self.title = title; cell = { AnyView(content($0)) } }
    init<V: View, K: Comparable>(_ title: String, value: KeyPath<Row, K>, @ViewBuilder content: @escaping (Row) -> V) {
        self.title = title; cell = { AnyView(content($0)) }; sort = KeyPathComparator(value); blank = { ($0[keyPath: value] as? String)?.isEmpty == true }
    }
    init(_ title: String, value: KeyPath<Row, String>) { self.title = title; cell = { AnyView(Text($0[keyPath: value])) }; sort = KeyPathComparator(value); blank = { $0[keyPath: value].isEmpty } }

    /// Ширина столбца для таблицы на iPad.
    var least: CGFloat = 160, ideal: CGFloat = 200, grows = true

    // Размеры заданы под шрифт Mac, на iPad он крупнее. Столбец с кружком состояния остаётся узким.
    private static func scaled(_ w: CGFloat) -> CGFloat { w <= 28 ? w : w * 1.25 }

    func width(_ w: CGFloat? = nil) -> Self {
        guard let w else { return self }
        var c = self; c.least = Self.scaled(w); c.ideal = c.least; c.grows = false; return c
    }
    func width(min: CGFloat? = nil, ideal: CGFloat? = nil, max: CGFloat? = nil) -> Self {
        var c = self; c.least = Self.scaled(min ?? 80); c.ideal = Swift.max(c.least, Self.scaled(ideal ?? 130)); return c
    }
}

@resultBuilder enum TableColumnsBuilder<Row> {
    static func buildExpression(_ c: TableColumn<Row>) -> TableColumn<Row> { c }
    static func buildBlock(_ c: TableColumn<Row>...) -> [TableColumn<Row>] { c }
}

@MainActor private final class TableContext<Row: Identifiable> {
    var columns: [TableColumn<Row>] = []
    var selection: Binding<Row.ID?>?
    var menu: ((Set<Row.ID>) -> AnyView)?
    var action: ((Set<Row.ID>) -> Void)?
    /// Столбцы, пустые во всех строках: iOS не отдаёт, например, MAC-адреса.
    var empty: Set<Int> = []

    /// Столбцы таблицы iPad; кнопки строки есть в меню «…».
    var shown: [Int] {
        let main = columns.firstIndex { !$0.title.isEmpty && $0.title != "#" } ?? 0
        return columns.indices.filter { !empty.contains($0) && ($0 <= main || !columns[$0].title.isEmpty || menu == nil) }
    }

    /// Ширина каждого столбца или nil, если таблица не помещается и нужны карточки.
    func widths(_ total: CGFloat) -> [CGFloat]? {
        let c = shown.map { columns[$0] }, room = total - 24 - (menu == nil ? 0 : 44)
        var w = c.map(\.least), rest = room - w.reduce(0, +)
        guard total > 0, rest >= 0 else { return nil }
        let want = c.map { $0.ideal - $0.least }, sum = want.reduce(0, +)
        if sum > 0 { let k = min(1, rest / sum); for i in w.indices { w[i] += want[i] * k }; rest -= sum * k }
        let flex = c.reduce(0) { $0 + ($1.grows ? $1.ideal : 0) }
        if rest > 0, flex > 0 { for i in w.indices where c[i].grows { w[i] += rest * c[i].ideal / flex } }
        return w
    }
}

private struct TableContextKey: EnvironmentKey { nonisolated(unsafe) static let defaultValue: AnyObject? = nil }
private struct TableWidthsKey: EnvironmentKey { static let defaultValue: [CGFloat] = [] }
extension EnvironmentValues { fileprivate var tableWidths: [CGFloat] { get { self[TableWidthsKey.self] } set { self[TableWidthsKey.self] = newValue } } }
extension EnvironmentValues { fileprivate var tableContext: AnyObject? { get { self[TableContextKey.self] } set { self[TableContextKey.self] = newValue } } }

/// Таблица списком карточек: в узком окне системная показывает только первый столбец. На iPad, если хватает места, — строками и столбцами.
struct Table<Row: Identifiable>: View {
    private let context = TableContext<Row>()
    private let rows: AnyView
    private let isEmpty: Bool
    private var order: Binding<[KeyPathComparator<Row>]>?
    @Environment(\.pageWidth) private var page
    @State private var measured: CGFloat = 0

    init(_ data: [Row], selection: Binding<Row.ID?>? = nil, sortOrder: Binding<[KeyPathComparator<Row>]>? = nil, @TableColumnsBuilder<Row> columns: () -> [TableColumn<Row>]) {
        rows = AnyView(ForEach(data) { TableRow($0) }); isEmpty = data.isEmpty; order = sortOrder
        context.columns = columns(); context.selection = selection
        if Platform.isPad, !data.isEmpty { context.empty = Set(context.columns.indices.filter { i in data.allSatisfy(context.columns[i].blank) }) }
    }

    init<R: View>(of: Row.Type, @TableColumnsBuilder<Row> columns: () -> [TableColumn<Row>], @ViewBuilder rows: () -> R) {
        self.rows = AnyView(rows()); isEmpty = false; context.columns = columns()
    }

    func contextMenu<M: View>(forSelectionType: Row.ID.Type, @ViewBuilder menu: @escaping (Set<Row.ID>) -> M, primaryAction: ((Set<Row.ID>) -> Void)? = nil) -> Self {
        context.menu = { AnyView(menu($0)) }; context.action = primaryAction; return self
    }

    var body: some View {
        if page == 0 { cards } else {
            VStack(alignment: .leading, spacing: 0) {
                // Меряем место, а не саму таблицу: иначе широкая таблица не сузится.
                Color.clear.frame(height: 0).background(GeometryReader { g in Color.clear.onAppear { measured = g.size.width }.onChange(of: g.size.width) { measured = g.size.width } })
                if !isEmpty, let w = context.widths(measured > 0 ? measured : page - 24) { grid(w) } else { cards }
            }
        }
    }

    private func grid(_ w: [CGFloat]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(context.shown.enumerated()), id: \.offset) { n, i in title(context.columns[i]).frame(width: w[n], alignment: .leading) }
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.vertical, 8)
            Divider()
            LazyVStack(alignment: .leading, spacing: 0) { rows }
        }
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor).opacity(0.6)))
        .environment(\.tableContext, context).environment(\.tableWidths, w)
    }

    @ViewBuilder private func title(_ c: TableColumn<Row>) -> some View {
        if let order, let s = c.sort {
            let now = order.wrappedValue.first, same = now?.keyPath == s.keyPath
            Button { var n = s; if same, now?.order == .forward { n.order = .reverse }; order.wrappedValue = [n] } label: {
                HStack(spacing: 3) {
                    Text(c.title).lineLimit(1)
                    if same { Image(systemName: now?.order == .forward ? "chevron.up" : "chevron.down").imageScale(.small) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        } else { Text(c.title).lineLimit(1).minimumScaleFactor(0.8) }
    }

    private var cards: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let order, !isEmpty {
                Menu {
                    ForEach(Array(context.columns.enumerated()), id: \.offset) { _, c in
                        if let s = c.sort {
                            let now = order.wrappedValue.first, same = now?.keyPath == s.keyPath
                            Button { var n = s; if same, now?.order == .forward { n.order = .reverse }; order.wrappedValue = [n] } label: {
                                if same { Label(c.title, systemImage: now?.order == .forward ? "chevron.up" : "chevron.down") } else { Text(c.title) }
                            }
                        }
                    }
                } label: { Label("Порядок", systemImage: "arrow.up.arrow.down").font(.callout) }
            }
            LazyVStack(alignment: .leading, spacing: 8) { rows }
            if isEmpty { Color.clear.frame(height: 40) }
        }
        .environment(\.tableContext, context)
    }
}

struct TableRow<Row: Identifiable>: View {
    let row: Row
    @Environment(\.tableContext) private var stored
    @Environment(\.tableWidths) private var widths
    init(_ row: Row) { self.row = row }

    var body: some View { if let c = stored as? TableContext<Row> { if widths.isEmpty { card(c) } else { line(c) } } }

    @ViewBuilder private func line(_ c: TableContext<Row>) -> some View {
        let shown = c.shown, picked = c.selection?.wrappedValue == row.id
        let cells = HStack(spacing: 0) {
            ForEach(Array(zip(shown, widths).enumerated()), id: \.offset) { _, e in
                c.columns[e.0].cell(row).font(.callout).padding(.trailing, 8).frame(width: e.1, alignment: .leading)
            }
            if let m = c.menu {
                Menu { m([row.id]) } label: { Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 34, alignment: .trailing).contentShape(Rectangle()) }
                    .accessibilityLabel("Действия")
            }
        }
        .padding(.vertical, 5).frame(minHeight: 42)
        .background(picked ? Color.accentColor.opacity(0.14) : .clear)
        .overlay(alignment: .bottom) { Divider() }
        .contentShape(Rectangle())
        .onTapGesture { if let s = c.selection { s.wrappedValue = row.id } else { c.action?([row.id]) } }
        if let m = c.menu { cells.contextMenu { m([row.id]) } } else { cells }
    }

    @ViewBuilder private func card(_ c: TableContext<Row>) -> some View {
        let main = c.columns.firstIndex { !$0.title.isEmpty && $0.title != "#" } ?? 0
        let before = Array(c.columns[..<main]), after = c.columns[(main + 1)...].filter { !$0.blank(row) && !($0.title.isEmpty && c.menu != nil) }   // кнопки строки есть в меню «…»
        let picked = c.selection?.wrappedValue == row.id
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ForEach(before.indices, id: \.self) { before[$0].cell(row) }
                c.columns[main].cell(row).fontWeight(.medium)
                Spacer(minLength: 0)
                if let m = c.menu {
                    Menu { m([row.id]) } label: { Image(systemName: "ellipsis.circle").font(.title3).frame(width: 34, height: 30, alignment: .trailing).contentShape(Rectangle()) }
                        .accessibilityLabel("Действия")
                }
            }
            if !after.isEmpty {
                Bar(spacing: 14) {
                    ForEach(after.indices, id: \.self) { i in
                        VStack(alignment: .leading, spacing: 1) {
                            if !after[i].title.isEmpty { Text(after[i].title).font(.caption2).foregroundStyle(.secondary) }
                            after[i].cell(row).font(.callout)
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(picked ? Color.accentColor : .clear, lineWidth: 2))
        .contentShape(Rectangle())
        .onTapGesture { if let s = c.selection { s.wrappedValue = row.id } else { c.action?([row.id]) } }
    }
}
#endif
