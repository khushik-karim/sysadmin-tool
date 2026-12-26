import SwiftUI

@MainActor
final class InetModel: ObservableObject {
    @Published var facts: Inet.Facts?
    @Published private(set) var running = false
    private var task: Task<Void, Never>?

    func start() {
        guard !running else { return }
        running = true; facts = nil
        task = Task {
            let f = await InetProbe().run { p in Task { @MainActor in if self.running, !Task.isCancelled, !(self.facts?.done ?? false) { self.facts = p } } }
            guard !Task.isCancelled else { return }
            facts = f; running = false
        }
    }

    func stop() { task?.cancel(); running = false; facts = nil }

    var report: Report {
        guard let f = facts, let v = Inet.verdict(f) else { return Report() }
        var r = Report(v.title)
        r.notes([(v.st.tone, v.text)])
        r.heading("Что проверено")
        r.pairs(Inet.steps(f).map { ($0.title, RCell($0.text, $0.st.tone)) })
        r.heading(v.st == .ok ? "Если проблема осталась" : "Что сделать")
        r.table(["№", "Действие"], v.advice.enumerated().map { [RCell("\($0 + 1)"), RCell($1)] })
        return r
    }
}

extension Inet.St {
    var tone: RTone { switch self { case .ok: .good; case .warn: .warn; case .bad: .bad; default: .muted } }
    var color: Color { switch self { case .ok: .green; case .warn: .orange; case .bad: .red; default: .secondary } }
    var icon: String { switch self { case .ok: "checkmark.circle.fill"; case .warn: "exclamationmark.triangle.fill"; case .bad: "xmark.circle.fill"; default: "minus.circle" } }
}

struct InetView: View {
    @ObservedObject var model: InetModel

    var body: some View {
        ToolPage(tool: .internet, subtitle: "Одна кнопка: где обрыв и что делать", report: { model.report }) {
            HStack {
                RunButton(isRunning: model.running, startTitle: "Найти причину", start: model.start, stop: model.stop)
                if model.running { Text("Проверяю, до 10 секунд…").foregroundStyle(.secondary) }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let f = model.facts {
                        if let v = Inet.verdict(f) { verdict(v) }
                        Card(title: "Что проверено") {
                            ForEach(Inet.steps(f)) { s in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    if s.st == .wait { ProgressView().controlSize(.mini).frame(width: 16) } else { Image(systemName: s.st.icon).foregroundStyle(s.st.color).frame(width: 16) }
                                    Text(s.title).frame(width: 120, alignment: .leading)
                                    Text(s.text).foregroundStyle(s.st == .bad || s.st == .warn ? s.st.color : .secondary).textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    Text("Программа обращается к серверам Cloudflare, Google, Quad9, Яндекса, Apple и Microsoft и ничего не меняет в настройках.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func verdict(_ v: Inet.Verdict) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(v.title, systemImage: v.st.icon).font(.title2.bold()).foregroundStyle(v.st.color)
            Text(v.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Text(v.st == .ok ? "Если проблема осталась" : "Что сделать").font(.headline).padding(.top, 4)
            ForEach(Array(v.advice.enumerated()), id: \.offset) { n, a in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(n + 1).").foregroundStyle(.secondary).monospacedDigit()
                    Text(a).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(v.st.color.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(v.st.color.opacity(0.4)))
    }
}
