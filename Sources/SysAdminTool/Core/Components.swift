import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ToolPage<Content: View>: View {
    let tool: Tool
    let subtitle: String
    /// Текст отчёта для кнопки «Экспорт»; nil — кнопки нет.
    var report: (() -> String)? = nil
    @ViewBuilder var content: Content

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
                if let report { ExportMenu(title: tool.title, text: report) }
            }
            content
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct ConsoleView: View {
    let text: String
    var placeholder = "Здесь появится вывод команды"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(text.isEmpty ? placeholder : text)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(text.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                    Color.clear.frame(height: 1).id("bottom")
                }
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
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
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
                .frame(width: keyWidth, alignment: .leading)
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

/// Меню «Экспорт»: скопировать отчёт, сохранить как текст или PDF.
struct ExportMenu: View {
    let title: String
    let text: () -> String

    var body: some View {
        Menu {
            if text().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("Отчёт появится после запуска проверки")
            }
            Button { Clipboard.copy(ReportExporter.document(title: title, body: text())) } label: {
                Label("Скопировать отчёт", systemImage: "doc.on.doc")
            }
            Divider()
            Button { ReportExporter.save(title: title, body: text(), pdf: false) } label: {
                Label("Сохранить как текст…", systemImage: "doc.plaintext")
            }
            Button { ReportExporter.save(title: title, body: text(), pdf: true) } label: {
                Label("Сохранить как PDF…", systemImage: "doc.richtext")
            }
        } label: {
            Label("Экспорт", systemImage: "square.and.arrow.up")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Скопировать или сохранить отчёт")
    }
}

enum ReportExporter {
    static func document(title: String, body: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMMM yyyy, HH:mm"
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return "SysAdmin Tool — \(title)\n\(f.string(from: Date()))\n\n" + (text.isEmpty ? "Нет данных: сначала запустите проверку." : text) + "\n"
    }

    static func fileName(_ title: String) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HH-mm"
        let safe = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return "\(safe) \(f.string(from: Date()))"
    }

    @MainActor
    static func save(title: String, body: String, pdf: Bool) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName(title) + (pdf ? ".pdf" : ".txt")
        panel.allowedContentTypes = [pdf ? .pdf : .plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let doc = document(title: title, body: body)
        if pdf {
            writePDF(doc, to: url)
        } else {
            try? doc.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// A4, моноширинный шрифт, перенос строк и разбиение на страницы средствами печати AppKit.
    @MainActor
    static func writePDF(_ text: String, to url: URL) {
        let info = NSPrintInfo()
        info.paperSize = NSSize(width: 595, height: 842)
        info.topMargin = 40; info.bottomMargin = 40; info.leftMargin = 40; info.rightMargin = 40
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url

        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        view.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 9, weight: .regular),
            .foregroundColor: NSColor.black,
        ]))
        view.backgroundColor = .white
        view.isVerticallyResizable = true
        view.textContainer?.widthTracksTextView = true
        view.sizeToFit()

        let op = NSPrintOperation(view: view, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        op.run()
    }
}
