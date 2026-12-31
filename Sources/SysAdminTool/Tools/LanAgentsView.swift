import SwiftUI

/// Список агентов в «Скорости LAN».
struct LanAgentsCard: View {
    @ObservedObject var model: LanSpeedModel
    @ObservedObject private var store = LanAgents.shared
    @State private var editing: LanAgents.Agent?
    @State private var details: LanAgents.Agent?
    @State private var removing: LanAgents.Agent?

    var body: some View {
        Card {
            Bar(spacing: 10) {
                Text("Агенты").font(.headline)
                if store.agents.isEmpty { Text("Добавьте компьютеры с агентом, чтобы мерить скорость до них одной кнопкой или по расписанию").foregroundStyle(.secondary) }
                Spacer(minLength: 8)
                if !store.agents.isEmpty {
                    Picker("По расписанию", selection: Binding(get: { store.every }, set: { v in
                        store.every = v
                        if v > 0 { Task { _ = await Notifier.requestPermission() } }
                    })) {
                        ForEach(LanAgents.schedules, id: \.self) { Text(Self.schedule($0)).tag($0) }
                    }.fixedSize()
                    if store.busy { Button("Стоп", action: store.stop) } else {
                        Button { Task { await store.measure(store.agents) } } label: { Label("Измерить все", systemImage: "play.fill") }.disabled(model.running)
                    }
                }
                Button { editing = draft } label: { Label("Добавить", systemImage: "plus") }
            }
            ForEach(store.agents) { a in
                Divider()
                row(a)
            }
        }
        .task { await store.checkLinks() }
        .sheet(item: $editing) { LanAgentEditor(agent: $0) }
        .sheet(item: $details) { LanAgentHistory(agent: $0) }
        .confirmationDialog("Удалить агента «\(removing?.title ?? "")» из списка?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { a in
            Button("Удалить", role: .destructive) { store.remove(a) }
        } message: { _ in Text("Удалится и история замеров. Сам агент на том компьютере останется.") }
    }

    /// Новый агент: берём то, что уже введено для замера.
    private var draft: LanAgents.Agent {
        let host = model.host.trimmingCharacters(in: .whitespaces)
        if host.isEmpty || store.find(host: host) != nil { return .init(name: "", host: "", code: model.code) }
        let name = model.target == host ? model.result?.name : model.peers.first { $0.ip == host || $0.id == host }?.name
        return .init(name: name ?? "", host: host, code: model.code)
    }

    static func schedule(_ h: Int) -> String { h == 0 ? "выключено" : h == 1 ? "каждый час" : h == 24 ? "раз в сутки" : "каждые \(h) ч" }

    private static func dot(_ l: LanAgents.Link) -> (Color, String) {
        switch l {
        case .online: return (.green, "На связи")
        case .failed(let e): return (.red, e)
        case .unknown: return (.gray, "Ещё не проверен")
        }
    }

    private func row(_ a: LanAgents.Agent) -> some View {
        let p = store.last(a), now = store.current == a.id, link = store.links[a.id] ?? .unknown
        return Bar(spacing: 10) {
            Circle().fill(Self.dot(link).0).frame(width: 9, height: 9).help(Self.dot(link).1).accessibilityLabel(Self.dot(link).1)
            VStack(alignment: .leading, spacing: 1) {
                Text(a.title).lineLimit(1)
                Text(a.host).font(.caption.monospaced()).foregroundStyle(.secondary)
            }.frame(minWidth: 130, alignment: .leading)
            Spacer(minLength: 8)
            if now {
                ProgressView().controlSize(.small)
                Text(store.live.map { "\(SpeedTestModel.fmtSpeed($0)) Мбит/с" } ?? "подключаюсь…").monospacedDigit().foregroundStyle(.secondary)
            } else if let p {
                VStack(alignment: .trailing, spacing: 1) {
                    if let e = p.error { Text(e).foregroundStyle(.red).lineLimit(1).truncationMode(.tail).help(e) } else {
                        Text("↓ \(SpeedTestModel.fmtSpeed(p.down))  ↑ \(SpeedTestModel.fmtSpeed(p.up)) Мбит/с").monospacedDigit().foregroundStyle(p.low ? Color.orange : .primary)
                    }
                    Text(note(a, p)).font(.caption).foregroundStyle(p.low ? Color.orange : .secondary)
                }
            } else if a.code.isEmpty { Text("нужен код доступа").foregroundStyle(.orange) } else { Text("замеров нет").foregroundStyle(.secondary) }
            Button { Task { await store.measure([a]) } } label: { Image(systemName: "play.fill") }.disabled(store.busy || model.running || a.code.isEmpty).help("Измерить")
            Button { details = a } label: { Image(systemName: "chart.xyaxis.line") }.disabled(p == nil).help("История")
            Menu {
                Button("Изменить…") { editing = a }
                if a.low { Button("Считать эту скорость обычной") { store.acceptAsNormal(a) } }
                Divider()
                Button("Удалить…", role: .destructive) { removing = a }
            } label: { Image(systemName: "ellipsis") }.menuIndicator(.hidden).fixedSize().disabled(now)
        }
    }

    private func note(_ a: LanAgents.Agent, _ p: LanAgents.Point) -> String {
        let t = p.date.formatted(date: Calendar.current.isDateInToday(p.date) ? .omitted : .numeric, time: .shortened)
        guard p.low, let b = LanAgents.usual(store.history[a.id] ?? [], from: a.baseFrom) else { return t + (a.auto || store.every == 0 ? "" : " · без расписания") }
        return "\(t) · обычно ↓ \(SpeedTestModel.fmtSpeed(b.down)) ↑ \(SpeedTestModel.fmtSpeed(b.up))"
    }
}

struct LanAgentEditor: View {
    @State var agent: LanAgents.Agent
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Агент").font(.title2.bold())
            Form {
                FormField("Имя", text: $agent.name, prompt: "Файловый сервер")
                FormField("Адрес", text: $agent.host, prompt: "192.168.1.20")
                FormField("Код доступа", text: $agent.code)
                Toggle("Мерить по расписанию", isOn: $agent.auto)
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack { Spacer(); Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Сохранить") { error = LanAgents.shared.save(agent); if error == nil { dismiss() } }.keyboardShortcut(.defaultAction) }
        }.padding(20).sheetSize(width: 420)
    }
}

struct LanAgentHistory: View {
    let agent: LanAgents.Agent
    @ObservedObject private var store = LanAgents.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let all = store.history[agent.id] ?? [], ok = all.filter { $0.error == nil }.suffix(200)
        VStack(alignment: .leading, spacing: 12) {
            Text(agent.title).font(.title2.bold())
            Text(LanAgents.usual(all, from: agent.baseFrom).map { "Обычная скорость: приём \(SpeedTestModel.fmtSpeed($0.down)), передача \(SpeedTestModel.fmtSpeed($0.up)) Мбит/с" }
                 ?? "Обычная скорость станет известна после трёх удачных замеров").foregroundStyle(.secondary)
            SpeedChart(down: ok.compactMap(\.down), up: ok.compactMap(\.up)).frame(height: 150)
            Bar(spacing: 16) {
                Label("приём", systemImage: "circle.fill").foregroundStyle(.blue)
                Label("передача", systemImage: "circle.fill").foregroundStyle(.purple)
                Text("по замерам, последние справа").foregroundStyle(.secondary)
            }.font(.caption)
            Table(all.reversed().map(Row.init)) {
                TableColumn("Время") { Text($0.p.date.formatted(date: .numeric, time: .shortened)) }.width(130)
                TableColumn("Приём") { Text(SpeedTestModel.fmtSpeed($0.p.down)).foregroundStyle($0.p.low ? Color.orange : .primary) }.width(70)
                TableColumn("Передача") { Text(SpeedTestModel.fmtSpeed($0.p.up)).foregroundStyle($0.p.low ? Color.orange : .primary) }.width(70)
                TableColumn("Задержка") { Text(msText($0.p.ping)) }.width(70)
                TableColumn("Примечание") { Text($0.p.error ?? ($0.p.low ? "ниже обычной" : "")).foregroundStyle(.secondary).help($0.p.error ?? "") }
            }.frame(height: Platform.isPhone ? nil : 240)
            HStack { Spacer(); Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(20).sheetSize(width: 640)
    }

    struct Row: Identifiable { let p: LanAgents.Point; var id: Double { p.time } }
}
