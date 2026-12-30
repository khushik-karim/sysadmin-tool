import SwiftUI

/// Какие инструменты скрыты из бокового меню. Хранятся именно скрытые: новые инструменты после обновления видны сразу.
@MainActor
final class ToolVisibility: ObservableObject {
    static let shared = ToolVisibility()
    private static let key = "hiddenTools"

    @Published private(set) var hidden = Set((UserDefaults.standard.string(forKey: key) ?? "").split(separator: ",").map(String.init)) {
        didSet { UserDefaults.standard.set(hidden.sorted().joined(separator: ","), forKey: Self.key) }
    }
    @Published var showSettings = false

    func isVisible(_ t: Tool) -> Bool { !hidden.contains(t.rawValue) }
    var visible: [Tool] { Tool.allCases.filter(isVisible) }
    var first: Tool { visible.first ?? .overview }

    /// Последний видимый инструмент скрыть нельзя: меню осталось бы пустым.
    func canHide(_ tools: [Tool]) -> Bool { visible.contains { !tools.contains($0) } }

    func set(_ tools: [Tool], visible on: Bool) {
        if on { hidden.subtract(tools.map(\.rawValue)) } else if canHide(tools) { hidden.formUnion(tools.map(\.rawValue)) }
    }

    func showAll() { hidden = [] }
}

/// Настройки программы: галочки инструментов по разделам.
struct ToolSettingsSheet: View {
    @ObservedObject private var tools = ToolVisibility.shared
    @ObservedObject private var updates = Updates.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Настройки").font(.title2.bold())
            Text("Отметьте инструменты, которые нужны в боковом меню. Скрытые не выключаются: мониторинг и проверка сертификатов продолжают работать.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Columns(alignment: .top, spacing: 28) {
                ForEach([[0, 2], [1, 3]], id: \.self) { column in
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(column, id: \.self) { section(Tool.sections[$0]) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Divider()
            Bar(spacing: 10) {
                Text("Версия \(Updates.version)")
                Toggle("Раз в сутки проверять обновления", isOn: $updates.auto).fixedSize()
                Spacer()
                if updates.available != nil { Button("Открыть страницу") { updates.open() } } else {
                    Button("Проверить") { Task { await updates.check() } }.disabled(updates.checking)
                }
            }
            if !updates.status.isEmpty { Text(updates.status).foregroundStyle(.secondary) }
            HStack {
                Button("Показать все") { tools.showAll() }.disabled(tools.visible.count == Tool.allCases.count)
                Text("В меню \(tools.visible.count) из \(Tool.allCases.count)").foregroundStyle(.secondary)
                Spacer()
                Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .sheetSize(width: 620)
    }

    private func section(_ name: String) -> some View {
        let list = Tool.allCases.filter { $0.section == name }
        let all = list.allSatisfy(tools.isVisible)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name).font(.headline)
                Spacer()
                Button(all ? "Скрыть раздел" : "Показать раздел") { tools.set(list, visible: !all) }
                    .buttonStyle(.link).font(.callout)
                    .disabled(all && !tools.canHide(list))
            }
            ForEach(list) { t in
                Toggle(isOn: Binding(get: { tools.isVisible(t) }, set: { tools.set([t], visible: $0) })) {
                    HStack(spacing: 6) {
                        Image(systemName: t.icon).foregroundStyle(Color.accentColor).frame(width: 20)
                        Text(t.title)
                    }
                }
                .disabled(tools.isVisible(t) && !tools.canHide([t]))
            }
        }
    }
}
