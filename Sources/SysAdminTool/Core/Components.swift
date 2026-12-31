import SwiftUI
import UniformTypeIdentifiers

struct ToolPage<Content: View>: View {
    let tool: Tool
    let subtitle: String
    /// Текст отчёта для кнопки «Экспорт»; nil — кнопки нет.
    var report: (() -> Report)? = nil
    @ViewBuilder var content: Content

    #if os(iOS)
    var body: some View {
        if Platform.isPad {
            GeometryReader { g in page(limit: 1180).environment(\.pageWidth, min(g.size.width, 1180) - 40).toggleStyle(NearToggle()) }
                .background(Color(nsColor: .windowBackgroundColor))
                .focusedSceneValue(\.toolReport, report.map { ToolReport(title: tool.title, make: $0) })
        } else {
            page(limit: 760)
        }
    }

    private func page(limit: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
                content
            }
            .padding(Platform.isPad ? 20 : 16)
            .frame(maxWidth: limit, alignment: .topLeading)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Color(nsColor: .windowBackgroundColor))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .toolbar { if let report { ExportMenu(title: tool.title, report: report) } }
    }
    #else
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: tool.icon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.gradient))
                VStack(alignment: .leading, spacing: 2) {
                    Text(tool.title).font(.title2.bold())
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if let report { ExportMenu(title: tool.title, report: report) }
            }
            content
        }
        .focusedSceneValue(\.toolReport, report.map { ToolReport(title: tool.title, make: $0) })
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    #endif
}

struct ConsoleView: View {
    let text: String
    var placeholder = "Здесь появится вывод команды"

    #if os(iOS)
    /// Вывод блоками по 20 строк: новая строка меняет только последний, остальные телефон заново не раскладывает.
    private var blocks: [Substring] {
        var out: [Substring] = [], lines = 0, from = text.startIndex
        let u = text.utf8
        for i in u.indices where u[i] == 10 {
            lines += 1
            if lines == 20 { out.append(text[from..<i]); from = u.index(after: i); lines = 0 }
        }
        if from < text.endIndex { out.append(text[from...]) }
        return out
    }
    #endif

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                #if os(iOS)
                let parts = text.isEmpty ? [Substring(placeholder)] : blocks
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(parts.indices, id: \.self) { i in
                        Text(parts[i])
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(text.isEmpty ? .secondary : .primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(10)
                #else
                VStack(alignment: .leading, spacing: 0) {
                    Text(text.isEmpty ? placeholder : text)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(text.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                    Color.clear.frame(height: 1).id("bottom")
                }
                #endif
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
            .overlay(alignment: .topTrailing) {
                if !text.isEmpty {
                    CopyButton(text: text).padding(6)
                }
            }
            .onChange(of: text) {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            #if os(iOS)
            .frame(height: 440)
            #endif
        }
    }
}

struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            Clipboard.copy(text)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.borderless)
        .help("Скопировать")
    }
}

enum Clipboard {
    static func copy(_ s: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        #else
        UIPasteboard.general.string = s
        #endif
    }
}

struct StatCard: View {
    let title: String
    let value: String
    var color: Color = .primary
    var icon: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon).font(.caption) }
                Text(title).font(.caption)
            }
            .foregroundStyle(.secondary)
            .lineLimit(Platform.isPhone ? 2 : nil)
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor).opacity(0.6)))
    }
}

struct Card<Content: View>: View {
    var title: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).font(.headline)
            }
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor).opacity(0.6)))
    }
}

/// Строка «ключ — значение» с возможностью выделения текста.
struct KVRow: View {
    let key: String
    let value: String
    var mono = true
    var keyWidth: CGFloat = 150

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key)
                .foregroundStyle(.secondary)
                .frame(width: Platform.isPhone ? Platform.isPad ? keyWidth * 1.15 : min(keyWidth, 125) : keyWidth, alignment: .leading)
            Text(value.isEmpty ? "—" : value)
                .font(mono ? .system(.body, design: .monospaced) : .body)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 1)
    }
}

struct RunButton: View {
    let isRunning: Bool
    var startTitle = "Запустить"
    let start: () -> Void
    let stop: () -> Void

    var body: some View {
        if isRunning {
            Button(role: .cancel, action: stop) {
                Label("Стоп", systemImage: "stop.fill")
            }
            .keyboardShortcut(.escape, modifiers: [])
        } else {
            Button(action: start) {
                Label(startTitle, systemImage: "play.fill")
            }
            .keyboardShortcut(.return, modifiers: [])
            .buttonStyle(.borderedProminent)
        }
    }
}

extension Double {
    func fmt(_ digits: Int = 1) -> String { String(format: "%.\(digits)f", self) }
}

// MARK: - Экспорт отчётов

/// Меню «Экспорт»: скопировать отчёт, сохранить PDF, HTML или текст, открыть в браузере.
struct ExportMenu: View {
    let title: String
    let report: () -> Report

    var body: some View {
        Menu { ExportItems(title: title, report: report) } label: {
            Label("Экспорт", systemImage: "square.and.arrow.up")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Отчёт с таблицами и графиками: PDF, HTML или текст")
    }
}

/// Пункты отдельно от кнопки: отчёт собирается, когда меню открывают, а не при каждом обновлении страницы.
private struct ExportItems: View {
    let title: String
    let report: () -> Report

    var body: some View {
        Group {
            if report().isEmpty {
                Text("Отчёт появится после запуска проверки")
            }
            #if os(macOS)
            Button { ReportExporter.open(title: title, report: report()) } label: {
                Label("Открыть в браузере", systemImage: "safari")
            }
            #endif
            Button { Clipboard.copy(ReportExporter.text(title: title, report: report())) } label: {
                Label("Скопировать текстом", systemImage: "doc.on.doc")
            }
            Divider()
            Button { ReportExporter.save(title: title, report: report(), kind: .pdf) } label: {
                Label("Сохранить как PDF…", systemImage: "doc.richtext")
            }
            Button { ReportExporter.save(title: title, report: report(), kind: .html) } label: {
                Label("Сохранить как HTML…", systemImage: "globe")
            }
            Button { ReportExporter.save(title: title, report: report(), kind: .text) } label: {
                Label("Сохранить как текст…", systemImage: "doc.plaintext")
            }
        }
    }
}

/// Отчёт открытого инструмента — для команд меню «Отчёт».
struct ToolReport {
    let title: String
    let make: () -> Report
}

private struct ToolReportKey: FocusedValueKey { typealias Value = ToolReport }

extension FocusedValues {
    var toolReport: ToolReport? {
        get { self[ToolReportKey.self] }
        set { self[ToolReportKey.self] = newValue }
    }
}

struct ReportCommands: Commands {
    @FocusedValue(\.toolReport) private var current

    var body: some Commands {
        CommandMenu("Отчёт") {
            Group {
                #if os(macOS)
                Button("Открыть в браузере") { current.map { ReportExporter.open(title: $0.title, report: $0.make()) } }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                #endif
                Button("Скопировать текстом") { current.map { Clipboard.copy(ReportExporter.text(title: $0.title, report: $0.make())) } }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                Divider()
                Button("Сохранить как PDF…") { current.map { ReportExporter.save(title: $0.title, report: $0.make(), kind: .pdf) } }
                    .keyboardShortcut("e", modifiers: .command)
                Button("Сохранить как HTML…") { current.map { ReportExporter.save(title: $0.title, report: $0.make(), kind: .html) } }
                Button("Сохранить как текст…") { current.map { ReportExporter.save(title: $0.title, report: $0.make(), kind: .text) } }
            }
            .disabled(current == nil)
        }
    }
}

enum ReportExporter {
    enum Kind { case pdf, html, text }

    static var dateString: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMMM yyyy, HH:mm"
        return f.string(from: Date())
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    static func text(title: String, report: Report) -> String {
        ReportText.render(title: title, date: dateString, report)
    }

    static func html(title: String, report: Report) -> String {
        ReportHTML.render(title: title, date: dateString, version: version, report)
    }

    static func fileName(_ title: String) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HH-mm"
        let safe = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return "\(safe) \(f.string(from: Date()))"
    }

    @MainActor
    static func save(title: String, report: Report, kind: Kind) {
        let name = fileName(title)
        switch kind {
        case .pdf:
            #if os(macOS)
            Platform.saveFile(name + ".pdf", .pdf, write: { HTMLToPDF.write(html(title: title, report: report), to: $0) })
            #else
            let url = Platform.exportFolder.appendingPathComponent(name + ".pdf")
            HTMLToPDF.write(html(title: title, report: report), to: url) { if $0 { Platform.share(url) } }
            #endif
        case .html: Platform.saveFile(name + ".html", .html, write: { try html(title: title, report: report).write(to: $0, atomically: true, encoding: .utf8) })
        case .text: Platform.saveFile(name + ".txt", .plainText, write: { try text(title: title, report: report).write(to: $0, atomically: true, encoding: .utf8) })
        }
    }

    /// Сохраняет HTML во временную папку и открывает его браузером по умолчанию.
    @MainActor
    static func open(title: String, report: Report) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SysAdminTool-reports", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(fileName(title) + ".html")
        guard (try? html(title: title, report: report).write(to: url, atomically: true, encoding: .utf8)) != nil else { return }
        Platform.open(url)
    }
}
