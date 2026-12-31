import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit

/// Строка с полями и кнопками; на iPhone — своя, с переносом (iOS/Compat.swift).
typealias Bar<Content: View> = HStack<Content>
/// Карточки рядом; на iPhone — друг под другом.
typealias Columns<Content: View> = HStack<Content>

/// Ряд одинаковых карточек.
struct StatGrid<Content: View>: View {
    let count: Int
    @ViewBuilder var content: Content
    init(_ count: Int, @ViewBuilder content: () -> Content) { self.count = count; self.content = content() }
    var body: some View { LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: count), spacing: 10) { content } }
}

/// Поле формы: на Mac подпись рисует сама форма, на iPhone её надо добавить.
struct FormField: View {
    let title: String, text: Binding<String>
    var prompt = "", secure = false
    init(_ title: String, text: Binding<String>, prompt: String = "", secure: Bool = false) { self.title = title; self.text = text; self.prompt = prompt; self.secure = secure }
    var body: some View {
        if secure { SecureField(title, text: text) } else if prompt.isEmpty { TextField(title, text: text) } else { TextField(title, text: text, prompt: Text(prompt)) }
    }
}

struct FormNumber: View {
    let title: String, value: Binding<Int>
    init(_ title: String, value: Binding<Int>) { self.title = title; self.value = value }
    var body: some View { TextField(title, value: value, format: .number.grouping(.never)) }
}

extension View {
    /// Широкое содержимое; на iPhone прокручивается вбок.
    func wideScroll() -> some View { self }

    /// Размер окна; на iPhone окно занимает экран и прокручивается.
    func sheetSize(width: CGFloat? = nil, minWidth: CGFloat? = nil, minHeight: CGFloat? = nil) -> some View {
        frame(width: width).frame(minWidth: minWidth, minHeight: minHeight)
    }
}
#else
import UIKit
#endif

/// То, что на macOS и iPhone делается по-разному.
@MainActor
enum Platform {
    #if os(macOS)
    nonisolated static let isPhone = false
    nonisolated static let isPad = false
    nonisolated static let deviceWord = "Mac"
    nonisolated static let system = "macOS"
    nonisolated static let thisDevice = "этот Mac"
    /// Как открыть меню действий у строки списка.
    nonisolated static let menuHint = "Правый клик — действия"

    static func open(_ url: URL) { NSWorkspace.shared.open(url) }

    static func openFile(_ types: [UTType], message: String = "", done: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.allowsOtherFileTypes = true
        panel.message = message
        if panel.runModal() == .OK, let url = panel.url { done(url) }
    }

    /// Спрашивает, куда сохранить. write записывает файл, done получает имя файла или ошибку; при отмене не вызывается.
    static func saveFile(_ name: String, _ type: UTType, write: (URL) throws -> Void, done: @escaping (Result<String, Error>) -> Void = { _ in }) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        done(Result { try write(url); return url.lastPathComponent })
    }
    #else
    /// iPhone и iPad: ограничения iOS у них одни.
    nonisolated static let isPhone = true
    nonisolated static let isPad: Bool = {
        var u = utsname(); uname(&u)
        let model = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return (ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? model).hasPrefix("iPad")
    }()
    nonisolated static let deviceWord = isPad ? "iPad" : "iPhone"
    nonisolated static let system = "iOS"
    nonisolated static let thisDevice = "этот \(deviceWord)"
    nonisolated static let menuHint = "Кнопка «…» — действия"

    static func open(_ url: URL) { UIApplication.shared.open(url) }

    private static var top: UIViewController? {
        var c = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }.first
        while let p = c?.presentedViewController, !p.isBeingDismissed { c = p }
        return c
    }

    private final class PickerDelegate: NSObject, UIDocumentPickerDelegate {
        let done: (URL) -> Void
        init(_ d: @escaping (URL) -> Void) { done = d }
        func documentPicker(_ c: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { if let u = urls.first { done(u) } }
    }
    private static var picker: PickerDelegate?

    static func openFile(_ types: [UTType], message: String = "", done: @escaping (URL) -> Void) {
        // Копия во временной папке: доступ к исходному файлу не нужен.
        let v = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker = PickerDelegate(done); v.delegate = picker
        top?.present(v, animated: true)
    }

    static var exportFolder: URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("export", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func saveFile(_ name: String, _ type: UTType, write: (URL) throws -> Void, done: @escaping (Result<String, Error>) -> Void = { _ in }) {
        let url = exportFolder.appendingPathComponent(name)
        do { try write(url) } catch { done(.failure(error)); return }
        share(url) { done(.success(name)) }
    }

    /// Окно «Поделиться»: сохранить в «Файлы», отправить в мессенджер, напечатать.
    static func share(_ url: URL, done: @escaping () -> Void = {}) {
        let v = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        v.completionWithItemsHandler = { _, ok, _, _ in try? FileManager.default.removeItem(at: url); if ok { done() } }
        v.popoverPresentationController?.sourceView = top?.view
        top?.present(v, animated: true)
    }
    #endif
}
